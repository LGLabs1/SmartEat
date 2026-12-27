import 'dart:async';

import 'package:flutter/material.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';
import '../services/api_service.dart';
import '../services/auth_provider.dart';
import '../services/firebase_service.dart';
import '../services/pos_settings_service.dart';
import '../services/receipt_printer_service.dart';
import '../services/sound_service.dart';
import '../services/staff_shift_gate.dart';
import '../theme.dart';
import '../utils/order_history_dates.dart';
import '../utils/printer_access.dart';
import '../widgets/dashboard/empty_state.dart';
import '../widgets/dashboard/kpi_card.dart';
import '../widgets/dashboard/section_card.dart';
import '../widgets/dashboard/dashboard_back_handler.dart';
import '../widgets/responsive_search_field.dart';
import '../widgets/inline_error_banner.dart';
import '../widgets/payment_method_dialog.dart';
import '../widgets/skeleton_loaders.dart';
import '../utils/error_messages.dart';
import '../utils/order_auto_void.dart';

/// Today's orders, shared by the admin and staff dashboards.
///
/// Both roles see today's orders with the same actions (complete, add-items
/// edit, void). Only admins additionally get the **History** view - past days
/// are a management concern, and staff already have the Orders tab on the POS
/// side of their dashboard for the current day.
class OrdersScreen extends StatefulWidget {
  const OrdersScreen({
    Key? key,
    this.isAdmin = false,
    this.onBackHandlerChanged,
    this.tablesViewRequest,
  }) : super(key: key);

  /// Admins only: enables the Today/History view switch.
  final bool isAdmin;
  final DashboardBackHandlerChanged? onBackHandlerChanged;
  final ValueNotifier<int>? tablesViewRequest;

  @override
  State<OrdersScreen> createState() => _OrdersScreenState();
}

enum _OrdersView { today, tables, history }

class _OrdersScreenState extends State<OrdersScreen>
    with SingleTickerProviderStateMixin {
  Stream<List<Map<String, dynamic>>>? _ordersStream;
  StreamSubscription<List<Map<String, dynamic>>>? _tableLocksSubscription;
  StreamSubscription<List<Map<String, dynamic>>>? _incompleteOrdersSubscription;
  Timer? _waitTicker;
  DateTime? _ordersStreamDate;
  bool _isRefreshingToday = false;
  _StatusFilter _statusFilter = _StatusFilter.all;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';

  _OrdersView _view = _OrdersView.today;
  String? _tableLocksError;
  List<Map<String, dynamic>> _tableLocks = const [];
  PosSettings _tableSettings = const PosSettings();
  bool _loadingTableSettings = false;
  bool _savingTableSettings = false;
  final Set<int> _clearingTables = <int>{};
  bool _mergeMode = false;
  int? _mergeAnchorTable;
  final Set<int> _mergeMemberTables = <int>{};
  bool _mergeSubmitting = false;
  late final AnimationController _mergePulseController;

  // History view - admins only.
  bool _loadingHistory = false;
  bool _hasLoadedHistory = false;
  String? _historyError;
  List<Map<String, dynamic>> _history = const [];
  String? _historyDateFilter;

  // Older active orders remain actionable until auto-voided.
  bool _loadingIncomplete = false;
  String? _incompleteError;
  List<Map<String, dynamic>> _incomplete = const [];
  String _completingOrderId = '';
  bool _completingAll = false;

  Object? _inlineError;
  String? _inlineErrorContext;
  VoidCallback? _inlineErrorRetry;

  static String _formatDuration(Duration duration) {
    final totalMinutes = duration.inMinutes < 0 ? 0 : duration.inMinutes;
    if (totalMinutes < 60) return '${totalMinutes}m';
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (minutes == 0) return '${hours}h';
    return '${hours}h ${minutes}m';
  }

  static DateTime? _completionTimeOf(Map<String, dynamic> order) {
    final updatedAt = order['updatedAt'];
    if (updatedAt is Timestamp) return updatedAt.toDate();
    if (updatedAt is DateTime) return updatedAt;
    return DateTime.tryParse(updatedAt.toString());
  }

  String? _waitTimeText(Map<String, dynamic> order) {
    final createdAt = _createdAtOf(order);
    if (createdAt == null) return null;
    final status = (order['status'] ?? '').toString().trim().toLowerCase();
    final isCompleted = status == 'completed';
    final end = isCompleted
        ? (_completionTimeOf(order) ?? DateTime.now())
        : DateTime.now();
    final duration = end.difference(createdAt);
    final label = _formatDuration(duration);
    return isCompleted ? 'Waited $label' : 'Elapsed $label';
  }

  void _showInlineError(
    Object error, {
    String? operationContext,
    VoidCallback? onRetry,
  }) {
    if (!mounted) return;
    setState(() {
      _inlineError = error;
      _inlineErrorContext = operationContext;
      _inlineErrorRetry = onRetry;
    });
  }

  void _clearInlineError() {
    if (!mounted || _inlineError == null) return;
    setState(() {
      _inlineError = null;
      _inlineErrorContext = null;
      _inlineErrorRetry = null;
    });
  }

  String? _shiftProfileUid;
  Map<String, dynamic>? _shiftProfile;

  Future<bool> _ensureOnDutyForCompletion() async {
    final auth = context.read<AuthProvider>();
    final uid = auth.user?.uid;
    if (uid == null || uid.isEmpty) return true;
    try {
      Map<String, dynamic>? profile;
      if (_shiftProfileUid == uid && _shiftProfile != null) {
        profile = _shiftProfile;
      } else {
        profile = await auth.getCurrentUserProfile();
        _shiftProfileUid = uid;
        _shiftProfile = profile;
      }
      await StaffShiftGate.requireOpenShiftForStaff(
        db: FirebaseFirestore.instance,
        eateryId: (profile?['eateryId'] ?? '').toString(),
        uid: uid,
        role: (profile?['role'] ?? '').toString(),
      );
      return true;
    } catch (e) {
      if (StaffShiftGate.isTimeInRequiredError(e)) return false;
      // If we cannot verify, let the order service enforce the gate itself.
      return true;
    }
  }

  Future<void> _showNotOnDutyDialog(BuildContext dialogContext) async {
    await showDialog<void>(
      context: dialogContext,
      builder: (ctx) => AlertDialog(
        title: const Text('Not on duty'),
        content: const Text(StaffShiftGate.notOnDutyOrderMessage),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Widget _buildInlineErrorBanner() {
    final error = _inlineError;
    if (error == null) return const SizedBox.shrink();
    final isMessage = error is String;
    final retry = _inlineErrorRetry;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: InlineErrorBanner(
        key: const Key('orders-inline-error'),
        message: isMessage ? error : null,
        error: isMessage ? null : error,
        operationContext: _inlineErrorContext,
        onRetry: retry != null
            ? () {
                _clearInlineError();
                retry();
              }
            : _clearInlineError,
        actionLabel: retry != null ? 'Retry' : 'Dismiss',
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _mergePulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    widget.tablesViewRequest?.addListener(_onTablesViewRequest);
    if ((widget.tablesViewRequest?.value ?? 0) > 0) {
      _setView(_OrdersView.tables);
    }
    _waitTicker = Timer.periodic(const Duration(seconds: 30), (_) {
      final now = DateTime.now();
      final streamDate = _ordersStreamDate;
      if (streamDate == null ||
          streamDate.year != now.year ||
          streamDate.month != now.month ||
          streamDate.day != now.day) {
        unawaited(_initOrdersStream(preserveExisting: true));
      }
      if (mounted) setState(() {});
    });
    _initOrdersStream();
    _initTableLocksStream();
    _loadTableSettings();
    if (widget.isAdmin) _initIncompleteOrdersStream();
    _syncBackHandler();
  }

  void _onTablesViewRequest() {
    if (!mounted) return;
    if ((widget.tablesViewRequest?.value ?? 0) > 0) {
      _setView(_OrdersView.tables);
    }
  }

  @override
  void dispose() {
    widget.tablesViewRequest?.removeListener(_onTablesViewRequest);
    widget.onBackHandlerChanged?.call(null);
    _mergePulseController.dispose();
    _waitTicker?.cancel();
    _tableLocksSubscription?.cancel();
    _incompleteOrdersSubscription?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _syncBackHandler() {
    widget.onBackHandlerChanged?.call(
      DashboardBackHandler(
        canUnwind: () => _view != _OrdersView.today,
        unwind: () {
          if (_view == _OrdersView.today) return false;
          setState(() => _view = _OrdersView.today);
          return true;
        },
      ),
    );
  }

  void _initTableLocksStream() {
    _tableLocksSubscription?.cancel();
    _tableLocksSubscription = ApiService.getTableLocksStream().listen((locks) {
      if (!mounted) return;
      setState(() {
        _tableLocks = locks;
        _tableLocksError = null;
      });
    }, onError: (Object error) {
      if (!mounted) return;
      setState(() => _tableLocksError = error.toString());
    });
  }

  Future<void> _loadTableSettings() async {
    if (mounted) setState(() => _loadingTableSettings = true);
    try {
      final settings = await PosSettingsService.load();
      if (!mounted) return;
      setState(() {
        _tableSettings = settings;
        _loadingTableSettings = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingTableSettings = false);
    }
  }

  Future<void> _loadIncomplete() async {
    if (mounted) {
      setState(() {
        _loadingIncomplete = true;
        _incompleteError = null;
      });
    }
    try {
      final orders = await FirebaseService.getIncompleteOrders();
      if (!mounted) return;
      setState(() {
        _incomplete = orders;
        _loadingIncomplete = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _incompleteError = e.toString();
        _loadingIncomplete = false;
      });
    }
  }

  void _initIncompleteOrdersStream() {
    _loadingIncomplete = true;
    _incompleteOrdersSubscription?.cancel();
    _incompleteOrdersSubscription =
        FirebaseService.getIncompleteOrdersStream().listen(
      (orders) {
        if (!mounted) return;
        setState(() {
          _incomplete = orders;
          _incompleteError = null;
          _loadingIncomplete = false;
        });
      },
      onError: (Object error) {
        if (!mounted) return;
        setState(() {
          _incompleteError = error.toString();
          _loadingIncomplete = false;
        });
      },
    );
  }

  Future<void> _markOrderItemsPrepared(Map<String, dynamic> order) async {
    final orderId = (order['id'] ?? '').toString().trim();
    final items = order['items'] as List<dynamic>? ?? const [];
    final indexes = FirebaseService.unpreparedOrderItemIndexes(items);
    if (orderId.isNotEmpty && indexes.isNotEmpty) {
      await ApiService.setOrderItemsPrepared(
        orderId,
        indexes,
        prepared: true,
      );
    }
  }

  void _requireCompletedOrderResponse(Map<String, dynamic> response) {
    final result = response['data'];
    if (result is! Map || result['status'] != 'completed') {
      throw StateError('Order completion did not update the order status.');
    }
  }

  Future<void> _completeIncomplete(String orderId) async {
    if (orderId.isEmpty) return;
    final order = _incomplete.firstWhere(
      (candidate) => (candidate['id'] ?? '').toString() == orderId,
      orElse: () => const <String, dynamic>{},
    );
    if (order.isNotEmpty &&
        OrderAutoVoidPolicy.isExpired(
          createdAt: _createdAtOf(order),
          afterHours: _tableSettings.orderAutoVoidAfterHours,
        )) {
      _showInlineError(
        'This order has reached its automatic void time and cannot be completed.',
        operationContext: 'order',
      );
      return;
    }
    setState(() => _completingOrderId = orderId);
    try {
      if (order.isNotEmpty) await _markOrderItemsPrepared(order);
      final response = await ApiService.completeOrder(orderId);
      _requireCompletedOrderResponse(response);
      await SoundService.playOrderCompleted();
      if (!mounted) return;
      await _loadIncomplete();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Order completed. Stocks updated.')),
      );
    } catch (e) {
      _showInlineError(
        e,
        operationContext: 'order',
        onRetry: () => _completeIncomplete(orderId),
      );
    } finally {
      if (mounted) setState(() => _completingOrderId = '');
    }
  }

  Future<void> _completeAllIncomplete() async {
    if (_incomplete.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Complete All Incomplete Orders'),
        content: Text(
          'Are you sure you want to complete all ${_incomplete.length} incomplete orders?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.sageSuccess,
              foregroundColor: AppTheme.sageNavy,
            ),
            child: const Text('Complete All'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _completingAll = true);
    int completed = 0;
    int failed = 0;
    for (final order in _incomplete) {
      final id = (order['id'] ?? '').toString();
      if (id.isEmpty) continue;
      if (OrderAutoVoidPolicy.isExpired(
        createdAt: _createdAtOf(order),
        afterHours: _tableSettings.orderAutoVoidAfterHours,
      )) {
        failed++;
        continue;
      }
      try {
        await _markOrderItemsPrepared(order);
        final response = await ApiService.completeOrder(id);
        _requireCompletedOrderResponse(response);
        completed++;
      } catch (_) {
        failed++;
      }
    }

    if (!mounted) return;
    setState(() => _completingAll = false);
    await _loadIncomplete();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Completed $completed incomplete orders'
          '${failed > 0 ? ', $failed failed' : ''}. Stocks updated.',
        ),
      ),
    );
  }

  /// Mints a fresh today-orders stream.
  ///
  /// [FirebaseService.getTodayOrdersStream] returns a single-subscription
  /// stream, so it can only ever be listened to once. Leaving the Today view
  /// tears down the StreamBuilder's subscription, and re-entering would try to
  /// listen to that same exhausted stream and throw "Stream has already been
  /// listened to". Clearing the field first and always creating a new stream
  /// sidesteps that entirely.
  Future<void> _initOrdersStream({bool preserveExisting = false}) async {
    final now = DateTime.now();
    _ordersStreamDate = DateTime(now.year, now.month, now.day);
    if (preserveExisting) {
      if (mounted) setState(() => _isRefreshingToday = true);
    } else if (mounted) {
      setState(() => _ordersStream = null);
    }
    final stream = await FirebaseService.getTodayOrdersStream();
    if (!mounted) return;
    setState(() {
      _ordersStream = stream;
      _isRefreshingToday = false;
    });
  }

  Future<void> _loadHistory() async {
    setState(() {
      _loadingHistory = true;
      _historyError = null;
    });
    try {
      final orders = await FirebaseService.getOrderHistory();
      if (!mounted) return;
      setState(() {
        _history = orders;
        final keys = OrderHistoryDates.availableKeys(
          orders.map(_createdAtOf),
        );
        if (_historyDateFilter != null && !keys.contains(_historyDateFilter)) {
          _historyDateFilter = null;
        }
        _hasLoadedHistory = true;
        _loadingHistory = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _historyError = e.toString();
        _loadingHistory = false;
      });
    }
  }

  void _setView(_OrdersView view) {
    if (_view == view) return;
    if (view == _OrdersView.history && !widget.isAdmin) return;
    setState(() => _view = view);
    _syncBackHandler();
    if (view == _OrdersView.history) {
      if (_history.isEmpty && !_loadingHistory && !_hasLoadedHistory) {
        _loadHistory();
      }
      return;
    }
    if (view == _OrdersView.today) {
      _initOrdersStream();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_view == _OrdersView.history) {
      return RefreshIndicator(
        onRefresh: _loadHistory,
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              children: [
                _buildInlineErrorBanner(),
                _buildViewSwitch(),
                const SizedBox(height: 16),
                _buildIncompleteSection(),
                const SizedBox(height: 16),
                if (_loadingHistory && !_hasLoadedHistory)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: SizedBox(
                        height: 620, child: SkeletonOrders(history: true)),
                  )
                else if (_historyError != null)
                  _buildHistoryError()
                else ...[
                  _buildHistoryRangeBar(),
                  const SizedBox(height: 16),
                  _buildHistoryKpiRow(),
                  const SizedBox(height: 16),
                  _buildHistoryList(),
                ],
              ],
            ),
            if (_loadingHistory && _hasLoadedHistory)
              const Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: LinearProgressIndicator(minHeight: 2),
              ),
          ],
        ),
      );
    }

    if (_view == _OrdersView.tables) {
      return RefreshIndicator(
        onRefresh: _loadTableSettings,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
          children: [
            _buildInlineErrorBanner(),
            _buildViewSwitch(),
            const SizedBox(height: 16),
            _buildTablesSection(),
          ],
        ),
      );
    }

    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _ordersStream,
      builder: (context, snapshot) {
        final orders = snapshot.data ?? const <Map<String, dynamic>>[];

        return RefreshIndicator(
          onRefresh: () => _initOrdersStream(preserveExisting: true),
          child: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                children: [
                  _buildInlineErrorBanner(),
                  _buildViewSwitch(),
                  const SizedBox(height: 16),
                  if (_ordersStream == null)
                    const SizedBox(height: 620, child: SkeletonOrders()),
                  if (_ordersStream != null) ...[
                    _buildKpiRow(orders),
                    const SizedBox(height: 16),
                    _buildFilterBar(orders),
                    const SizedBox(height: 16),
                    _buildOrdersList(orders),
                  ],
                  // Incomplete orders live here rather than on the admin home
                  // dashboard, so all order work is on one page.
                  if (widget.isAdmin) ...[
                    const SizedBox(height: 16),
                    _buildIncompleteSection(),
                  ],
                ],
              ),
              if (_isRefreshingToday)
                const Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(minHeight: 2),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildViewSwitch() {
    return SegmentedButton<_OrdersView>(
      segments: [
        const ButtonSegment<_OrdersView>(
          value: _OrdersView.today,
          label: Text('Today'),
          icon: Icon(Icons.today, size: 18),
        ),
        const ButtonSegment<_OrdersView>(
          value: _OrdersView.tables,
          label: Text('Tables'),
          icon: Icon(Icons.table_restaurant_outlined, size: 18),
        ),
        if (widget.isAdmin)
          const ButtonSegment<_OrdersView>(
            value: _OrdersView.history,
            label: Text('History'),
            icon: Icon(Icons.history, size: 18),
          ),
      ],
      selected: {_view},
      onSelectionChanged: (selection) => _setView(selection.first),
    );
  }

  Widget _buildTablesSection() {
    final locksByTable = <int, Map<String, dynamic>>{};
    for (final lock in _tableLocks) {
      final table =
          FirebaseService.normalizeOrderTableNumber(lock['tableNumber']);
      if (table != null) locksByTable[table] = lock;
    }
    final count =
        (_tableSettings.tableCount <= 0 ? 0 : _tableSettings.tableCount);
    final occupied = locksByTable.values
        .where((l) => FirebaseService.tableSessionStatus(l) != 'available')
        .length;
    return SectionCard(
      title: 'Tables',
      icon: Icons.table_restaurant_outlined,
      badge: occupied.toString() + '/' + count.toString(),
      action: widget.isAdmin
          ? (_savingTableSettings
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2))
              : IconButton(
                  tooltip: 'Edit table count',
                  onPressed: _loadingTableSettings ? null : _editTableCount,
                  icon: const Icon(Icons.edit_outlined)))
          : null,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton.tonalIcon(
                onPressed:
                    (count < 2 || _loadingTableSettings || _mergeSubmitting)
                        ? null
                        : () {
                            setState(() {
                              if (_mergeMode) {
                                _cancelMergeMode();
                              } else {
                                _mergeMode = true;
                                _mergeAnchorTable = null;
                                _mergeMemberTables.clear();
                                _mergePulseController.repeat(reverse: true);
                              }
                            });
                          },
                icon: Icon(_mergeMode ? Icons.close : Icons.link),
                label: Text(_mergeMode ? 'Cancel merge' : 'Merge tables'),
              ),
              if (_mergeMode)
                FilledButton.icon(
                  onPressed: (_mergeAnchorTable != null &&
                          _mergeMemberTables.isNotEmpty &&
                          !_mergeSubmitting)
                      ? _confirmMergeSelection
                      : null,
                  icon: _mergeSubmitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white))
                      : const Icon(Icons.check),
                  label: const Text('Confirm merge'),
                ),
              Text(
                _mergeMode
                    ? (_mergeAnchorTable == null
                        ? 'Select an available table. The first table you select becomes the main (anchor) table.'
                        : 'Main table: Table ${_mergeAnchorTable!}. Select more available tables to merge, then confirm.')
                    : 'Merge tables for one group. Clearing any merged table restores them as separate tables.',
                style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        if (_tableLocksError != null)
          Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(_tableLocksError!,
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                      fontSize: 12))),
        if (_loadingTableSettings && _tableLocks.isEmpty)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: CircularProgressIndicator()))
        else
          LayoutBuilder(builder: (context, constraints) {
            const spacing = 12.0;
            const tileWidth = 220.0;
            final cols =
                ((constraints.maxWidth + spacing) / (tileWidth + spacing))
                    .floor()
                    .clamp(1, 8);
            final total = cols * tileWidth + (cols - 1) * spacing;
            final horizontalPad = ((constraints.maxWidth - total) / 2)
                .clamp(0.0, double.infinity);
            return Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPad),
              child: Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: [
                  for (int table = 1; table <= count; table++)
                    _buildTableCard(table, locksByTable[table]),
                ],
              ),
            );
          }),
      ]),
    );
  }

  Future<void> _editTableCount() async {
    var draft =
        (_tableSettings.tableCount <= 0 ? 0 : _tableSettings.tableCount);
    final saved = await showDialog<int>(
        context: context,
        builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
              return AlertDialog(
                title: const Text('Table count'),
                content: Row(mainAxisSize: MainAxisSize.min, children: [
                  IconButton(
                      onPressed:
                          draft > 1 ? () => setLocal(() => draft--) : null,
                      icon: const Icon(Icons.remove_circle_outline)),
                  Text(draft.toString(),
                      style: const TextStyle(
                          fontSize: 20, fontWeight: FontWeight.w700)),
                  IconButton(
                      onPressed: draft < PosSettings.maxTableCount
                          ? () => setLocal(() => draft++)
                          : null,
                      icon: const Icon(Icons.add_circle_outline)),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(ctx, draft),
                      child: const Text('Save'))
                ],
              );
            }));
    if (saved == null || !mounted) return;
    setState(() => _savingTableSettings = true);
    try {
      final next = _tableSettings.copyWith(tableCount: saved);
      await PosSettingsService.save(next);
      if (!mounted) return;
      setState(() {
        _tableSettings = next;
        _savingTableSettings = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _savingTableSettings = false);
      _showInlineError(e, operationContext: 'settings');
    }
  }

  Widget _buildTableCard(int table, Map<String, dynamic>? lock) {
    final mergedInto =
        lock == null ? null : FirebaseService.mergedIntoTableNumber(lock);
    final merged =
        lock != null && FirebaseService.tableSessionStatus(lock) == 'merged';
    final isMergedMember =
        merged || (mergedInto != null && mergedInto != table);
    Map<String, dynamic>? anchorLock = lock;
    if (isMergedMember && mergedInto != null) {
      for (final l in _tableLocks) {
        final t = FirebaseService.normalizeOrderTableNumber(l['tableNumber']);
        if (t == mergedInto) {
          anchorLock = l;
          break;
        }
      }
    }
    final displayLock = anchorLock ?? lock;
    final status = displayLock == null
        ? 'available'
        : FirebaseService.tableSessionStatus(displayLock);
    final activeOrderId =
        (displayLock?['activeOrderId'] ?? '').toString().trim();
    final activeIds = <String>{
      ...(((displayLock?['activeOrderIds'] as List?) ?? const [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)),
      if (activeOrderId.isNotEmpty) activeOrderId,
    };
    final activeCount = activeIds.length;
    final occupied = status == 'occupied';
    final awaitingClear = status == 'awaiting_clear';
    final mergedGroup = displayLock == null
        ? const <int>[]
        : FirebaseService.mergedTableNumbersFromLock(displayLock);
    final isMergedGroup = isMergedMember ||
        mergedGroup.length > 1 ||
        (lock != null && FirebaseService.isMergedTableLock(lock));
    final scheme = Theme.of(context).colorScheme;
    final color = occupied
        ? scheme.error
        : isMergedGroup
            ? scheme.tertiary
            : awaitingClear
                ? scheme.secondary
                : AppTheme.sageSuccess;
    final label = occupied
        ? (isMergedGroup ? 'Occupied (Merged)' : 'Occupied')
        : isMergedMember
            ? 'Merged'
            : isMergedGroup
                ? 'Merged group'
                : awaitingClear
                    ? 'Awaiting clear'
                    : 'Available';
    final clearing = _clearingTables.contains(table);
    final activeLabel = activeOrderId.isEmpty
        ? ''
        : (activeOrderId.length > 6
            ? activeOrderId.substring(0, 6)
            : activeOrderId);
    final groupLabel = mergedGroup.length > 1
        ? mergedGroup.join('+')
        : '${mergedInto ?? table}';
    final subtitle = isMergedMember
        ? 'Merged into Table ${mergedInto ?? table} ($groupLabel)${activeCount > 0 ? ' · Active orders: $activeCount' : ''}'
        : isMergedGroup
            ? 'Merged group: $groupLabel${activeCount > 0 ? ' · Active orders: $activeCount' : ''}'
            : activeCount > 0
                ? 'Active orders: $activeCount${activeLabel.isEmpty ? '' : ' (latest #$activeLabel)'}'
                : (awaitingClear ? 'No active order' : 'Ready for next guest');
    final canClear = lock != null &&
        !clearing &&
        activeCount == 0 &&
        (isMergedGroup || awaitingClear || occupied);
    final isAvailableForMerge = status == 'available';
    final isAnchor = _mergeMode && _mergeAnchorTable == table;
    final isSelectedMember = _mergeMode && _mergeMemberTables.contains(table);
    final isMergeSelectable = _mergeMode && isAvailableForMerge;
    final borderColor = isAnchor
        ? scheme.primary
        : isSelectedMember
            ? scheme.secondary
            : color.withValues(alpha: isMergeSelectable ? 0.9 : 0.35);
    final bgColor = isAnchor
        ? scheme.primaryContainer.withValues(alpha: 0.45)
        : isSelectedMember
            ? scheme.secondaryContainer.withValues(alpha: 0.35)
            : color.withValues(alpha: 0.08);

    Widget card = SizedBox(
      width: 220,
      height: 156,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: _mergeMode
            ? (isMergeSelectable ? () => _handleMergeTap(table, lock) : null)
            : () => _openTableDetails(
                table,
                lock ??
                    <String, dynamic>{
                      'tableNumber': table,
                      'status': 'available'
                    }),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: bgColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
                color: borderColor,
                width: (isAnchor || isSelectedMember) ? 2 : 1),
            boxShadow: isMergeSelectable
                ? [
                    BoxShadow(
                      color: scheme.primary.withValues(alpha: 0.18),
                      blurRadius: 10,
                      spreadRadius: 0.5,
                    ),
                  ]
                : null,
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(
                isAnchor
                    ? Icons.star
                    : isSelectedMember
                        ? Icons.link
                        : (isMergedGroup ? Icons.link : Icons.table_restaurant),
                color: isAnchor
                    ? scheme.primary
                    : (isSelectedMember ? scheme.secondary : color),
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                  child: Text('Table ' + table.toString(),
                      style: const TextStyle(fontWeight: FontWeight.w800))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: (isAnchor ? scheme.primary : color)
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(999)),
                child: Text(
                  isAnchor
                      ? 'Main'
                      : isSelectedMember
                          ? 'Selected'
                          : label,
                  style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isAnchor ? scheme.primary : color),
                ),
              ),
            ]),
            const SizedBox(height: 10),
            Text(
              isAnchor
                  ? 'Main table. Tap more available tables to merge into this one.'
                  : isSelectedMember
                      ? 'Will merge into Table ${_mergeAnchorTable ?? table}. Tap to unselect.'
                      : subtitle,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const Spacer(),
            if (!_mergeMode)
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonal(
                  onPressed:
                      canClear ? () => _clearTable(table, lock: lock) : null,
                  child: clearing
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(isMergedGroup ? 'Clear group' : 'Clear'),
                ),
              )
            else
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  isAnchor
                      ? 'Anchor table'
                      : isSelectedMember
                          ? 'Tap to remove'
                          : (isAvailableForMerge
                              ? (_mergeAnchorTable == null
                                  ? 'Tap to set as main'
                                  : 'Tap to merge')
                              : 'Not available'),
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: isMergeSelectable
                          ? scheme.primary
                          : scheme.onSurfaceVariant),
                ),
              ),
          ]),
        ),
      ),
    );

    if (isMergeSelectable && !isAnchor && !isSelectedMember) {
      card = AnimatedBuilder(
        animation: _mergePulseController,
        builder: (context, child) {
          final t = _mergePulseController.value;
          return Transform.scale(
            scale: 1 + (t * 0.015),
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: scheme.primary.withValues(alpha: 0.10 + (t * 0.18)),
                    blurRadius: 8 + (t * 10),
                    spreadRadius: 1 + (t * 2),
                  ),
                ],
              ),
              child: child,
            ),
          );
        },
        child: card,
      );
    }
    return card;
  }

  void _cancelMergeMode() {
    _mergeMode = false;
    _mergeAnchorTable = null;
    _mergeMemberTables.clear();
    _mergeSubmitting = false;
    _mergePulseController.stop();
    _mergePulseController.reset();
  }

  Future<void> _confirmMergeSelection() async {
    final anchor = _mergeAnchorTable;
    final members = _mergeMemberTables.toList()..sort();
    if (anchor == null || members.isEmpty || _mergeSubmitting) return;
    setState(() => _mergeSubmitting = true);
    try {
      await ApiService.mergeTables(anchorTable: anchor, memberTables: members);
      if (!mounted) return;
      setState(_cancelMergeMode);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text('Merged Tables ${[anchor, ...members].join(', ')}.')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _mergeSubmitting = false);
      _showInlineError(e, operationContext: 'order');
    }
  }

  void _handleMergeTap(int table, Map<String, dynamic>? lock) {
    if (!_mergeMode || _mergeSubmitting) return;
    final status =
        lock == null ? 'available' : FirebaseService.tableSessionStatus(lock);
    if (status != 'available') return;
    setState(() {
      if (_mergeAnchorTable == null) {
        _mergeAnchorTable = table;
        _mergeMemberTables.remove(table);
        return;
      }
      if (_mergeAnchorTable == table) {
        _mergeAnchorTable = null;
        _mergeMemberTables.clear();
        return;
      }
      if (_mergeMemberTables.contains(table)) {
        _mergeMemberTables.remove(table);
      } else {
        _mergeMemberTables.add(table);
      }
    });
  }

  Future<void> _clearTable(int tableNumber,
      {Map<String, dynamic>? lock}) async {
    final mergedGroup = lock == null
        ? const <int>[]
        : FirebaseService.mergedTableNumbersFromLock(lock);
    final merged = (lock != null &&
            FirebaseService.tableSessionStatus(lock) == 'merged') ||
        mergedGroup.length > 1;
    final groupLabel =
        mergedGroup.length > 1 ? mergedGroup.join(', ') : '$tableNumber';
    final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: Text(merged
                  ? 'Clear merged tables'
                  : 'Clear table ' + tableNumber.toString()),
              content: Text(
                merged
                    ? 'This clears the merged group (Tables $groupLabel) and restores them as separate available tables. Order history remains saved.'
                    : 'This marks the table as available for the next guest. The order history remains saved.',
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(merged ? 'Clear merged tables' : 'Clear table'))
              ],
            ));
    if (confirmed != true || !mounted) return;
    setState(() => _clearingTables.add(tableNumber));
    try {
      await ApiService.clearTable(tableNumber);
    } catch (e) {
      _showInlineError(e, operationContext: 'order');
    } finally {
      if (mounted) setState(() => _clearingTables.remove(tableNumber));
    }
  }

  Future<void> _openTableDetails(
      int tableNumber, Map<String, dynamic> lock) async {
    final anchor = FirebaseService.mergedIntoTableNumber(lock) ?? tableNumber;
    Map<String, dynamic> resolvedLock = lock;
    var resolvedTable = tableNumber;
    if (anchor != tableNumber) {
      // Member table: show the merged anchor's orders/details.
      resolvedTable = anchor;
      for (final l in _tableLocks) {
        final t = FirebaseService.normalizeOrderTableNumber(l['tableNumber']);
        if (t == anchor) {
          resolvedLock = l;
          break;
        }
      }
    } else if (FirebaseService.isMergedTableLock(lock)) {
      // Anchor of a merged group: keep it, but label clearly.
      resolvedTable = tableNumber;
    }
    final mergedGroup =
        FirebaseService.mergedTableNumbersFromLock(resolvedLock);
    await showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 820, maxHeight: 760),
          child: _TableDetailsSheet(
            tableNumber: resolvedTable,
            displayTableNumber: tableNumber,
            mergedGroup: mergedGroup,
            lock: resolvedLock,
            onShowOrder: (order) {
              Navigator.of(ctx).pop();
              _showOrderDetails(order);
            },
            onClear: () async {
              Navigator.of(ctx).pop();
              await _clearTable(resolvedTable, lock: resolvedLock);
            },
            onAddOrder: () async {
              Navigator.of(ctx).pop();
              await _createOrderForTable(resolvedTable);
            },
          ),
        ),
      ),
    );
  }

  Future<void> _createOrderForTable(int tableNumber) async {
    final tableSettings = await PosSettingsService.load();
    final menuResponse = await ApiService.getMenuItems();
    final menuData = menuResponse['data'];
    final menuItems = menuData is List
        ? menuData
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];
    if (!mounted) return;
    if (menuItems.isEmpty) {
      _showInlineError('No menu items available.', operationContext: 'order');
      return;
    }

    final mergedMemberToAnchor = <int, int>{};
    final mergedGroups = <int, List<int>>{};
    final occupiedTables = <int>{};
    final tablesWithActiveOrders = <int>{};
    for (final lock in _tableLocks) {
      final table =
          FirebaseService.normalizeOrderTableNumber(lock['tableNumber']);
      if (table == null) continue;
      final status = FirebaseService.tableSessionStatus(lock);
      if (status != 'available') occupiedTables.add(table);
      if (status == 'occupied') tablesWithActiveOrders.add(table);
      if (status == 'merged') {
        final anchor = FirebaseService.mergedIntoTableNumber(lock) ?? table;
        if (anchor != table) mergedMemberToAnchor[table] = anchor;
        mergedGroups[anchor] = FirebaseService.mergedTableNumbersFromLock(lock);
      }
      if (FirebaseService.isMergedTableLock(lock)) {
        final anchor = FirebaseService.mergedIntoTableNumber(lock) ?? table;
        mergedGroups[anchor] = FirebaseService.mergedTableNumbersFromLock(lock);
      }
    }
    final resolvedTableNumber =
        mergedMemberToAnchor[tableNumber] ?? tableNumber;

    final cart = <String, Map<String, dynamic>>{};
    var creating = false;
    String? localError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setLocal) {
        final total = cart.values.fold<double>(
            0.0,
            (sum, item) =>
                sum +
                (item['price'] as num).toDouble() *
                    (item['quantity'] as num).toInt());
        return AlertDialog(
          title: Text(
              'New order - Table $resolvedTableNumber${resolvedTableNumber != tableNumber ? ' (from $tableNumber)' : ''}'),
          content: SizedBox(
            width: 760,
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.68,
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                        'Add a new order for this table (including occupied/merged tables). Table stays occupied until you clear it. To merge, enter tables like 6,7,8 (first is main).',
                        style: TextStyle(
                            fontSize: 12,
                            color: Theme.of(ctx).colorScheme.onSurfaceVariant)),
                    if (localError != null)
                      Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(localError!,
                              style: TextStyle(
                                  color: Theme.of(ctx).colorScheme.error,
                                  fontSize: 12))),
                    const SizedBox(height: 10),
                    Expanded(
                      child: Row(children: [
                        Expanded(
                          flex: 3,
                          child: Builder(builder: (menuCtx) {
                            final grouped =
                                <String, List<Map<String, dynamic>>>{};
                            for (final item in menuItems) {
                              final raw =
                                  (item['category'] ?? '').toString().trim();
                              final cat = raw.isEmpty ? 'Uncategorized' : raw;
                              grouped.putIfAbsent(cat, () => []).add(item);
                            }
                            final categories = grouped.keys.toList()
                              ..sort((a, b) =>
                                  a.toLowerCase().compareTo(b.toLowerCase()));
                            return ListView.builder(
                              itemCount: categories.length,
                              itemBuilder: (_, sectionIndex) {
                                final cat = categories[sectionIndex];
                                final items = grouped[cat] ??
                                    const <Map<String, dynamic>>[];
                                return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                            12, 12, 12, 6),
                                        child: Row(children: [
                                          Text(cat,
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w800)),
                                          const SizedBox(width: 8),
                                          const Expanded(
                                              child: Divider(height: 1)),
                                        ]),
                                      ),
                                      ...items.map((item) {
                                        final id =
                                            (item['id'] ?? '').toString();
                                        final name =
                                            (item['name'] ?? 'Item').toString();
                                        final price =
                                            (item['price'] as num).toDouble();
                                        final available =
                                            item['isAvailable'] != false;
                                        final qty =
                                            ((cart[id]?['quantity'] as num?)
                                                    ?.toInt() ??
                                                0);
                                        final itemColor = available
                                            ? null
                                            : Theme.of(menuCtx)
                                                .colorScheme
                                                .error;
                                        return ListTile(
                                          dense: true,
                                          title: Text(name,
                                              style: TextStyle(
                                                  color: itemColor,
                                                  fontWeight: available
                                                      ? null
                                                      : FontWeight.w600)),
                                          subtitle: Text(
                                              '\u20b1${price.toStringAsFixed(2)}${available ? '' : ' \u00b7 unavailable'}',
                                              style:
                                                  TextStyle(color: itemColor)),
                                          trailing: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                IconButton(
                                                    icon: const Icon(Icons
                                                        .remove_circle_outline),
                                                    onPressed: (!available &&
                                                                qty == 0) ||
                                                            qty <= 0
                                                        ? null
                                                        : () => setLocal(() {
                                                              final next =
                                                                  qty - 1;
                                                              if (next <= 0) {
                                                                cart.remove(id);
                                                              } else {
                                                                cart[id]![
                                                                        'quantity'] =
                                                                    next;
                                                              }
                                                            })),
                                                Text(qty.toString()),
                                                IconButton(
                                                    icon: const Icon(Icons
                                                        .add_circle_outline),
                                                    onPressed: !available
                                                        ? null
                                                        : () => setLocal(() {
                                                              cart[id] = {
                                                                'id': id,
                                                                'name': name,
                                                                'price': price,
                                                                'quantity':
                                                                    qty + 1
                                                              };
                                                            })),
                                              ]),
                                        );
                                      }),
                                    ]);
                              },
                            );
                          }),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          flex: 2,
                          child: Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                                border: Border.all(
                                    color: Theme.of(ctx)
                                        .colorScheme
                                        .outlineVariant),
                                borderRadius: BorderRadius.circular(12)),
                            child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Order items',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 8),
                                  Expanded(
                                    child: cart.isEmpty
                                        ? const Center(
                                            child: Text('No items selected'))
                                        : ListView(
                                            children: cart.values.map((item) {
                                            final qty =
                                                (item['quantity'] as num)
                                                    .toInt();
                                            final price = (item['price'] as num)
                                                .toDouble();
                                            return Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      vertical: 4),
                                              child: Row(children: [
                                                Expanded(
                                                    child: Text(qty.toString() +
                                                        ' x ' +
                                                        (item['name'] ?? '')
                                                            .toString())),
                                                Text(
                                                    '₱${(qty * price).toStringAsFixed(2)}'),
                                              ]),
                                            );
                                          }).toList()),
                                  ),
                                  const Divider(),
                                  Row(children: [
                                    const Expanded(
                                        child: Text('Total',
                                            style: TextStyle(
                                                fontWeight: FontWeight.w700))),
                                    Text('₱${total.toStringAsFixed(2)}',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.w800))
                                  ]),
                                ]),
                          ),
                        ),
                      ]),
                    ),
                  ]),
            ),
          ),
          actions: [
            TextButton(
                onPressed: creating ? null : () => Navigator.of(ctx).pop(),
                child: const Text('Cancel')),
            FilledButton.icon(
              onPressed: creating || cart.isEmpty
                  ? null
                  : () async {
                      setLocal(() {
                        creating = true;
                        localError = null;
                      });
                      try {
                        final finalization = await showOrderFinalizationDialog(
                          context,
                          totalAmount: total,
                          gcashConfig: GcashPaymentConfig(
                            enabled: tableSettings.gcashEnabled,
                            accountName: tableSettings.gcashAccountName,
                            accountNumber: tableSettings.gcashAccountNumber,
                            qrBase64: tableSettings.gcashQrBase64,
                          ),
                          tableSelection: OrderTableSelection(
                            enabled: tableSettings.tableSelectionEnabled,
                            tableCount: tableSettings.tableCount,
                            occupiedTables: occupiedTables,
                            tablesWithActiveOrders: tablesWithActiveOrders,
                            mergedMemberToAnchor: mergedMemberToAnchor,
                            mergedGroups: mergedGroups,
                            initialTableNumber: resolvedTableNumber,
                            allowOccupiedSelection: true,
                            lockTableSelection: true,
                          ),
                        );
                        if (finalization == null) {
                          setLocal(() => creating = false);
                          return;
                        }
                        final orderItems = cart.values
                            .map((item) => {
                                  'id': item['id'],
                                  'name': item['name'],
                                  'price': item['price'],
                                  'quantity': item['quantity']
                                })
                            .toList();
                        final created = await ApiService.createOrder(
                          items: orderItems,
                          paymentMethod: finalization.payment.method,
                          completeNow: false,
                          amountReceived: finalization.payment.amountReceived,
                          change: finalization.payment.change,
                          referenceNumber: finalization.payment.referenceNumber,
                          paymentStatus: finalization.payment.paymentStatus,
                          tableNumber:
                              finalization.tableNumber ?? resolvedTableNumber,
                        );
                        _autoPrintKitchenTicket(
                          order: (created['data'] as Map?)
                                  ?.cast<String, dynamic>() ??
                              <String, dynamic>{},
                          items: orderItems,
                          tableNumber:
                              finalization.tableNumber ?? resolvedTableNumber,
                        );
                        if (!mounted) return;
                        Navigator.of(ctx).pop();
                        final createdTable =
                            finalization.tableNumber ?? resolvedTableNumber;
                        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                            content: Text(
                                'Order created for Table $createdTable.')));
                      } catch (e) {
                        setLocal(() {
                          creating = false;
                          localError =
                              ErrorMessageHelper.getUserFriendlyMessage(e,
                                  operationContext: 'order');
                        });
                      }
                    },
              icon: creating
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.add_shopping_cart),
              label: const Text('Create order'),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildHistoryError() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(
        children: [
          EmptyState(
            icon: Icons.cloud_off,
            title: 'Could not load history',
            subtitle:
                "We couldn't load your orders right now. Please try again.",
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: _loadHistory,
            icon: const Icon(Icons.refresh),
            label: const Text('Retry'),
          ),
        ],
      ),
    );
  }

  Widget _buildIncompleteSection() {
    if (_loadingIncomplete && _incomplete.isEmpty) {
      return const SectionCard(
        title: 'Incomplete Orders',
        icon: Icons.pending_actions_outlined,
        iconColor: Colors.red,
        child: SizedBox(height: 220, child: SkeletonOrders(compact: true)),
      );
    }

    if (_incompleteError != null && _incomplete.isEmpty) {
      return SectionCard(
        title: 'Incomplete Orders',
        icon: Icons.pending_actions_outlined,
        iconColor: Theme.of(context).colorScheme.error,
        child: Column(
          children: [
            EmptyState(
              icon: Icons.cloud_off,
              title: 'Could not load incomplete orders',
              subtitle:
                  "We couldn't load these orders right now. Please try again.",
            ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _loadIncomplete,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    return SectionCard(
      title: 'Incomplete Orders',
      icon: Icons.pending_actions_outlined,
      iconColor: Colors.red,
      badge: _incomplete.isEmpty ? null : '${_incomplete.length}',
      action: (_incomplete.isEmpty || _completingAll)
          ? (_completingAll
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : null)
          : TextButton.icon(
              onPressed: _completeAllIncomplete,
              icon: const Icon(Icons.done_all, size: 18),
              label: const Text('Complete All'),
              style: TextButton.styleFrom(
                foregroundColor: AppTheme.sageSuccess,
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
            ),
      child: _incomplete.isEmpty
          ? const EmptyState(
              icon: Icons.check_circle_outline,
              title: 'No incomplete orders',
              subtitle:
                  'Orders opened on an earlier day that are still pending will appear here.',
            )
          : Column(
              children: [
                Text(
                  'Orders from previous days that still need completion:',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                for (final order in _incomplete)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _OrderRow(
                      order: order,
                      showDate: true,
                      showCreator: true,
                      autoVoidAfterHours:
                          _tableSettings.orderAutoVoidAfterHours,
                      autoVoidWarningMinutes:
                          _tableSettings.orderAutoVoidWarningMinutes,
                      isCompleting: _completingOrderId == (order['id'] ?? ''),
                      onTap: () => _showOrderDetails(order),
                      onComplete: () =>
                          _completeIncomplete((order['id'] ?? '').toString()),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildHistoryRangeBar() {
    final dateKeys = OrderHistoryDates.availableKeys(
      _history.map(_createdAtOf),
    );
    final selectedDate =
        _historyDateFilter != null && dateKeys.contains(_historyDateFilter)
            ? _historyDateFilter!
            : OrderHistoryDates.allKey;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ResponsiveSearchField(
          tooltip: 'Search orders',
          fieldBuilder: (fieldContext, {required bool autofocus}) => TextField(
            autofocus: autofocus,
            controller: _searchController,
            onChanged: (value) => setState(() => _searchQuery = value),
            decoration: InputDecoration(
              hintText: 'Search by order number or item',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    ),
              isDense: true,
              filled: true,
              fillColor:
                  Theme.of(fieldContext).colorScheme.surfaceContainerHighest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(Icons.calendar_month_outlined, size: 20),
              const SizedBox(width: 8),
              const Text('Date'),
              const SizedBox(width: 12),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: selectedDate,
                    items: [
                      const DropdownMenuItem(
                        value: OrderHistoryDates.allKey,
                        child: Text('All dates'),
                      ),
                      for (final key in dateKeys)
                        DropdownMenuItem(
                          value: key,
                          child: Text(
                            OrderHistoryDates.label(key),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (value) {
                      setState(() {
                        _historyDateFilter =
                            value == OrderHistoryDates.allKey ? null : value;
                      });
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in _StatusFilter.values)
              ChoiceChip(
                label: Text(
                  '${filter.label} (${_filteredHistory().where((o) => filter.matches(_statusKeyOf(o))).length})',
                ),
                selected: _statusFilter == filter,
                onSelected: (_) => setState(() => _statusFilter = filter),
              ),
          ],
        ),
      ],
    );
  }

  List<Map<String, dynamic>> _filteredHistory() {
    final query = _searchQuery.trim().toLowerCase();
    return _history.where((o) {
      final created = _createdAtOf(o);
      if (_historyDateFilter != null &&
          OrderHistoryDates.key(created) != _historyDateFilter) {
        return false;
      }
      return _statusFilter.matches(_statusKeyOf(o)) && _matchesQuery(o, query);
    }).toList();
  }

  Widget _buildHistoryKpiRow() {
    final visible = _filteredHistory();
    final completed =
        visible.where((o) => _statusKeyOf(o) == 'completed').toList();
    final revenue = completed.fold<double>(
      0,
      (sum, o) => sum + ((o['totalAmount'] as num?)?.toDouble() ?? 0.0),
    );
    final scheme = Theme.of(context).colorScheme;

    final cards = <Widget>[
      KpiCard(
        title: 'Orders',
        value: '${visible.length}',
        icon: Icons.receipt_long_outlined,
        color: scheme.tertiary,
        description:
            'Orders in the current view/filter (includes all statuses shown).',
      ),
      KpiCard(
        title: 'Completed',
        value: '${completed.length}',
        icon: Icons.check_circle_outline,
        color: AppTheme.sageSuccess,
        description: 'Orders marked completed in the current view.',
      ),
      KpiCard(
        title: 'Items Sold',
        value: '${_totalItems(visible)}',
        icon: Icons.shopping_bag_outlined,
        color: scheme.secondary,
        description: 'Total item quantity from orders in the current view.',
      ),
      KpiCard(
        title: 'Revenue',
        value: '₱${revenue.toStringAsFixed(0)}',
        icon: Icons.attach_money,
        color: AppTheme.sageAccent,
        description:
            'Total from completed orders in the current view (stored order totals; not a net/gross sales split).',
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 900 ? 4 : 2;
        final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }

  int _totalItems(List<Map<String, dynamic>> orders) {
    var total = 0;
    for (final order in orders) {
      final items = order['items'];
      if (items is List) {
        for (final item in items) {
          if (item is Map) {
            final qty = item['quantity'];
            total += qty is num ? qty.toInt() : 1;
          }
        }
      }
    }
    return total;
  }

  Widget _buildHistoryList() {
    final visible = _filteredHistory();

    return SectionCard(
      title: 'Completed Orders History',
      icon: Icons.history,
      badge: '${visible.length}',
      child: _history.isEmpty
          ? const EmptyState(
              icon: Icons.history,
              title: 'No past orders',
              subtitle: 'Completed orders from previous days will appear here.',
            )
          : visible.isEmpty
              ? const EmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  title: 'No matching orders',
                  subtitle: 'Try a different range, status or search term.',
                )
              : Column(
                  children: [
                    for (final entry in OrderHistoryDates.groupByDate(
                      visible,
                      _createdAtOf,
                    ).entries) ...[
                      _HistoryDateHeader(
                        label: OrderHistoryDates.label(entry.key),
                        count: entry.value.length,
                      ),
                      for (final order in entry.value)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _OrderRow(
                            order: order,
                            showDate: true,
                            showCreator: widget.isAdmin,
                            autoVoidAfterHours:
                                _tableSettings.orderAutoVoidAfterHours,
                            autoVoidWarningMinutes:
                                _tableSettings.orderAutoVoidWarningMinutes,
                            onTap: () => _showOrderDetails(order),
                          ),
                        ),
                    ],
                  ],
                ),
    );
  }

  // Summary tiles
  Widget _buildKpiRow(List<Map<String, dynamic>> orders) {
    final scheme = Theme.of(context).colorScheme;
    final completed =
        orders.where((o) => _statusKeyOf(o) == 'completed').toList();
    final pending = orders.where((o) => _statusKeyOf(o) == 'pending').length;
    final revenue = completed.fold<double>(
      0,
      (sum, o) => sum + ((o['totalAmount'] as num?)?.toDouble() ?? 0.0),
    );

    final cards = <Widget>[
      KpiCard(
        title: 'Total Orders',
        value: '${orders.length}',
        icon: Icons.receipt_long_outlined,
        color: scheme.tertiary,
        description: 'All orders in the current view/filter.',
      ),
      KpiCard(
        title: 'Pending',
        value: '$pending',
        icon: Icons.schedule,
        color: scheme.secondary,
        description: 'Orders not completed/cancelled in the current view.',
      ),
      KpiCard(
        title: 'Completed',
        value: '${completed.length}',
        icon: Icons.check_circle_outline,
        color: AppTheme.sageSuccess,
        description: 'Orders marked completed in the current view.',
      ),
      KpiCard(
        title: 'Revenue',
        value: '₱${revenue.toStringAsFixed(0)}',
        icon: Icons.attach_money,
        color: AppTheme.sageAccent,
        description:
            'Total from completed orders in the current view (stored order totals; not a net/gross sales split).',
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 900 ? 4 : 2;
        final width = (constraints.maxWidth - (columns - 1) * 12) / columns;
        return Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            for (final card in cards) SizedBox(width: width, child: card),
          ],
        );
      },
    );
  }

  // Filter + search
  Widget _buildFilterBar(List<Map<String, dynamic>> orders) {
    final scheme = Theme.of(context).colorScheme;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ResponsiveSearchField(
          tooltip: 'Search orders',
          fieldBuilder: (fieldContext, {required bool autofocus}) => TextField(
            autofocus: autofocus,
            controller: _searchController,
            onChanged: (value) => setState(() => _searchQuery = value),
            decoration: InputDecoration(
              hintText: 'Search by order number or item',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear',
                      icon: const Icon(Icons.close),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    ),
              isDense: true,
              filled: true,
              fillColor: scheme.surfaceContainerHighest,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final filter in _StatusFilter.values)
              ChoiceChip(
                label: Text(
                  '${filter.label} (${orders.where((o) => filter.matches(_statusKeyOf(o))).length})',
                ),
                selected: _statusFilter == filter,
                onSelected: (_) => setState(() => _statusFilter = filter),
              ),
          ],
        ),
      ],
    );
  }

  // List
  Widget _buildOrdersList(List<Map<String, dynamic>> orders) {
    final query = _searchQuery.trim().toLowerCase();
    final visible = orders
        .where((o) => _statusFilter.matches(_statusKeyOf(o)))
        .where((o) => _matchesQuery(o, query))
        .toList();

    return SectionCard(
      title: "Today's Orders",
      icon: Icons.receipt_long_outlined,
      badge: '${visible.length}',
      child: orders.isEmpty
          ? const EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'No orders yet today',
              subtitle: 'Orders placed today will appear here.',
            )
          : visible.isEmpty
              ? const EmptyState(
                  icon: Icons.filter_alt_off_outlined,
                  title: 'No matching orders',
                  subtitle: 'Try a different status or search term.',
                )
              : Column(
                  children: [
                    for (final order in visible)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _OrderRow(
                          order: order,
                          showCreator: widget.isAdmin,
                          autoVoidAfterHours:
                              _tableSettings.orderAutoVoidAfterHours,
                          autoVoidWarningMinutes:
                              _tableSettings.orderAutoVoidWarningMinutes,
                          onTap: () => _showOrderDetails(order),
                        ),
                      ),
                  ],
                ),
    );
  }

  bool _matchesQuery(Map<String, dynamic> order, String query) {
    if (query.isEmpty) return true;
    if ((order['id'] ?? '').toString().toLowerCase().contains(query)) {
      return true;
    }
    final items = order['items'];
    if (items is List) {
      for (final item in items) {
        if (item is Map &&
            (item['name'] ?? '').toString().toLowerCase().contains(query)) {
          return true;
        }
      }
    }
    return false;
  }

  // Order details
  void _showOrderDetails(Map<String, dynamic> order) {
    final id = (order['id'] ?? '').toString();
    final items = order['items'] as List<dynamic>? ?? [];
    final total = (order['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final status = (order['status'] ?? 'unknown').toString();
    final createdAt = order['createdAt'];
    final normalizedStatus = status.trim().toLowerCase();
    final isActive = FirebaseService.isActiveOrderStatus(normalizedStatus);
    final isCompleted = normalizedStatus == 'completed';
    final autoVoidDeadline = OrderAutoVoidPolicy.deadline(
      _createdAtOf(order),
      _tableSettings.orderAutoVoidAfterHours,
    );
    final autoVoidWarningStartsAt = OrderAutoVoidPolicy.warningStartsAt(
      createdAt: _createdAtOf(order),
      afterHours: _tableSettings.orderAutoVoidAfterHours,
      warningMinutes: _tableSettings.orderAutoVoidWarningMinutes,
    );
    final autoVoidTicker =
        Stream<int>.periodic(const Duration(seconds: 1), (tick) => tick)
            .asBroadcastStream();
    final createdByName = (order['createdByName'] ?? '').toString().trim();

    final paymentMethod = (order['paymentMethod'] ?? '').toString().trim();
    final paymentStatus = (order['paymentStatus'] ?? '').toString().trim();
    final referenceNumber = (order['referenceNumber'] ?? '').toString().trim();
    final amountReceived = (order['amountReceived'] as num?)?.toDouble();
    final changeDue = (order['change'] as num?)?.toDouble();
    final hasPaymentDetails = !isActive &&
        paymentMethod.isNotEmpty &&
        (paymentStatus.isNotEmpty ||
            referenceNumber.isNotEmpty ||
            amountReceived != null);
    final paymentStatusLabel = paymentStatus.isEmpty
        ? ''
        : ' - ${paymentStatus[0].toUpperCase()}${paymentStatus.substring(1)}';

    String? formattedDate;
    if (createdAt != null) {
      if (createdAt is Timestamp) {
        formattedDate = _formatDateTime(createdAt.toDate());
      } else if (createdAt is DateTime) {
        formattedDate = _formatDateTime(createdAt);
      }
    }

    if (!mounted) return;

    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final prepared = <int, bool>{
          for (var i = 0; i < items.length; i++)
            i: FirebaseService.orderItemServedQty(items[i]) >=
                FirebaseService.orderItemQuantity(items[i]),
        };
        var savingIndex = -1;
        var checkingAll = false;
        var completing = false;

        return StatefulBuilder(builder: (context, setDialogState) {
          final allPrepared = items.isEmpty ||
              List.generate(items.length, (i) => i)
                  .every((i) => prepared[i] == true);

          Future<void> setPrepared(int index, bool value) async {
            if (savingIndex != -1 || checkingAll || completing) return;
            final previous = prepared[index] ?? false;
            setDialogState(() {
              savingIndex = index;
              prepared[index] = value;
            });
            try {
              await ApiService.setOrderItemPrepared(id, index, prepared: value);
            } catch (e) {
              if (!dialogContext.mounted) return;
              setDialogState(() => prepared[index] = previous);
              if (mounted) _showInlineError(e, operationContext: 'order');
            } finally {
              if (dialogContext.mounted) setDialogState(() => savingIndex = -1);
            }
          }

          Future<void> checkAll() async {
            if (checkingAll || completing || allPrepared) return;
            final indexes = <int>[
              for (var i = 0; i < items.length; i++)
                if (prepared[i] != true) i
            ];
            if (indexes.isEmpty) return;
            setDialogState(() {
              checkingAll = true;
              for (final i in indexes) prepared[i] = true;
            });
            try {
              await ApiService.setOrderItemsPrepared(id, indexes,
                  prepared: true);
            } catch (e) {
              if (dialogContext.mounted) {
                setDialogState(() {
                  for (final i in indexes) prepared[i] = false;
                });
              }
              if (mounted) _showInlineError(e, operationContext: 'order');
            } finally {
              if (dialogContext.mounted)
                setDialogState(() => checkingAll = false);
            }
          }

          Future<void> complete() async {
            if (completing || !allPrepared) return;
            if (autoVoidDeadline != null &&
                !DateTime.now().isBefore(autoVoidDeadline)) {
              _showInlineError(
                'This order has reached its automatic void time.',
                operationContext: 'order',
              );
              return;
            }
            setDialogState(() => completing = true);
            var printReceipt = false;
            GcashPaymentConfig gcashConfig = const GcashPaymentConfig();
            final isCreatedToday =
                DateUtils.isSameDay(_createdAtOf(order), DateTime.now());
            try {
              final settings = await PosSettingsService.load();
              printReceipt = isCreatedToday &&
                  settings.receiptPrintingEnabled &&
                  settings.autoPrintReceiptEnabled;
              gcashConfig = GcashPaymentConfig(
                enabled: settings.gcashEnabled,
                accountName: settings.gcashAccountName,
                accountNumber: settings.gcashAccountNumber,
                qrBase64: settings.gcashQrBase64,
              );
            } catch (_) {}
            if (!mounted) return;
            final onDuty = await _ensureOnDutyForCompletion();
            if (!onDuty) {
              if (!dialogContext.mounted) return;
              setDialogState(() => completing = false);
              await _showNotOnDutyDialog(dialogContext);
              return;
            }

            PaymentDetails? details;
            final hasCapturedPayment = paymentMethod.trim().isNotEmpty &&
                (paymentStatus.trim().isNotEmpty ||
                    amountReceived != null ||
                    referenceNumber.trim().isNotEmpty);
            if (hasCapturedPayment) {
              final confirm = await showDialog<bool>(
                context: dialogContext,
                builder: (ctx) => AlertDialog(
                  title: const Text('Complete order'),
                  content: Text(
                      'Use captured payment: ${paymentMethodLabel(paymentMethod)}' +
                          (paymentStatus.trim().isEmpty
                              ? ''
                              : ' (${paymentStatus.trim()})') +
                          '. This will deduct inventory.'),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('Cancel')),
                    FilledButton(
                        onPressed: () => Navigator.of(ctx).pop(true),
                        child: const Text('Complete')),
                  ],
                ),
              );
              if (confirm != true) {
                if (dialogContext.mounted)
                  setDialogState(() => completing = false);
                return;
              }
              details = PaymentDetails(
                method: paymentMethod,
                amountReceived: amountReceived,
                change: changeDue,
                referenceNumber:
                    referenceNumber.isEmpty ? null : referenceNumber,
                paymentStatus: paymentStatus.isEmpty ? 'paid' : paymentStatus,
              );
            } else {
              details = await showPaymentDetailsDialog(
                dialogContext,
                totalAmount: total,
                gcashConfig: gcashConfig,
              );
            }
            if (details == null) {
              if (dialogContext.mounted)
                setDialogState(() => completing = false);
              return;
            }
            final paymentDetails = details;
            if (autoVoidDeadline != null &&
                !DateTime.now().isBefore(autoVoidDeadline)) {
              if (dialogContext.mounted) {
                setDialogState(() => completing = false);
              }
              if (mounted) {
                _showInlineError(
                  'This order has reached its automatic void time.',
                  operationContext: 'order',
                );
              }
              return;
            }
            try {
              final completion = await ApiService.completeOrder(
                id,
                paymentMethod: paymentDetails.method,
                amountReceived: paymentDetails.amountReceived,
                change: paymentDetails.change,
                referenceNumber: paymentDetails.referenceNumber,
                paymentStatus: paymentDetails.paymentStatus,
              );
              _requireCompletedOrderResponse(completion);
              await SoundService.playOrderCompleted();
              if (!mounted) return;
              final completedAt = DateTime.now();
              setState(() {
                _history = _history.map((cachedOrder) {
                  if ((cachedOrder['id'] ?? '').toString() != id) {
                    return cachedOrder;
                  }
                  return {
                    ...cachedOrder,
                    'status': 'completed',
                    'completedAt': completedAt,
                    'updatedAt': completedAt,
                    'paymentMethod': paymentDetails.method,
                    if (paymentDetails.amountReceived != null)
                      'amountReceived': paymentDetails.amountReceived,
                    if (paymentDetails.change != null)
                      'change': paymentDetails.change,
                    if (paymentDetails.referenceNumber != null)
                      'referenceNumber': paymentDetails.referenceNumber,
                    'paymentStatus': paymentDetails.paymentStatus,
                  };
                }).toList();
                _incomplete = _incomplete
                    .where((cachedOrder) =>
                        (cachedOrder['id'] ?? '').toString() != id)
                    .toList();
              });
              Navigator.of(dialogContext).pop();
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Order completed successfully.')));
              if (printReceipt) {
                unawaited(_printCompletedOrderReceipt(
                    orderId: id,
                    order: order,
                    total: total,
                    details: paymentDetails));
              }
            } catch (e) {
              if (dialogContext.mounted)
                setDialogState(() => completing = false);
              if (!mounted) return;
              _showInlineError(e, operationContext: 'order');
            }
          }

          return AlertDialog(
            title: Text(id.isEmpty
                ? 'Order Details'
                : 'Order #${id.substring(0, id.length > 8 ? 8 : id.length)}'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Status: ${status.toUpperCase()}',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Text('₱${total.toStringAsFixed(2)}'),
                    if (hasPaymentDetails) ...[
                      const SizedBox(height: 4),
                      Text(
                          'Payment: ${paymentMethodLabel(paymentMethod)}$paymentStatusLabel'),
                      if (referenceNumber.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text('Reference #: $referenceNumber')
                      ],
                      if (amountReceived != null) ...[
                        const SizedBox(height: 4),
                        Text('₱${amountReceived.toStringAsFixed(2)}')
                      ],
                      if (changeDue != null) ...[
                        const SizedBox(height: 4),
                        Text('₱${changeDue.toStringAsFixed(2)}')
                      ],
                    ],
                    if (formattedDate != null) ...[
                      const SizedBox(height: 4),
                      Text('Created: $formattedDate')
                    ],
                    if (createdByName.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text('Created by: $createdByName')
                    ],
                    if (isActive && autoVoidDeadline != null)
                      StreamBuilder<int>(
                        stream: autoVoidTicker,
                        initialData: 0,
                        builder: (context, snapshot) {
                          final now = DateTime.now();
                          if (autoVoidWarningStartsAt != null &&
                              now.isBefore(autoVoidWarningStartsAt)) {
                            return const SizedBox.shrink();
                          }
                          final remaining = autoVoidDeadline.difference(now);
                          final message = remaining.isNegative
                              ? 'Automatic void is processing.'
                              : 'Automatically voids in ${OrderAutoVoidPolicy.remainingText(autoVoidDeadline, now: now)}';
                          return Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              message,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          );
                        },
                      ),
                    if (_waitTimeText(order) != null) ...[
                      const SizedBox(height: 4),
                      Text(_waitTimeText(order)!,
                          style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: isCompleted
                                  ? Theme.of(context).colorScheme.primary
                                  : Theme.of(context).colorScheme.error)),
                    ],
                    const SizedBox(height: 16),
                    Row(children: [
                      const Expanded(
                          child: Text('Items:',
                              style: TextStyle(fontWeight: FontWeight.bold))),
                      if (isActive)
                        TextButton.icon(
                          onPressed: allPrepared || checkingAll || completing
                              ? null
                              : checkAll,
                          icon: checkingAll
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.done_all, size: 18),
                          label: const Text('Check all items'),
                        ),
                    ]),
                    const SizedBox(height: 8),
                    ...List.generate(items.length, (index) {
                      final item = items[index];
                      final name = (item is Map
                          ? (item['name'] ?? 'Unknown').toString()
                          : 'Unknown');
                      final qty = (item is Map ? (item['quantity'] ?? 1) : 1);
                      final price = (item is Map
                          ? (item['price'] as num).toDouble()
                          : 0.0);
                      final isPrepared = prepared[index] == true;
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Row(children: [
                          if (isActive)
                            Checkbox(
                              value: isPrepared,
                              onChanged: (savingIndex != -1 ||
                                      checkingAll ||
                                      completing)
                                  ? null
                                  : (v) => setPrepared(index, v == true),
                            )
                          else
                            Icon(
                                isPrepared
                                    ? Icons.check_circle
                                    : Icons.radio_button_unchecked,
                                size: 18,
                                color: isPrepared
                                    ? AppTheme.sageSuccess
                                    : Theme.of(context).colorScheme.outline),
                          const SizedBox(width: 6),
                          Expanded(
                              child: Text('$qty x $name',
                                  style: TextStyle(
                                      decoration: isPrepared
                                          ? TextDecoration.lineThrough
                                          : null,
                                      color: isPrepared
                                          ? Theme.of(context)
                                              .colorScheme
                                              .onSurfaceVariant
                                          : null))),
                          Text(
                              '₱${(price * (qty is num ? qty.toDouble() : 1.0)).toStringAsFixed(2)}'),
                        ]),
                      );
                    }),
                    if (isActive && !allPrepared)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                            'Check all items before completing this order.',
                            style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).colorScheme.error)),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              if (isActive) ...[
                StreamBuilder<int>(
                  stream: autoVoidTicker,
                  initialData: 0,
                  builder: (context, snapshot) {
                    final expired = autoVoidDeadline != null &&
                        !DateTime.now().isBefore(autoVoidDeadline);
                    return FilledButton.icon(
                      onPressed: (!allPrepared || completing || expired)
                          ? null
                          : complete,
                      icon: completing
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.check_circle),
                      label: const Text('Complete'),
                      style: FilledButton.styleFrom(
                        backgroundColor: AppTheme.sageSuccess,
                        foregroundColor: AppTheme.sageNavy,
                      ),
                    );
                  },
                ),
                FilledButton.icon(
                  onPressed: completing
                      ? null
                      : () {
                          Navigator.of(dialogContext).pop();
                          _showEditOrderDialog(order);
                        },
                  icon: const Icon(Icons.edit),
                  label: const Text('Edit'),
                  style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.sageBlue),
                ),
                FilledButton.icon(
                  onPressed: completing
                      ? null
                      : () async {
                          final controller = TextEditingController();
                          final confirmed = await showDialog<bool>(
                            context: dialogContext,
                            builder: (ctx) => AlertDialog(
                              title: const Text('Void Order'),
                              content: TextField(
                                  controller: controller,
                                  decoration: const InputDecoration(
                                      labelText: 'Reason (optional)',
                                      hintText: 'Enter reason for voiding'),
                                  maxLines: 2),
                              actions: [
                                TextButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(false),
                                    child: const Text('Cancel')),
                                FilledButton(
                                    onPressed: () =>
                                        Navigator.of(ctx).pop(true),
                                    style: FilledButton.styleFrom(
                                        backgroundColor: Colors.red),
                                    child: const Text('Void')),
                              ],
                            ),
                          );
                          if (confirmed != true) {
                            controller.dispose();
                            return;
                          }
                          try {
                            await ApiService.voidOrder(id,
                                reason: controller.text);
                            if (!mounted) return;
                            Navigator.of(dialogContext).pop();
                            ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content:
                                        Text('Order voided successfully.')));
                          } catch (e) {
                            if (dialogContext.mounted)
                              Navigator.of(dialogContext).pop();
                            if (!mounted) return;
                            _showInlineError(e, operationContext: 'order');
                          } finally {
                            controller.dispose();
                          }
                        },
                  icon: const Icon(Icons.cancel),
                  label: const Text('Void'),
                  style: FilledButton.styleFrom(backgroundColor: Colors.red),
                ),
              ],
              TextButton.icon(
                onPressed: () {
                  Navigator.of(dialogContext).pop();
                  unawaited(
                      _printKitchenTicketForOrder(orderId: id, order: order));
                },
                icon: const Icon(Icons.restaurant_menu_outlined),
                label: const Text('Print kitchen ticket'),
              ),
              if (isCompleted)
                TextButton.icon(
                  onPressed: () {
                    Navigator.of(dialogContext).pop();
                    unawaited(_printCompletedOrderReceipt(
                        orderId: id,
                        order: order,
                        total: total,
                        details: null,
                        force: true));
                  },
                  icon: const Icon(Icons.print_outlined),
                  label: const Text('Print Receipt'),
                ),
              TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Close')),
            ],
          );
        });
      },
    );
  }

  String _formatDateTime(DateTime dateTime) {
    final months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec'
    ];
    final month = months[dateTime.month - 1];
    final day = dateTime.day;
    final year = dateTime.year;
    final hour = dateTime.hour > 12
        ? dateTime.hour - 12
        : (dateTime.hour == 0 ? 12 : dateTime.hour);
    final minute = dateTime.minute.toString().padLeft(2, '0');
    final period = dateTime.hour >= 12 ? 'PM' : 'AM';
    return '$month $day, $year at $hour:$minute $period';
  }

  void _showReceiptPrintingDisabledNotice() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(receiptPrintingDisabledMessage),
          duration: Duration(seconds: 4),
        ),
      );
  }

  void _showKitchenPrintingDisabledNotice() {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text(kitchenPrintingDisabledMessage),
          duration: Duration(seconds: 4),
        ),
      );
  }

  Future<void> _autoPrintKitchenTicket({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> items,
    int? tableNumber,
  }) async {
    final result = await ReceiptPrinterService.autoPrintKitchenTicketIfEnabled(
      order: order,
      items: items,
      tableNumber: tableNumber,
      isAdmin: widget.isAdmin,
    );
    if (result == null || result.printed || !mounted) return;
    _showInlineError(
      'Kitchen ticket did not print: ${result.error ?? 'Kitchen printer unavailable.'}',
    );
  }

  Future<void> _printKitchenTicketForOrder({
    required String orderId,
    required Map<String, dynamic> order,
  }) async {
    var settings = const PosSettings();
    try {
      settings = await PosSettingsService.load();
    } catch (_) {}
    if (!canManagePrinter(
      isAdmin: widget.isAdmin,
      enabled: settings.kitchenPrintingEnabled,
    )) {
      _showKitchenPrintingDisabledNotice();
      return;
    }
    final tableNumber =
        FirebaseService.normalizeOrderTableNumber(order['tableNumber']);
    final result = await ReceiptPrinterService.printKitchenTicket(
      orderId: orderId,
      items: ((order['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      tableLabel: tableNumber == null ? null : 'TABLE $tableNumber',
      takeout: tableNumber == null,
      notes: (order['notes'] ?? '').toString(),
      createdAt: _createdAtOf(order) ?? DateTime.now(),
    );
    if (!mounted) return;
    if (result.printed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Kitchen ticket printed.')),
      );
      return;
    }
    _showInlineError(
      'Kitchen ticket did not print: ${result.error ?? 'Unknown error'}',
    );
  }

  Future<void> _printCompletedOrderReceipt({
    required String orderId,
    required Map<String, dynamic> order,
    required double total,
    required PaymentDetails? details,
    bool force = false,
  }) async {
    var settings = const PosSettings();
    try {
      settings = await PosSettingsService.load();
    } catch (_) {
      // Use defaults when settings cannot be loaded.
    }
    if (!canConnectPrinter(
      isAdmin: widget.isAdmin,
      receiptPrintingEnabled: settings.receiptPrintingEnabled,
    )) {
      _showReceiptPrintingDisabledNotice();
      return;
    }

    final printer = await ReceiptPrinterService.counterAvailability(
      settings: settings,
    );
    if (!printer.available) {
      _showInlineError('Printer unavailable: ${printer.message}');
      return;
    }

    final result = await ReceiptPrinterService.printOrder(
      orderId: orderId,
      items: ((order['items'] as List?) ?? const [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      totalAmount: (order['totalAmount'] as num?)?.toDouble() ?? total,
      paymentMethod:
          details?.method ?? (order['paymentMethod'] ?? 'cash').toString(),
      amountReceived: details?.amountReceived ??
          (order['amountReceived'] as num?)?.toDouble(),
      change: details?.change ?? (order['change'] as num?)?.toDouble(),
      referenceNumber: details?.referenceNumber ??
          (order['referenceNumber'] ?? '').toString(),
      paymentStatus: details?.paymentStatus ??
          (order['paymentStatus'] ?? 'paid').toString(),
      createdAt: _createdAtOf(order) ?? DateTime.now(),
      footer: settings.receiptFooter,
      customerName: (order['customerName'] ?? '').toString().trim(),
      force: force,
    );
    if (!mounted) return;
    if (result.printed) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Receipt printed.')),
      );
      return;
    }
    final error = result.error ?? 'Unknown error';
    _showInlineError('Receipt did not print: $error');
  }

  Future<void> _showEditOrderDialog(Map<String, dynamic> order) async {
    final orderId = (order['id'] ?? '').toString();
    if (orderId.isEmpty) return;
    final addRequestId = 'edit_${DateTime.now().microsecondsSinceEpoch}';

    // Get current items
    final itemsRaw = order['items'] as List<dynamic>? ?? [];
    final currentItems = List<Map<String, dynamic>>.from(
      itemsRaw.where((item) => item is Map).cast<Map<String, dynamic>>(),
    );

    // Load available menu items
    List<Map<String, dynamic>> menuItems = [];
    try {
      final response = await ApiService.getMenuItems();
      if (response['data'] != null) {
        final items = response['data'] as List<dynamic>;
        menuItems = items
            .where((item) => item is Map)
            .cast<Map<String, dynamic>>()
            .toList();
      }
    } catch (e) {
      _showInlineError('Failed to load menu: $e');
      return;
    }

    // Track items to add
    final List<Map<String, dynamic>> itemsToAdd = [];
    double additionalTotal = 0.0;

    final result = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setLocalState) {
            return AlertDialog(
              title: Row(
                children: [
                  const Icon(Icons.edit),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Edit Order #${orderId.substring(0, orderId.length > 6 ? 6 : orderId.length)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              content: SizedBox(
                width: 400,
                height: 500,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Current items section
                    const Text(
                      'Current Items',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: Colors.white.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Column(
                        children: currentItems.map((item) {
                          final name = (item['name'] ?? 'Unknown').toString();
                          final qty = (item['quantity'] as num?)?.toInt() ?? 1;
                          final price =
                              (item['price'] as num?)?.toDouble() ?? 0.0;
                          return Row(
                            children: [
                              Expanded(child: Text('$qty x $name')),
                              Text('₱${(price * qty).toStringAsFixed(2)}'),
                            ],
                          );
                        }).toList(),
                      ),
                    ),
                    const Divider(height: 24),

                    // Add items section
                    const Text(
                      'Add Items',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                    ),
                    const SizedBox(height: 8),
                    Expanded(
                      child: ListView.builder(
                        itemCount: menuItems.length,
                        itemBuilder: (context, index) {
                          final item = menuItems[index];
                          final name = (item['name'] ?? 'Unknown').toString();
                          final price =
                              (item['price'] as num?)?.toDouble() ?? 0.0;
                          final itemId = (item['id'] ?? '').toString();

                          // Find if this item is already in itemsToAdd
                          final existingIndex = itemsToAdd.indexWhere(
                            (i) =>
                                (i['menuId'] ?? i['id'] ?? '').toString() ==
                                itemId,
                          );
                          final existingQty = existingIndex >= 0
                              ? (itemsToAdd[existingIndex]['quantity'] as num?)
                                      ?.toInt() ??
                                  0
                              : 0;

                          return ListTile(
                            dense: true,
                            title: Text(name),
                            subtitle: Text('₱${price.toStringAsFixed(2)}'),
                            trailing: existingQty > 0
                                ? Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      IconButton(
                                        icon: const Icon(Icons.remove_circle,
                                            size: 20),
                                        onPressed: () {
                                          setLocalState(() {
                                            if (existingIndex >= 0) {
                                              final currentQty =
                                                  (itemsToAdd[existingIndex]
                                                                  ['quantity']
                                                              as num?)
                                                          ?.toInt() ??
                                                      1;
                                              if (currentQty <= 1) {
                                                itemsToAdd
                                                    .removeAt(existingIndex);
                                              } else {
                                                itemsToAdd[existingIndex]
                                                        ['quantity'] =
                                                    currentQty - 1;
                                              }
                                              additionalTotal -= price;
                                            }
                                          });
                                        },
                                      ),
                                      Text('$existingQty'),
                                      IconButton(
                                        icon: const Icon(Icons.add_circle,
                                            size: 20),
                                        onPressed: () {
                                          setLocalState(() {
                                            if (existingIndex >= 0) {
                                              final currentQty =
                                                  (itemsToAdd[existingIndex]
                                                                  ['quantity']
                                                              as num?)
                                                          ?.toInt() ??
                                                      1;
                                              itemsToAdd[existingIndex]
                                                  ['quantity'] = currentQty + 1;
                                            } else {
                                              itemsToAdd.add({
                                                'menuId': itemId,
                                                'name': name,
                                                'price': price,
                                                'quantity': 1,
                                              });
                                            }
                                            additionalTotal += price;
                                          });
                                        },
                                      ),
                                    ],
                                  )
                                : IconButton(
                                    icon: const Icon(Icons.add_circle_outline,
                                        size: 20),
                                    onPressed: () {
                                      setLocalState(() {
                                        itemsToAdd.add({
                                          'menuId': itemId,
                                          'name': name,
                                          'price': price,
                                          'quantity': 1,
                                        });
                                        additionalTotal += price;
                                      });
                                    },
                                  ),
                          );
                        },
                      ),
                    ),

                    // Additional total
                    if (itemsToAdd.isNotEmpty) ...[
                      const Divider(),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          const Text(
                            'Additional Amount:',
                            style: TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            '₱${additionalTotal.toStringAsFixed(2)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              color: AppTheme.sageSuccess,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                if (itemsToAdd.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => Navigator.of(context).pop(true),
                    icon: const Icon(Icons.save),
                    label: const Text('Add Items'),
                  ),
              ],
            );
          },
        );
      },
    );

    if (result == true && itemsToAdd.isNotEmpty && mounted) {
      try {
        await ApiService.addItemsToOrder(
          orderId,
          itemsToAdd,
          addRequestId: addRequestId,
        );
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Items added to order successfully')),
        );
      } catch (e) {
        _showInlineError('Failed to add items: $e');
      }
    }
  }
}

// Helpers

String _statusKeyOf(Map<String, dynamic> order) =>
    (order['status'] ?? '').toString().trim().toLowerCase();

/// Status buckets offered as filter chips. `voided` also matches `rejected`
/// because both are terminal, non-revenue states in the orders collection.
enum _StatusFilter {
  all('All'),
  pending('Pending'),
  completed('Completed'),
  voided('Voided');

  const _StatusFilter(this.label);

  final String label;

  bool matches(String statusKey) {
    switch (this) {
      case _StatusFilter.all:
        return true;
      case _StatusFilter.pending:
        return FirebaseService.isActiveOrderStatus(statusKey);
      case _StatusFilter.completed:
        return statusKey == 'completed';
      case _StatusFilter.voided:
        return statusKey == 'voided' || statusKey == 'rejected';
    }
  }
}

class _StatusStyle {
  final Color color;
  final Color background;
  final IconData icon;

  const _StatusStyle(this.color, this.background, this.icon);
}

_StatusStyle _statusStyleFor(BuildContext context, String statusKey) {
  final scheme = Theme.of(context).colorScheme;
  switch (statusKey) {
    case 'completed':
      return _StatusStyle(
        AppTheme.sageSuccess,
        AppTheme.sageSuccess.withValues(alpha: 0.14),
        Icons.check_circle,
      );
    case 'pending':
    case 'preparing':
    case 'cooking':
      return _StatusStyle(
        Colors.orange.shade700,
        Colors.orange.withValues(alpha: 0.14),
        Icons.schedule,
      );
    case 'rejected':
    case 'voided':
    case 'cancelled':
      return _StatusStyle(
        scheme.error,
        scheme.error.withValues(alpha: 0.12),
        Icons.cancel,
      );
    default:
      return _StatusStyle(
        scheme.onSurfaceVariant,
        scheme.onSurfaceVariant.withValues(alpha: 0.1),
        Icons.help_outline,
      );
  }
}

String? _staticWaitText(Map<String, dynamic> order) {
  final createdAt = _createdAtOf(order);
  if (createdAt == null) return null;
  final status = (order['status'] ?? '').toString().trim().toLowerCase();
  final isCompleted = status == 'completed';
  final end = isCompleted
      ? (_OrdersScreenState._completionTimeOf(order) ?? DateTime.now())
      : DateTime.now();
  final duration = end.difference(createdAt);
  final label = _OrdersScreenState._formatDuration(duration);
  return isCompleted ? 'Waited $label' : 'Elapsed $label';
}

DateTime? _createdAtOf(Map<String, dynamic> order) {
  final createdAt = order['createdAt'];
  if (createdAt is Timestamp) return createdAt.toDate();
  if (createdAt is DateTime) return createdAt;
  return DateTime.tryParse(createdAt?.toString() ?? '');
}

class _HistoryDateHeader extends StatelessWidget {
  const _HistoryDateHeader({
    required this.label,
    required this.count,
  });

  final String label;
  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              '$count',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// One order row: status glyph, order number, item count, total and status pill.
class _OrderRow extends StatefulWidget {
  const _OrderRow({
    required this.order,
    required this.onTap,
    this.showDate = false,
    this.showCreator = false,
    this.autoVoidAfterHours = PosSettings.defaultOrderAutoVoidAfterHours,
    this.autoVoidWarningMinutes =
        PosSettings.defaultOrderAutoVoidWarningMinutes,
    this.isCompleting = false,
    this.onComplete,
  });

  final Map<String, dynamic> order;
  final VoidCallback onTap;
  final bool showDate;
  final bool showCreator;
  final int autoVoidAfterHours;
  final int autoVoidWarningMinutes;
  final bool isCompleting;
  final VoidCallback? onComplete;

  @override
  State<_OrderRow> createState() => _OrderRowState();
}

class _OrderRowState extends State<_OrderRow>
    with SingleTickerProviderStateMixin {
  bool _hovered = false;
  late final AnimationController _pulseController;

  bool get _shouldPulse {
    final status = (widget.order['status'] ?? '').toString().toLowerCase();
    return FirebaseService.isActiveOrderStatus(status) &&
        OrderAutoVoidPolicy.isNearDeadline(
          createdAt: _createdAtOf(widget.order),
          afterHours: widget.autoVoidAfterHours,
          warningMinutes: widget.autoVoidWarningMinutes,
        );
  }

  bool get _expired {
    final status = (widget.order['status'] ?? '').toString().toLowerCase();
    return FirebaseService.isActiveOrderStatus(status) &&
        OrderAutoVoidPolicy.isExpired(
          createdAt: _createdAtOf(widget.order),
          afterHours: widget.autoVoidAfterHours,
        );
  }

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );
    _syncPulse();
  }

  @override
  void didUpdateWidget(covariant _OrderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncPulse();
  }

  void _syncPulse() {
    if (_shouldPulse) {
      if (!_pulseController.isAnimating) {
        _pulseController.repeat(reverse: true);
      }
    } else {
      _pulseController
        ..stop()
        ..value = 0;
    }
  }

  @override
  void dispose() {
    _pulseController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final order = widget.order;
    final onTap = widget.onTap;
    final showDate = widget.showDate;
    final showCreator = widget.showCreator;
    final scheme = Theme.of(context).colorScheme;
    final id = (order['id'] ?? '').toString();
    final total = (order['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final status = (order['status'] ?? '').toString().trim();
    final itemsRaw = order['items'];
    final items = itemsRaw is List ? itemsRaw : const [];
    final style = _statusStyleFor(context, status.toLowerCase());
    final createdAt = _createdAtOf(order);
    final creator = (order['createdByName'] ?? '').toString().trim();
    final baseSubtitle = showDate && createdAt != null
        ? DateFormat('MMM d, yyyy · h:mm a').format(createdAt)
        : '${items.length} item${items.length != 1 ? 's' : ''}';
    final waitText = _staticWaitText(order);
    final withWait =
        waitText == null ? baseSubtitle : '$baseSubtitle · $waitText';
    final subtitle = showCreator && creator.isNotEmpty
        ? '$withWait · by $creator'
        : withWait;

    return AnimatedBuilder(
      animation: _pulseController,
      builder: (context, _) {
        final pulsing = _shouldPulse;
        final pulse = pulsing ? _pulseController.value : 0.0;
        return MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: pulsing
                  ? Color.lerp(
                      scheme.surfaceContainerHighest,
                      scheme.error,
                      0.04 + pulse * 0.08,
                    )
                  : scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: pulsing
                    ? scheme.error.withValues(alpha: 0.45 + pulse * 0.55)
                    : _hovered
                        ? style.color.withValues(alpha: 0.8)
                        : scheme.outline,
                width: pulsing ? 1.5 : 1,
              ),
              boxShadow: pulsing
                  ? [
                      BoxShadow(
                        color:
                            scheme.error.withValues(alpha: 0.12 + pulse * 0.2),
                        blurRadius: 8 + pulse * 8,
                      ),
                    ]
                  : _hovered
                      ? [
                          BoxShadow(
                            color: style.color.withValues(alpha: 0.28),
                            blurRadius: 18,
                            spreadRadius: 1,
                          ),
                        ]
                      : const [],
            ),
            child: InkWell(
              onTap: onTap,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        color: style.background,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(style.icon, color: style.color, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            id.isEmpty
                                ? 'Order'
                                : 'Order #${id.substring(0, id.length > 6 ? 6 : id.length)}',
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            subtitle,
                            style: TextStyle(
                              fontSize: 12,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(
                          '₱${total.toStringAsFixed(2)}',
                          style: const TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: style.background,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            status.isEmpty ? 'Unknown' : status,
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: style.color,
                            ),
                          ),
                        ),
                        if (widget.onComplete != null)
                          IconButton(
                            tooltip: 'Complete incomplete order',
                            visualDensity: VisualDensity.compact,
                            onPressed: widget.isCompleting || _expired
                                ? null
                                : widget.onComplete,
                            icon: widget.isCompleting
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                    ),
                                  )
                                : const Icon(
                                    Icons.check_circle_outline,
                                    color: AppTheme.sageSuccess,
                                  ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TableDetailsSheet extends StatefulWidget {
  const _TableDetailsSheet({
    required this.tableNumber,
    this.displayTableNumber,
    this.mergedGroup = const <int>[],
    required this.lock,
    required this.onShowOrder,
    required this.onClear,
    required this.onAddOrder,
  });

  final int tableNumber;
  final int? displayTableNumber;
  final List<int> mergedGroup;
  final Map<String, dynamic> lock;
  final ValueChanged<Map<String, dynamic>> onShowOrder;
  final Future<void> Function() onClear;
  final Future<void> Function() onAddOrder;

  @override
  State<_TableDetailsSheet> createState() => _TableDetailsSheetState();
}

class _TableDetailsSheetState extends State<_TableDetailsSheet> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _orders = const [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final lock = widget.lock;
      final ids = <String>[];
      void addId(dynamic v) {
        final id = (v ?? '').toString().trim();
        if (id.isNotEmpty && !ids.contains(id)) ids.add(id);
      }

      addId(lock['currentOrderId']);
      addId(lock['activeOrderId']);
      final raw = lock['orderIds'];
      if (raw is List) {
        for (final v in raw) addId(v);
      }
      final orders = await ApiService.getOrdersByIds(ids);
      if (!mounted) return;
      setState(() {
        _orders = orders;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Widget _buildTableOrderGroups({
    required String activeOrderId,
    required List<String> activeOrderIds,
    required ValueChanged<Map<String, dynamic>> onShowOrder,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final activeIds = <String>{
      if (activeOrderId.isNotEmpty) activeOrderId,
      ...activeOrderIds
    };
    final pending = <Map<String, dynamic>>[];
    final completed = <Map<String, dynamic>>[];
    final other = <Map<String, dynamic>>[];
    for (final order in _orders) {
      final id = (order['id'] ?? '').toString();
      final status = (order['status'] ?? '').toString().trim().toLowerCase();
      if (activeIds.contains(id) &&
          FirebaseService.isActiveOrderStatus(status)) {
        pending.add(order);
      } else if (status == 'completed' ||
          status == 'served' ||
          status == 'paid') {
        completed.add(order);
      } else {
        other.add(order);
      }
    }
    DateTime? createdOf(Map<String, dynamic> o) => _createdAtOf(o);
    int compareNewest(Map<String, dynamic> a, Map<String, dynamic> b) {
      final da = createdOf(a);
      final db = createdOf(b);
      if (da == null && db == null) return 0;
      if (da == null) return 1;
      if (db == null) return -1;
      return db.compareTo(da);
    }

    pending.sort(compareNewest);
    completed.sort(compareNewest);
    other.sort(compareNewest);

    Widget sectionHeader(String title, int count, Color color, IconData icon) =>
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 6),
          child: Row(children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 6),
            Text(title,
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w800, color: color)),
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text('$count',
                  style: TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w800, color: color)),
            ),
          ]),
        );

    Widget orderCard(Map<String, dynamic> order, bool isPending) {
      final id = (order['id'] ?? '').toString();
      final shortId = id.isEmpty
          ? 'Order'
          : 'Order #' + (id.length > 6 ? id.substring(0, 6) : id);
      final orderStatus = (order['status'] ?? '').toString();
      final total = (order['totalAmount'] as num).toDouble();
      final items =
          order['items'] is List ? (order['items'] as List) : const [];
      final createdAt = _createdAtOf(order);
      final createdText = createdAt == null
          ? ''
          : DateFormat('MMM d, yyyy \u00b7 h:mm a').format(createdAt);
      final Color accent = isPending ? scheme.tertiary : AppTheme.sageSuccess;
      final cardBg = isPending
          ? scheme.tertiaryContainer.withValues(alpha: 0.35)
          : AppTheme.sageSuccess.withValues(alpha: 0.07);
      final statusLabel = isPending ? 'Pending' : 'Completed';
      final statusIcon =
          isPending ? Icons.schedule_rounded : Icons.check_circle_rounded;
      return InkWell(
        onTap: () => onShowOrder(order),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: accent.withValues(alpha: 0.45)),
            color: cardBg,
          ),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Icon(statusIcon, size: 18, color: accent),
              const SizedBox(width: 8),
              Expanded(
                  child: Text(shortId,
                      style: const TextStyle(fontWeight: FontWeight.w800))),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(statusLabel,
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        color: accent)),
              ),
              const SizedBox(width: 8),
              Text('\u20b1${total.toStringAsFixed(2)}',
                  style: TextStyle(fontWeight: FontWeight.w800, color: accent)),
            ]),
            const SizedBox(height: 4),
            Text(
              '${FirebaseService.orderStatusLabel(orderStatus)}${createdText.isEmpty ? '' : ' \u00b7 $createdText'}',
              style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 6),
            Text(
              items
                  .map((item) {
                    if (item is! Map) return '';
                    final qty = FirebaseService.orderItemQuantity(item);
                    final name = (item['name'] ?? 'Item').toString();
                    return '$qty x $name';
                  })
                  .where((s) => s.isNotEmpty)
                  .join(', '),
              style: const TextStyle(fontSize: 12),
            ),
          ]),
        ),
      );
    }

    return ListView(
      children: [
        if (pending.isEmpty && completed.isEmpty && other.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 40),
            child: Center(child: Text('No orders linked to this table yet.')),
          ),
        if (pending.isNotEmpty) ...[
          sectionHeader('Pending orders', pending.length, scheme.tertiary,
              Icons.schedule_rounded),
          for (final order in pending)
            Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: orderCard(order, true)),
        ],
        if (completed.isNotEmpty) ...[
          sectionHeader('Completed orders', completed.length,
              AppTheme.sageSuccess, Icons.check_circle_rounded),
          for (final order in completed)
            Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: orderCard(order, false)),
        ],
        if (other.isNotEmpty) ...[
          sectionHeader('Other orders', other.length, scheme.outline,
              Icons.receipt_long_outlined),
          for (final order in other)
            Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: orderCard(order, false)),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = FirebaseService.tableSessionStatus(widget.lock);
    final activeOrderId =
        (widget.lock['activeOrderId'] ?? '').toString().trim();
    final activeOrderIds = (widget.lock['activeOrderIds'] as List? ?? const [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final hasActiveOrder =
        activeOrderId.isNotEmpty || activeOrderIds.isNotEmpty;
    final occupiedAt = _createdAtOf({'createdAt': widget.lock['occupiedAt']});
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
            left: 16,
            right: 16,
            top: 8,
            bottom: MediaQuery.of(context).viewInsets.bottom + 16),
        child: SizedBox(
          height: MediaQuery.of(context).size.height * 0.78,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(
                  child: Text(
                widget.mergedGroup.length > 1
                    ? 'Tables ${widget.mergedGroup.join('+')} (main: ${widget.tableNumber})'
                    : 'Table ${widget.tableNumber}',
                style:
                    const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
              )),
              TextButton.icon(
                onPressed: () async {
                  await widget.onAddOrder();
                },
                icon: const Icon(Icons.add_shopping_cart_outlined),
                label: const Text('Add order'),
              ),
              const SizedBox(width: 8),
              if (!hasActiveOrder && status != 'available')
                FilledButton.icon(
                    onPressed: widget.onClear,
                    icon: const Icon(Icons.check_circle_outline),
                    label: const Text('Clear table')),
              if (status == 'merged')
                FilledButton.icon(
                    onPressed: widget.onClear,
                    icon: const Icon(Icons.link_off),
                    label: const Text('Clear merged table')),
            ]),
            const SizedBox(height: 6),
            Text(
                'Status: ${status == 'merged' ? 'Merged' : status}${widget.mergedGroup.length > 1 ? ' (${widget.mergedGroup.join('+')})' : ''}'),
            if (occupiedAt != null)
              Text(
                  'Occupied since: ' +
                      DateFormat('MMM d, yyyy · h:mm a').format(occupiedAt),
                  style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant)),
            if (hasActiveOrder)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                    'This table has active order(s). You can add another order, but complete/void all active orders before clearing.',
                    style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                        fontSize: 12)),
              ),
            const SizedBox(height: 12),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child:
                              Text('Could not load orders: ' + (_error ?? '')))
                      : _buildTableOrderGroups(
                          activeOrderId: activeOrderId,
                          activeOrderIds: activeOrderIds,
                          onShowOrder: widget.onShowOrder,
                        ),
            ),
          ]),
        ),
      ),
    );
  }
}
