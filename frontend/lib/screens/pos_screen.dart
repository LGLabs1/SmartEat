import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'dart:async';
import 'dart:math';
import '../services/api_service.dart';
import '../services/auth_provider.dart';
import '../services/ai_assistant_provider.dart';
import '../services/bluetooth_printer_service.dart';
import '../services/pos_settings_service.dart';
import '../services/printer_availability_service.dart';
import '../services/receipt_printer_service.dart';
import '../services/firebase_service.dart';
import '../services/staff_shift_gate.dart';
import '../utils/menu_initials.dart';
import '../utils/printer_access.dart';
import '../widgets/bluetooth_printer_sheet.dart';
import '../widgets/payment_method_dialog.dart'
    show
        GcashPaymentConfig,
        OrderFinalizationResult,
        OrderTableSelection,
        showOrderFinalizationDialog;
import '../widgets/pos/receipt_printer_hint.dart';
import '../widgets/pos/receipt_printer_tile.dart';
import '../widgets/inline_error_banner.dart';
import '../widgets/sage_header_button.dart';
import '../widgets/skeleton_loaders.dart';
import '../widgets/smart_eat_header.dart';
import '../utils/haptic_feedback.dart';
import '../utils/error_messages.dart';
import '../utils/menu_search.dart';
import '../features/inventory/domain/services/menu_availability.dart';
import '../theme.dart';

class POSScreen extends StatefulWidget {
  const POSScreen({
    Key? key,
    this.initialAddToExistingOrder = false,
    this.initialOrderId = '',
    this.showAppBar = true,
    this.onOpenTables,
    this.globalSearchQuery,
  }) : super(key: key);

  final bool initialAddToExistingOrder;
  final String initialOrderId;
  final bool showAppBar;
  final VoidCallback? onOpenTables;
  final ValueNotifier<String>? globalSearchQuery;

  @override
  State<POSScreen> createState() => _POSScreenState();
}

class _POSScreenState extends State<POSScreen> {
  List<Map<String, dynamic>> _cartItems = [];
  List<Map<String, dynamic>> _menuItems = [];
  List<Map<String, dynamic>> _recipes = const [];
  bool _isLoading = false;
  List<Map<String, dynamic>>? _lastMenuSnapshotData;
  Map<String, dynamic>? _lastInventorySnapshotData;
  bool _hasLoadedMenu = false;
  double _totalAmount = 0.0;
  bool _isAdmin = false;
  String? _lastRoleUid;
  String _currentRole = '';
  String _currentEateryId = '';
  String _currentUid = '';
  bool _shiftRequired = false;
  bool _shiftOnDuty = true;
  bool _shiftChecked = false;
  bool _showCartShiftWarning = false;
  bool _addToExistingOrder = false;
  String _targetPendingOrderId = '';
  String _addRequestId = '';
  String _newOrderTempId = '';
  List<Map<String, dynamic>> _pendingOrders = const [];
  StreamSubscription<List<Map<String, dynamic>>>? _pendingOrdersSubscription;
  final Map<String, int> _baselineQtyByMenuId = {};
  bool _isPrefilling = false;
  String _selectedCategory = 'All';
  bool _showMenuList = false;
  String? _lastLoadedDefaultPosView;
  List<String> _pinnedItemIds = [];
  String _menuSearchQuery = '';
  VoidCallback? _globalMenuSearchListener;

  bool _receiptPrintingEnabled = false;
  bool _autoPrintReceiptEnabled = true;
  bool _kitchenPrintingEnabled = false;
  bool _receiptSettingsLoaded = false;
  bool _tableSelectionEnabled = false;
  int _tableCount = 0;
  bool _gcashEnabled = false;
  String _gcashAccountName = '';
  String _gcashAccountNumber = '';
  String _gcashQrBase64 = '';
  Set<int> _occupiedTables = <int>{};
  Set<int> _tablesWithActiveOrders = <int>{};
  Map<int, int> _mergedMemberToAnchor = const <int, int>{};
  Map<int, List<int>> _mergedGroups = const <int, List<int>>{};
  final Map<PrinterRole, PrinterAvailabilityResult> _printerAvailability = {
    PrinterRole.counter: const PrinterAvailabilityResult(
      available: false,
      message: 'Checking printer connection.',
      role: PrinterRole.counter,
    ),
    PrinterRole.kitchen: const PrinterAvailabilityResult(
      available: false,
      message: 'Checking kitchen printer connection.',
      role: PrinterRole.kitchen,
    ),
  };

  /// Short-lived confirmation shown inside the cart panel after an order is
  /// created, instead of a full-screen snackbar. Auto-dismisses.
  String? _cartSuccessMessage;
  Timer? _successDismissTimer;

  bool _showPrinterUnavailableHint = false;
  PrinterRole _printerHintRole = PrinterRole.counter;
  Timer? _printerHintDismissTimer;

  Object? _inlineError;
  String? _inlineErrorContext;
  VoidCallback? _inlineErrorRetry;
  String? _inlineErrorActionLabel;

  void _showInlineError(
    Object error, {
    String? operationContext,
    VoidCallback? onRetry,
    String? actionLabel,
  }) {
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _inlineError = error;
      _inlineErrorContext = operationContext;
      _inlineErrorRetry = onRetry;
      _inlineErrorActionLabel = actionLabel;
      _cartSheetTick.value++;
    });
  }

  void _clearInlineError() {
    if (!mounted || _inlineError == null) return;
    setState(() {
      _inlineError = null;
      _inlineErrorContext = null;
      _inlineErrorRetry = null;
      _inlineErrorActionLabel = null;
      _cartSheetTick.value++;
    });
  }

  String? get _inlineErrorMessage {
    final error = _inlineError;
    if (error == null) return null;
    if (error is String) return error;
    return ErrorMessageHelper.getUserFriendlyMessage(
      error,
      operationContext: _inlineErrorContext,
    );
  }

  Widget _buildInlineErrorBanner() {
    final error = _inlineError;
    if (error == null) return const SizedBox.shrink();
    final isMessage = error is String;
    final retry = _inlineErrorRetry;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: InlineErrorBanner(
        key: const Key('pos-inline-error'),
        message: isMessage ? error : null,
        error: isMessage ? null : error,
        operationContext: _inlineErrorContext,
        onRetry: retry != null
            ? () {
                _clearInlineError();
                retry();
              }
            : _clearInlineError,
        actionLabel:
            _inlineErrorActionLabel ?? (retry != null ? 'Retry' : 'Dismiss'),
      ),
    );
  }

  void _showShiftWarningInCart() {
    if (!mounted) return;
    setState(() {
      _showCartShiftWarning = true;
      _isLoading = false;
      _isPrefilling = false;
      _inlineError = null;
      _inlineErrorContext = null;
      _inlineErrorRetry = null;
      _inlineErrorActionLabel = null;
      _cartSheetTick.value++;
    });
  }

  void _dismissShiftWarningInCart() {
    if (!mounted || !_showCartShiftWarning) return;
    setState(() {
      _showCartShiftWarning = false;
      _cartSheetTick.value++;
    });
  }

  Future<void> _openProfileForTimeIn() async {
    _dismissShiftWarningInCart();
    await Navigator.of(context).pushNamed('/profile');
    if (!mounted) return;
    await _refreshShiftStatus();
    if (!mounted) return;
    if (_shiftRequired && !_shiftOnDuty) {
      _showShiftWarningInCart();
    }
  }

  /// The cart sheet lives in its own route and never rebuilds when this State
  /// calls setState(). Bump this tick inside the cart-affecting mutations so
  /// the open sheet stays in sync (loading spinner, success banner, clear).
  final ValueNotifier<int> _cartSheetTick = ValueNotifier<int>(0);

  void _openCartSheet() {
    _loadReceiptSettings();
    if (_shiftRequired && !_shiftOnDuty) {
      unawaited(_refreshShiftStatus());
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) {
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(context).size.height * 0.82,
            // The sheet lives in its own route, so it would never rebuild when
            // this State's setState() runs (loading spinner, success banner,
            // cart clearing). Listen to this State to propagate those updates.
            child: ListenableBuilder(
              listenable: _cartSheetTick,
              builder: (context, _) {
                return _CartPanel(
                  cartItems: _cartItems,
                  totalAmount: _totalAmount,
                  isLoading: _isLoading,
                  successMessage: _cartSuccessMessage,
                  errorMessage: _inlineErrorMessage,
                  onDismissError: _clearInlineError,
                  shiftBlocked: _orderActionsShiftBlocked,
                  showShiftWarning: _shiftRequired && !_shiftOnDuty,
                  onShiftBlockedTap: _onShiftBlockedTap,
                  onGoToProfile: _openProfileForTimeIn,
                  isAddToExistingOrder: _addToExistingOrder,
                  orderId: _addToExistingOrder
                      ? _targetPendingOrderId
                      : _newOrderTempId,
                  isNewOrder: !_addToExistingOrder,
                  baselineQtyByMenuId: _baselineQtyByMenuId,
                  showPrinterSetup: !_addToExistingOrder,
                  showKitchenPrinterSetup:
                      !_addToExistingOrder && _kitchenPrintingEnabled,
                  showPrinterUnavailableHint: _showPrinterUnavailableHint,
                  printerHintRole: _printerHintRole,
                  printerAvailability: _printerAvailability,
                  onSetupPrinter: _openPrinterSetup,
                  onQuantityChanged: (index, qty) =>
                      _updateQuantity(index, qty),
                  onRemove: (index) => _removeFromCart(index),
                  onCreateOrder: () => _createOrder(),
                  onClearCart: _clearCart,
                  actionLabel:
                      _addToExistingOrder ? 'Add Items' : 'Create Order',
                );
              },
            ),
          ),
        );
      },
    );
  }

  void _flashPrinterUnavailableHint({
    PrinterRole role = PrinterRole.counter,
  }) {
    _printerHintDismissTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _showPrinterUnavailableHint = true;
      _printerHintRole = role;
      _cartSheetTick.value++;
    });
    _printerHintDismissTimer = Timer(const Duration(seconds: 2), () {
      if (!mounted) return;
      setState(() {
        _showPrinterUnavailableHint = false;
        _cartSheetTick.value++;
      });
    });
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
      isAdmin: _isAdmin,
    );
    if (result == null || result.printed || !mounted) return;
    _flashPrinterUnavailableHint(role: PrinterRole.kitchen);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            'Kitchen ticket did not print: ${result.error ?? 'Kitchen printer unavailable.'}'),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _autoPrintCreatedOrderReceipt({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    required OrderFinalizationResult? finalization,
  }) async {
    final result =
        await ReceiptPrinterService.autoPrintCreatedOrderReceiptIfEnabled(
      order: order,
      items: items,
      totalAmount: totalAmount,
      paymentMethod: finalization?.payment.method,
      amountReceived: finalization?.payment.amountReceived,
      change: finalization?.payment.change,
      referenceNumber: finalization?.payment.referenceNumber,
      paymentStatus: finalization?.payment.paymentStatus ?? 'paid',
      isAdmin: _isAdmin,
    );
    if (result == null || result.printed || !mounted) return;
    _flashPrinterUnavailableHint();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
            'Receipt did not print: ${result.error ?? 'Printer unavailable.'}'),
        duration: const Duration(seconds: 4),
      ),
    );
  }

  Future<void> _openPrinterSetup(PrinterRole role) async {
    if (!_isAdmin) {
      var enabled = false;
      try {
        final settings = await PosSettingsService.load();
        enabled = role == PrinterRole.kitchen
            ? settings.kitchenPrintingEnabled
            : settings.receiptPrintingEnabled;
      } catch (_) {}
      if (!canManagePrinter(isAdmin: false, enabled: enabled)) {
        if (role == PrinterRole.kitchen) {
          _showKitchenPrintingDisabledNotice();
        } else {
          _showReceiptPrintingDisabledNotice();
        }
        return;
      }
    }
    if (!mounted) return;

    final otherRole =
        role == PrinterRole.counter ? PrinterRole.kitchen : PrinterRole.counter;
    final saved = await BluetoothPrinterService.loadAllSavedPrinters();
    if (!mounted) return;
    final selected = await showBluetoothPrinterSheet(
      context,
      role: role,
      savedPrinter: saved[role],
      otherSavedPrinter: saved[otherRole],
    );
    if (selected == null || !mounted) return;

    await _loadReceiptSettings();
    if (!mounted) return;
    final connected =
        await BluetoothPrinterService.isConnected(selected.address);
    if (!mounted || !connected) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
              'Connected ${role.label.toLowerCase()} printer to ${selected.displayName}'),
          duration: const Duration(seconds: 4),
        ),
      );
  }

  Future<void> _loadReceiptSettings() async {
    final results = await Future.wait<dynamic>([
      PosSettingsService.load().catchError((dynamic _) => const PosSettings()),
      ReceiptPrinterService.counterAvailability(),
      ReceiptPrinterService.kitchenAvailability(),
    ]);
    if (!mounted) return;
    final settings = results[0] as PosSettings?;
    final counterPrinter = results[1] as PrinterAvailabilityResult;
    final kitchenPrinter = results[2] as PrinterAvailabilityResult;
    final nextTableSelectionEnabled = settings?.tableSelectionEnabled ?? false;
    final nextTableCount = settings?.tableCount ?? 0;
    final nextDefaultPosView = PosSettings.normalizeDefaultPosView(
      settings?.defaultPosView,
    );
    final applyDefaultPosView = !_receiptSettingsLoaded ||
        _lastLoadedDefaultPosView != nextDefaultPosView;
    setState(() {
      if (applyDefaultPosView) {
        _showMenuList = nextDefaultPosView == PosSettings.defaultListView;
        _lastLoadedDefaultPosView = nextDefaultPosView;
      }
      if (settings != null) {
        _receiptPrintingEnabled = settings.receiptPrintingEnabled;
        _autoPrintReceiptEnabled = settings.autoPrintReceiptEnabled;
        _kitchenPrintingEnabled = settings.kitchenPrintingEnabled;
        _gcashEnabled = settings.gcashEnabled;
        _gcashAccountName = settings.gcashAccountName;
        _gcashAccountNumber = settings.gcashAccountNumber;
        _gcashQrBase64 = settings.gcashQrBase64;
      }
      _tableSelectionEnabled = nextTableSelectionEnabled;
      _tableCount = nextTableCount;
      if (!_tableSelectionEnabled) {
        _occupiedTables = <int>{};
        _tablesWithActiveOrders = <int>{};
      }
      _printerAvailability[PrinterRole.counter] = counterPrinter;
      _printerAvailability[PrinterRole.kitchen] = kitchenPrinter;
      if (counterPrinter.available && _showPrinterUnavailableHint) {
        _printerHintDismissTimer?.cancel();
        _showPrinterUnavailableHint = false;
      }
      _receiptSettingsLoaded = true;
      _cartSheetTick.value++;
    });
    if (nextTableSelectionEnabled && _addToExistingOrder == false) {
      await _refreshOccupiedTables();
    }
  }

  late Stream<List<Map<String, dynamic>>> _menuStream;

  // Cached so the inventory is fetched once per refresh instead of on every
  // rebuild (the FutureBuilder below used to call the API inline in build()).
  late Future<Map<String, dynamic>> _inventoryFuture;

  @override
  void initState() {
    super.initState();
    _menuStream = ApiService.getMenuItemsStream();
    _inventoryFuture = ApiService.getInventoryItems();
    _addToExistingOrder = widget.initialAddToExistingOrder;
    _targetPendingOrderId = widget.initialOrderId.trim();
    _menuSearchQuery = widget.globalSearchQuery?.value.trim() ?? '';
    _globalMenuSearchListener = () {
      final next = widget.globalSearchQuery?.value.trim() ?? '';
      if (next == _menuSearchQuery) return;
      if (!mounted) return;
      setState(() {
        _menuSearchQuery = next;
      });
    };
    widget.globalSearchQuery?.addListener(_globalMenuSearchListener!);
    _loadRecipes();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadRole();
      _loadReceiptSettings();
      _initPendingOrdersStream();
      context.read<AIAssistantProvider>().setActivePage('orders');
      if (_addToExistingOrder && _targetPendingOrderId.isNotEmpty) {
        _prefillPendingOrderIntoCart(_targetPendingOrderId);
      }
    });
  }

  String _shortOrderId(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.length <= 6 ? trimmed : trimmed.substring(0, 6);
  }

  String _generateOrderId() {
    // Generate a Firestore-compatible document ID (20 characters)
    const chars =
        'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    final rnd = Random.secure();
    return List.generate(20, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  Future<void> _refreshOccupiedTables({bool silent = true}) async {
    if (!_tableSelectionEnabled || _tableCount <= 0) {
      if (!mounted) return;
      setState(() {
        _occupiedTables = <int>{};
        _tablesWithActiveOrders = <int>{};
        _mergedMemberToAnchor = const <int, int>{};
        _mergedGroups = const <int, List<int>>{};
      });
      return;
    }
    try {
      final locks = await FirebaseService.getTableLocksStream().first;
      if (!mounted) return;
      final mergedMemberToAnchor = <int, int>{};
      final mergedGroups = <int, List<int>>{};
      for (final lock in locks) {
        final status = FirebaseService.tableSessionStatus(lock);
        if (status != 'merged') continue;
        final table =
            FirebaseService.normalizeOrderTableNumber(lock['tableNumber']);
        final anchor = FirebaseService.mergedIntoTableNumber(lock) ?? table;
        if (table == null || anchor == null || table == anchor) continue;
        mergedMemberToAnchor[table] = anchor;
        mergedGroups[anchor] = FirebaseService.mergedTableNumbersFromLock(lock);
      }
      setState(() {
        _occupiedTables = FirebaseService.occupiedTableNumbersFromLocks(locks);
        _tablesWithActiveOrders = {
          for (final lock in locks)
            if (FirebaseService.tableSessionStatus(lock) == 'occupied' &&
                lock['tableNumber'] is int)
              lock['tableNumber'] as int,
        };
        _mergedMemberToAnchor = mergedMemberToAnchor;
        _mergedGroups = mergedGroups;
      });
    } catch (e) {
      if (!mounted) return;
      if (!silent) _showInlineError(e);
    }
  }

  Future<void> _prefillPendingOrderIntoCart(String orderId) async {
    if (_isPrefilling) return;
    final trimmed = orderId.trim();
    if (trimmed.isEmpty) return;

    setState(() {
      _isPrefilling = true;
    });

    try {
      final res = await ApiService.getOrderById(trimmed);
      final order = Map<String, dynamic>.from(res['data'] ?? const {});
      final itemsRaw = order['items'];
      final items = itemsRaw is List ? itemsRaw : const [];

      final nextCart = <Map<String, dynamic>>[];
      final nextBaseline = <String, int>{};

      int asInt(dynamic v) {
        if (v is int) return v;
        if (v is num) return v.toInt();
        return int.tryParse((v ?? '').toString()) ?? 0;
      }

      double asDouble(dynamic v) {
        if (v is num) return v.toDouble();
        return double.tryParse((v ?? '').toString()) ?? 0.0;
      }

      for (final raw in items) {
        if (raw is! Map) continue;
        final it = Map<String, dynamic>.from(raw);
        final menuItemId = (it['menuItemId'] ?? '').toString().trim();
        if (menuItemId.isEmpty) continue;
        final qty = asInt(it['quantity']);
        if (qty <= 0) continue;
        final price = asDouble(it['price']);

        final menu = _menuItems.firstWhere(
          (m) => (m['id'] ?? '').toString().trim() == menuItemId,
          orElse: () => const {},
        );

        final name = menu.isNotEmpty
            ? (menu['name'] ?? '').toString()
            : (it['name'] ?? '').toString();

        nextCart.add({
          ...(menu.isNotEmpty
              ? Map<String, dynamic>.from(menu)
              : {
                  'id': menuItemId,
                  'name': name,
                  'price': price,
                }),
          'id': menuItemId,
          'name': name,
          'price': price,
          'quantity': qty,
          'subtotal': price * qty,
        });

        nextBaseline[menuItemId] = qty;
      }

      if (!mounted) return;
      setState(() {
        _cartItems = nextCart;
        _baselineQtyByMenuId
          ..clear()
          ..addAll(nextBaseline);
        _calculateTotal();
        _isPrefilling = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isPrefilling = false;
      });
      _showInlineError('Failed to load order items: $e');
    }
  }

  bool _isAdminFromProfile(Map<String, dynamic>? profile) {
    if (profile == null) return false;
    final role = (profile['role'] ?? '').toString().trim().toLowerCase();
    final dynamic isAdminRaw = profile['isAdmin'];
    final bool isAdminFlag = isAdminRaw == true ||
        isAdminRaw == 1 ||
        (isAdminRaw is String && isAdminRaw.toLowerCase().trim() == 'true');
    return isAdminFlag || role == 'admin';
  }

  Future<void> _loadRole() async {
    final uid = context.read<AuthProvider>().user?.uid;
    if (uid == null || uid.isEmpty) return;
    if (_lastRoleUid == uid && _currentRole.isNotEmpty) {
      await _refreshShiftStatus();
      return;
    }
    _lastRoleUid = uid;

    try {
      final profile =
          await context.read<AuthProvider>().getCurrentUserProfile();
      if (!mounted) return;
      final role = (profile?['role'] ?? '').toString();
      final eateryId = (profile?['eateryId'] ?? '').toString().trim();
      final eateryChanged = _currentEateryId != eateryId;
      final nextIsAdmin = _isAdminFromProfile(profile);
      final shouldReload = !_isAdmin && nextIsAdmin;
      final nextShiftRequired = StaffShiftGate.isStaffRole(role) &&
          !StaffShiftGate.isPrivilegedRole(role);
      setState(() {
        _isAdmin = nextIsAdmin;
        _currentUid = uid;
        _currentRole = role;
        _currentEateryId = eateryId;
        _shiftRequired = nextShiftRequired;
        if (nextShiftRequired) {
          _shiftOnDuty = false;
        } else {
          _shiftOnDuty = true;
          _showCartShiftWarning = false;
        }
        _cartSheetTick.value++;
      });
      if (eateryChanged) {
        _initPendingOrdersStream();
      }
      if (shouldReload) {
        await _loadMenuItems();
      }
      await _refreshShiftStatus();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isAdmin = false;
        _currentUid = uid;
      });
      _showInlineError(
        'Unable to verify your account role. Please refresh and try again.',
      );
    }
  }

  bool get _staffShiftRequired =>
      StaffShiftGate.isStaffRole(_currentRole) &&
      !StaffShiftGate.isPrivilegedRole(_currentRole);

  bool get _orderActionsShiftBlocked =>
      !_shiftChecked || (_shiftRequired && !_shiftOnDuty);

  VoidCallback? get _onShiftBlockedTap =>
      _shiftRequired && !_shiftOnDuty ? _showShiftWarningInCart : null;

  void _applyShiftStatus({required bool onDuty}) {
    if (!mounted) return;
    setState(() {
      _shiftChecked = true;
      _shiftRequired = _staffShiftRequired;
      _shiftOnDuty = onDuty;
      if (onDuty) {
        _showCartShiftWarning = false;
      }
      _cartSheetTick.value++;
    });
  }

  Future<bool> _refreshShiftStatus() async {
    if (!_staffShiftRequired) {
      _applyShiftStatus(onDuty: true);
      return true;
    }
    if (_currentUid.isEmpty || _currentEateryId.isEmpty) {
      _applyShiftStatus(onDuty: false);
      return false;
    }
    try {
      final onDuty = await StaffShiftGate.hasOpenShiftForStaff(
        db: FirebaseFirestore.instance,
        eateryId: _currentEateryId,
        uid: _currentUid,
        role: _currentRole,
      );
      _applyShiftStatus(onDuty: onDuty);
      return onDuty;
    } catch (_) {
      _applyShiftStatus(onDuty: false);
      return false;
    }
  }

  Future<bool> _ensureOnDutyForOrder() async {
    if (_currentRole.isEmpty) {
      await _loadRole();
      if (!mounted) return false;
    }
    if (_currentRole.isEmpty) {
      _showInlineError(
        'Unable to verify your account role. Please refresh and try again.',
      );
      return false;
    }
    if (!_staffShiftRequired) return true;
    final onDuty = await _refreshShiftStatus();
    if (onDuty) return true;
    _showShiftWarningInCart();
    return false;
  }

  Future<void> _loadRecipes() async {
    try {
      final res = await ApiService.getRecipes();
      if (!mounted) return;
      setState(() {
        _recipes = List<Map<String, dynamic>>.from(res['data'] ?? const []);
      });
    } catch (_) {
      // Recipe stock flags are optional; keep POS usable if recipes fail.
    }
  }

  List<Map<String, dynamic>> _enrichMenuItems(
    List<Map<String, dynamic>> menuItems,
    List<Map<String, dynamic>> inventoryItems,
  ) {
    final inventoryById = <String, Map<String, dynamic>>{
      for (final inv in inventoryItems)
        (inv['id'] ?? '').toString().trim(): inv,
    };
    final inventoryByName = <String, Map<String, dynamic>>{
      for (final inv in inventoryItems)
        (inv['name'] ?? '')
            .toString()
            .trim()
            .toLowerCase()
            .replaceAll(RegExp(r'\s+'), ' '): inv,
    };
    final recipeById = <String, Map<String, dynamic>>{
      for (final recipe in _recipes)
        (recipe['id'] ?? '').toString().trim(): recipe,
    };

    return menuItems.map((item) {
      if (item['price'] is String) {
        item['price'] = double.tryParse(item['price']) ?? 0.0;
      }
      final result = MenuAvailability.resolve(
        menuItem: item,
        inventoryById: inventoryById,
        inventoryByName: inventoryByName,
        recipeById: recipeById,
      );
      MenuAvailability.applyTo(item, result);
      return item;
    }).toList();
  }

  Future<void> _loadMenuItems({bool showErrors = true}) async {
    if (showErrors) {
      setState(() {
        _isLoading = true;
        _inventoryFuture = ApiService.getInventoryItems();
      });
    } else {
      // Background refresh after a successful order must not show a spinner
      // or replace the success message with an error.
      _inventoryFuture = ApiService.getInventoryItems();
    }

    try {
      final results = await Future.wait([
        ApiService.getMenuItems(),
        _inventoryFuture,
        ApiService.getRecipes()
            .catchError((dynamic _) => <String, dynamic>{'data': const []}),
      ]);

      final menuRes = results[0];
      final invRes = results[1];
      final recipeRes = results[2];

      final inventoryItems =
          List<Map<String, dynamic>>.from(invRes['data'] ?? const []);
      _recipes = List<Map<String, dynamic>>.from(recipeRes['data'] ?? const []);

      final rawMenuItems =
          List<Map<String, dynamic>>.from(menuRes['data'] ?? const []);

      // Load pinned items
      _loadPinnedItems();

      if (_isAdmin) {
        final menuByInventoryId = <String, Map<String, dynamic>>{};
        for (final m in rawMenuItems) {
          final invId = (m['inventoryItemId'] ?? '').toString().trim();
          if (invId.isEmpty) continue;
          menuByInventoryId[invId] = m;
        }

        final sellingPriceByInventoryId = <String, double>{
          for (final inv in inventoryItems)
            (inv['id'] ?? '').toString().trim(): (inv['sellingPrice'] is num
                ? (inv['sellingPrice'] as num).toDouble()
                : double.tryParse((inv['sellingPrice'] ?? '').toString()) ?? 0),
        };

        final List<Future<void>> syncOps = [];
        for (final inv in inventoryItems) {
          final invId = (inv['id'] ?? '').toString().trim();
          if (invId.isEmpty) continue;
          final name = (inv['name'] ?? '').toString().trim();
          if (name.isEmpty) continue;

          final selling = sellingPriceByInventoryId[invId] ?? 0;
          if (selling <= 0) continue;

          final stockRaw = inv['currentStock'];
          final stock = stockRaw is num
              ? stockRaw.toInt()
              : int.tryParse((stockRaw ?? '').toString()) ?? 0;

          final existing = menuByInventoryId[invId];
          if (existing == null) {
            syncOps.add(() async {
              await ApiService.createMenuItem(
                name: name,
                category: 'Drinks',
                categories: const ['Drinks'],
                inventoryItemId: invId,
                price: selling.round(),
                availableServings: stock,
                isAvailable: stock > 0,
                description: '',
              );
            }());
          }
        }

        for (final entry in menuByInventoryId.entries) {
          final invId = entry.key;
          final menu = entry.value;
          final selling = sellingPriceByInventoryId[invId] ?? 0;
          if (selling > 0) continue;
          final id = (menu['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          syncOps.add(() async {
            await ApiService.updateMenuItem(
              id,
              availableServings: 0,
            );
          }());
        }

        if (syncOps.isNotEmpty) {
          await Future.wait(syncOps);
          final refreshed = await ApiService.getMenuItems();
          rawMenuItems
            ..clear()
            ..addAll(
                List<Map<String, dynamic>>.from(refreshed['data'] ?? const []));
        }
      }

      final normalizedMenuItems =
          _enrichMenuItems(rawMenuItems, inventoryItems);

      setState(() {
        _menuItems = normalizedMenuItems;
        final cats = _availableCategories();
        if (!cats.contains(_selectedCategory)) {
          _selectedCategory = 'All';
        }
        _isLoading = false;
      });
    } catch (e) {
      if (!showErrors) {
        debugPrint('POS: background menu refresh failed: $e');
        return;
      }
      setState(() => _isLoading = false);
      _showInlineError(
        e,
        operationContext: 'menu',
        onRetry: () => _loadMenuItems(),
      );
    }
  }

  Future<void> _loadPinnedItems() async {
    try {
      final profile =
          await context.read<AuthProvider>().getCurrentUserProfile();
      final eateryId = (profile?['eateryId'] ?? '').toString();
      if (eateryId.isEmpty) return;

      final doc = await FirebaseFirestore.instance
          .collection('eateries')
          .doc(eateryId)
          .collection('settings')
          .doc('pinned_menu_items')
          .get();

      if (doc.exists && doc.data() != null) {
        final data = doc.data()!;
        final pinned = data['pinnedIds'] as List<dynamic>? ?? [];
        setState(() {
          _pinnedItemIds = pinned.map((e) => e.toString()).toList();
        });
      }
    } catch (_) {
      // Silently fail - pinned items are not critical
    }
  }

  bool _isPinned(String itemId) {
    return _pinnedItemIds.contains(itemId);
  }

  void _initPendingOrdersStream() {
    _pendingOrdersSubscription?.cancel();
    _pendingOrdersSubscription =
        ApiService.getPendingOrdersStream(limit: 25).listen((orders) {
      if (!mounted) return;
      setState(() => _pendingOrders = orders);
    }, onError: (Object error) {
      if (!mounted) return;
      debugPrint('POS: pending-orders stream failed: $error');
    });
  }

  Future<void> _pickPendingOrder() async {
    if (!mounted) return;

    final selected = await showDialog<Map<String, dynamic>?>(
      context: context,
      builder: (context) {
        return AlertDialog(
          title: const Text('Select Preparing Order'),
          content: SizedBox(
            width: 520,
            child: _pendingOrders.isEmpty
                ? const Text('No pending orders found.')
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: _pendingOrders.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final o = _pendingOrders[index];
                      final id = (o['id'] ?? '').toString();
                      final total =
                          (o['totalAmount'] as num?)?.toDouble() ?? 0.0;
                      return ListTile(
                        title: Text(
                          id.isEmpty
                              ? 'Order'
                              : 'Order #${id.substring(0, id.length > 6 ? 6 : id.length)}',
                        ),
                        subtitle: Text('₱${total.toStringAsFixed(2)}'),
                        onTap: () => Navigator.of(context).pop(o),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(null),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );

    if (selected == null) return;
    final id = (selected['id'] ?? '').toString().trim();
    if (id.isEmpty) return;
    setState(() {
      _targetPendingOrderId = id;
      _addRequestId = '';
    });

    if (_addToExistingOrder && _targetPendingOrderId.isNotEmpty) {
      await _prefillPendingOrderIntoCart(_targetPendingOrderId);
    }
  }

  int _qtyInCart(String menuId) {
    final idx = _cartItems.indexWhere(
      (e) => (e['id'] ?? '').toString().trim() == menuId,
    );
    if (idx < 0) return 0;
    final q = _cartItems[idx]['quantity'];
    if (q is int) return q;
    if (q is num) return q.toInt();
    return int.tryParse((q ?? '').toString()) ?? 0;
  }

  void _setQtyForItem(Map<String, dynamic> item, int nextQty) {
    _dismissCartSuccess();
    final menuId = (item['id'] ?? '').toString().trim();
    if (menuId.isEmpty) return;

    final inventoryItemId = (item['inventoryItemId'] ?? '').toString().trim();
    final recipeId = (item['recipeId'] ?? '').toString().trim();
    final isLinked = inventoryItemId.isNotEmpty || recipeId.isNotEmpty;
    final servingsRaw = item['availableServings'];
    final servings = servingsRaw is num
        ? servingsRaw.toInt()
        : int.tryParse((servingsRaw ?? '').toString()) ?? 0;
    final manualAvailability = item['isAvailable'];
    final isAvailable = manualAvailability is bool ? manualAvailability : true;
    final rawIssues = item['stockIssues'];
    final hasStockIssues = rawIssues is List && rawIssues.isNotEmpty;
    final unavailabilityReason = menuUnavailabilityReason(item);

    if (nextQty > 0 &&
        (!isAvailable || (isLinked && (servings <= 0 || hasStockIssues)))) {
      HapticHelper.error();
      final message = !isAvailable
          ? (unavailabilityReason.isEmpty
              ? 'This item is unavailable.'
              : 'This item is unavailable: $unavailabilityReason')
          : (unavailabilityReason.isEmpty
              ? 'This item is out of stock.'
              : unavailabilityReason);
      _showInlineError(message);
      return;
    }

    final cappedQty =
        isLinked ? (servings > 0 ? nextQty.clamp(0, servings) : 0) : nextQty;
    final exceeded = isLinked && nextQty > cappedQty;

    setState(() {
      _cartSheetTick.value++;
      final idx = _cartItems.indexWhere(
        (e) => (e['id'] ?? '').toString().trim() == menuId,
      );

      if (cappedQty <= 0) {
        if (idx >= 0) {
          _cartItems.removeAt(idx);
          HapticHelper.removeFromCart();
        }
        _calculateTotal();
        if (_cartItems.isEmpty) {
          _newOrderTempId = '';
        }
        return;
      }

      // Generate real order ID for new orders when first item is added
      if (!_addToExistingOrder && _newOrderTempId.isEmpty) {
        _newOrderTempId = _generateOrderId();
      }

      final priceRaw = item['price'];
      final price = priceRaw is num
          ? priceRaw.toDouble()
          : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;

      final wasEmpty = idx < 0;
      if (idx >= 0) {
        _cartItems[idx]['quantity'] = cappedQty;
        _cartItems[idx]['subtotal'] = price * cappedQty;
      } else {
        _cartItems.add({
          ...item,
          'id': menuId,
          'quantity': cappedQty,
          'subtotal': price * cappedQty,
        });
      }
      _calculateTotal();

      // Haptic feedback for adding to cart
      if (wasEmpty || nextQty > 0) {
        HapticHelper.addToCart();
      }
    });

    if (exceeded) {
      HapticHelper.error();
      _showInlineError(
        unavailabilityReason.isEmpty
            ? 'Only $servings left in stock.'
            : 'Not enough stock: $unavailabilityReason',
      );
    }
  }

  List<String> _availableCategories() {
    final set = <String>{};
    // Add 'Pinned' if there are pinned items
    if (_pinnedItemIds.isNotEmpty) {
      set.add('Pinned');
    }
    for (final it in _menuItems) {
      final c = (it['category'] ?? '').toString().trim();
      if (c.isNotEmpty) set.add(c);
    }
    final list = set.toList()
      ..sort((a, b) {
        // Always show Pinned first, then alphabetically
        if (a == 'Pinned') return -1;
        if (b == 'Pinned') return 1;
        return a.compareTo(b);
      });
    return ['All', ...list];
  }

  List<String> _extractCategories(Map<String, dynamic> item) {
    final raw = item['categories'];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
    }

    final single = (item['category'] ?? '').toString().trim();
    return single.isEmpty ? const [] : [single];
  }

  Widget _buildMenuByCategory({
    required List<Map<String, dynamic>> items,
    required int crossAxisCount,
    required double childAspectRatio,
  }) {
    Widget header(String title) {
      final theme = Theme.of(context);
      return Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
        child: Row(
          children: [
            Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Divider(
                color: theme.colorScheme.outline,
                height: 1,
              ),
            ),
          ],
        ),
      );
    }

    final grouped = <String, List<Map<String, dynamic>>>{};

    // First, add pinned items as a separate group if showing All
    final pinnedItems = items
        .where((item) => _isPinned((item['id'] ?? '').toString()))
        .toList();
    if (pinnedItems.isNotEmpty) {
      grouped['Pinned'] = pinnedItems;
    }

    // Then group by category (including pinned items in their original category too)
    for (final item in items) {
      final cats = _extractCategories(item);
      final key = (cats.isNotEmpty
              ? cats.first
              : (item['category'] ?? '').toString().trim())
          .trim();
      final normalized = key.isEmpty ? 'Uncategorized' : key;
      // Add to category group (pinned items appear in both)
      grouped.putIfAbsent(normalized, () => []).add(item);
    }

    final keys = grouped.keys.toList()
      ..sort((a, b) {
        // Always show Pinned first
        if (a == 'Pinned') return -1;
        if (b == 'Pinned') return 1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });

    return ListView.builder(
      padding: const EdgeInsets.only(bottom: 16),
      itemCount: keys.length,
      itemBuilder: (context, sectionIndex) {
        final key = keys[sectionIndex];
        final sectionItems = grouped[key] ?? const [];

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header(key),
            GridView.builder(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                childAspectRatio: childAspectRatio,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
              ),
              itemCount: sectionItems.length,
              itemBuilder: (context, index) {
                final item = sectionItems[index];
                final id = (item['id'] ?? '').toString().trim();
                final qty = id.isEmpty ? 0 : _qtyInCart(id);
                return _MenuItemCard(
                  item: item,
                  quantityInCart: qty,
                  onIncrement: () => _setQtyForItem(item, qty + 1),
                  onDecrement: () => _setQtyForItem(item, qty - 1),
                );
              },
            ),
          ],
        );
      },
    );
  }

  List<Map<String, dynamic>> _menuSearchBaseItems() {
    final cats = _availableCategories();
    final selected =
        cats.contains(_selectedCategory) ? _selectedCategory : 'All';
    if (selected == 'All') return _menuItems;
    if (selected == 'Pinned') {
      return _menuItems
          .where((m) => _isPinned((m['id'] ?? '').toString()))
          .toList();
    }
    return _menuItems
        .where((m) =>
            _extractCategories(m).contains(selected) ||
            (m['category'] ?? '').toString().trim() == selected)
        .toList();
  }

  List<Map<String, dynamic>> _filteredMenuItems() {
    final base = _menuSearchBaseItems();
    final query = _menuSearchQuery.trim();
    if (query.isEmpty) return base;
    return filterAndRankMenuItems(base, query);
  }

  Widget _buildCatalogControls() {
    final cats = _availableCategories();
    final theme = Theme.of(context);
    final query = _menuSearchQuery.trim();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 40,
            child: Row(
              children: [
                Expanded(
                  child: cats.length <= 1
                      ? const SizedBox.shrink()
                      : DecoratedBox(
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surface,
                            border:
                                Border.all(color: theme.colorScheme.outline),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: DropdownButtonHideUnderline(
                              child: DropdownButton<String>(
                                value: cats.contains(_selectedCategory)
                                    ? _selectedCategory
                                    : cats.first,
                                isDense: true,
                                isExpanded: true,
                                borderRadius: BorderRadius.circular(12),
                                icon: const Icon(Icons.expand_more),
                                style: theme.textTheme.labelMedium?.copyWith(
                                  fontWeight: FontWeight.w700,
                                  color: theme.colorScheme.onSurface,
                                ),
                                items: cats
                                    .map(
                                      (cat) => DropdownMenuItem<String>(
                                        value: cat,
                                        child: Text(
                                          cat,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: (cat) {
                                  if (cat == null) return;
                                  setState(() {
                                    _selectedCategory = cat;
                                  });
                                },
                              ),
                            ),
                          ),
                        ),
                ),
                IconButton(
                  tooltip: _showMenuList
                      ? 'Switch to grid view'
                      : 'Switch to list view',
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      setState(() => _showMenuList = !_showMenuList),
                  icon: Icon(
                    _showMenuList
                        ? Icons.grid_view_outlined
                        : Icons.view_list_outlined,
                  ),
                ),
                if (_tableSelectionEnabled && _tableCount > 0) ...[
                  const SizedBox(width: 4),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: ActionChip(
                      avatar: Icon(Icons.table_restaurant_outlined,
                          size: 16, color: theme.colorScheme.primary),
                      label: Text(
                        'Tables: ${_occupiedTables.length}/$_tableCount',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      tooltip: 'Go to Orders / Tables',
                      visualDensity: VisualDensity.compact,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      side: BorderSide(
                          color: theme.colorScheme.primary
                              .withValues(alpha: 0.45)),
                      backgroundColor: theme.colorScheme.primaryContainer
                          .withValues(alpha: 0.4),
                      onPressed: widget.onOpenTables,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (query.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '${_filteredMenuItems().length} result${_filteredMenuItems().length == 1 ? '' : 's'} for "$query"',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildMenuList(List<Map<String, dynamic>> items) {
    if (items.isEmpty) {
      return const Center(child: Text('No menu items found.'));
    }

    final grouped = <String, List<Map<String, dynamic>>>{};
    if (_selectedCategory == 'All') {
      final pinnedItems = items
          .where((item) => _isPinned((item['id'] ?? '').toString()))
          .toList();
      if (pinnedItems.isNotEmpty) {
        grouped['Pinned'] = pinnedItems;
      }
    }
    for (final item in items) {
      final cats = _extractCategories(item);
      final key = (cats.isNotEmpty
              ? cats.first
              : (item['category'] ?? '').toString().trim())
          .trim();
      final normalized = key.isEmpty ? 'Uncategorized' : key;
      grouped.putIfAbsent(normalized, () => []).add(item);
    }
    final keys = grouped.keys.toList()
      ..sort((a, b) {
        if (a == 'Pinned') return -1;
        if (b == 'Pinned') return 1;
        return a.toLowerCase().compareTo(b.toLowerCase());
      });

    Widget row(Map<String, dynamic> item) {
      final id = (item['id'] ?? '').toString().trim();
      final quantity = id.isEmpty ? 0 : _qtyInCart(id);
      final inventoryItemId = (item['inventoryItemId'] ?? '').toString();
      final recipeId = (item['recipeId'] ?? '').toString();
      final isLinked = inventoryItemId.isNotEmpty || recipeId.isNotEmpty;
      final servingsRaw = item['availableServings'];
      final servings = servingsRaw is num
          ? servingsRaw.toInt()
          : int.tryParse((servingsRaw ?? '').toString()) ?? 0;
      final manualAvailability = item['isAvailable'];
      final manualOn = manualAvailability is bool ? manualAvailability : true;
      final rawIssues = item['stockIssues'];
      final hasStockIssues = rawIssues is List && rawIssues.isNotEmpty;
      final unavailabilityReason = menuUnavailabilityReason(item);
      final isAvailable =
          manualOn && !(isLinked && (servings <= 0 || hasStockIssues));
      final status =
          unavailabilityReason.isEmpty ? 'Available' : unavailabilityReason;
      final priceRaw = item['price'] ?? 0;
      final price = priceRaw is num
          ? priceRaw.toDouble()
          : double.tryParse(priceRaw.toString()) ?? 0.0;
      final category = (item['category'] ?? '').toString().trim();

      return Card(
        margin: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            children: [
              Icon(
                Icons.circle,
                size: 10,
                color: isAvailable
                    ? Theme.of(context).colorScheme.secondary
                    : Theme.of(context).colorScheme.error,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      (item['name'] ?? '').toString(),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      [if (category.isNotEmpty) category, status].join(' · '),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 84,
                child: Text(
                  '₱${price.toStringAsFixed(2)}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 164,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (quantity > 0)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Decrease',
                            visualDensity: VisualDensity.compact,
                            onPressed: () => _setQtyForItem(item, quantity - 1),
                            icon: const Icon(Icons.remove_circle_outline),
                          ),
                          Text(
                            '$quantity',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          IconButton(
                            tooltip: 'Increase',
                            visualDensity: VisualDensity.compact,
                            onPressed: isAvailable
                                ? () => _setQtyForItem(item, quantity + 1)
                                : null,
                            icon: const Icon(Icons.add_circle_outline),
                          ),
                        ],
                      )
                    else
                      IconButton(
                        tooltip: isAvailable ? 'Add to cart' : status,
                        visualDensity: VisualDensity.compact,
                        onPressed:
                            isAvailable ? () => _setQtyForItem(item, 1) : null,
                        icon: const Icon(Icons.add_shopping_cart_outlined),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: keys.length,
      itemBuilder: (context, sectionIndex) {
        final key = keys[sectionIndex];
        final sectionItems = grouped[key] ?? const [];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
              child: Row(
                children: [
                  Text(
                    key,
                    style: Theme.of(context).textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Divider(
                      color: Theme.of(context).colorScheme.outline,
                      height: 1,
                    ),
                  ),
                ],
              ),
            ),
            for (var i = 0; i < sectionItems.length; i++) ...[
              row(sectionItems[i]),
              if (i != sectionItems.length - 1) const SizedBox(height: 8),
            ],
            const SizedBox(height: 12),
          ],
        );
      },
    );
  }

  void _updateQuantity(int index, int quantity) {
    if (quantity <= 0) {
      _removeFromCart(index);
      return;
    }

    _dismissCartSuccess();
    setState(() {
      _cartSheetTick.value++;
      _cartItems[index]['quantity'] = quantity;
      _cartItems[index]['subtotal'] = quantity * _cartItems[index]['price'];
      _calculateTotal();
    });
  }

  void _removeFromCart(int index) {
    _dismissCartSuccess();
    setState(() {
      _cartSheetTick.value++;
      _cartItems.removeAt(index);
      _calculateTotal();
    });
  }

  void _calculateTotal() {
    _totalAmount = _cartItems.fold(
      0.0,
      (sum, item) => sum + (item['subtotal'] as double),
    );
  }

  /// Empties the cart and resets everything scoped to the order in progress.
  /// Shared by the Clear button and the post-submit path so the two cannot
  /// drift apart.
  ///
  /// [dismissSuccess] keeps the in-cart success banner alive when the flow that
  /// just show it (order created) clears the cart itself.
  void _clearCart({bool dismissSuccess = true}) {
    if (!mounted) return;
    if (dismissSuccess) _dismissCartSuccess();
    setState(() {
      _cartSheetTick.value++;
      _cartItems.clear();
      _baselineQtyByMenuId.clear();
      _totalAmount = 0.0;
      _newOrderTempId = '';
      _addRequestId = '';
      if (!_addToExistingOrder) {
        _targetPendingOrderId = '';
      }
    });
  }

  void _dismissCartSuccess() {
    _successDismissTimer?.cancel();
    if (_cartSuccessMessage == null) return;
    setState(() {
      _cartSheetTick.value++;
      _cartSuccessMessage = null;
    });
  }

  @override
  void didUpdateWidget(covariant POSScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.globalSearchQuery != widget.globalSearchQuery) {
      if (_globalMenuSearchListener != null) {
        oldWidget.globalSearchQuery?.removeListener(_globalMenuSearchListener!);
      }
      _menuSearchQuery =
          widget.globalSearchQuery?.value.trim() ?? _menuSearchQuery;
      if (_globalMenuSearchListener != null) {
        widget.globalSearchQuery?.addListener(_globalMenuSearchListener!);
      }
    }
  }

  @override
  void dispose() {
    if (_globalMenuSearchListener != null) {
      widget.globalSearchQuery?.removeListener(_globalMenuSearchListener!);
    }
    _successDismissTimer?.cancel();
    _printerHintDismissTimer?.cancel();
    _pendingOrdersSubscription?.cancel();
    _cartSheetTick.dispose();
    super.dispose();
  }

  /// Creates a new order as preparing, capturing payment details up front.
  Future<void> _createOrder() async {
    if (_cartItems.isEmpty) {
      _showInlineError('Cart is empty');
      return;
    }

    if (!await _ensureOnDutyForOrder()) return;

    // Hard guard: do not allow cart qty to exceed available servings, or allow
    // ordering items manually marked unavailable.
    final invalid = <String>[];
    for (final cart in _cartItems) {
      final menuId = (cart['id'] ?? '').toString().trim();
      if (menuId.isEmpty) continue;
      final menu = _menuItems.firstWhere(
        (m) => (m['id'] ?? '').toString().trim() == menuId,
        orElse: () => const <String, dynamic>{},
      );
      if (menu.isEmpty) continue;

      final inventoryItemId = (menu['inventoryItemId'] ?? '').toString().trim();
      final recipeId = (menu['recipeId'] ?? '').toString().trim();
      final isLinked = inventoryItemId.isNotEmpty || recipeId.isNotEmpty;
      final servingsRaw = menu['availableServings'];
      final servings = servingsRaw is num
          ? servingsRaw.toInt()
          : int.tryParse((servingsRaw ?? '').toString()) ?? 0;
      final manualAvailability = menu['isAvailable'];
      final isAvailable =
          manualAvailability is bool ? manualAvailability : true;
      final rawIssues = menu['stockIssues'];
      final hasStockIssues = rawIssues is List && rawIssues.isNotEmpty;
      final unavailabilityReason = menuUnavailabilityReason(menu);

      final qtyRaw = cart['quantity'];
      final qty = qtyRaw is num
          ? qtyRaw.toInt()
          : int.tryParse((qtyRaw ?? '').toString()) ?? 0;

      if (!isAvailable ||
          (isLinked && (servings <= 0 || hasStockIssues)) ||
          (isLinked && qty > servings)) {
        final name = (menu['name'] ?? cart['name'] ?? 'Item').toString();
        invalid.add(
          unavailabilityReason.isEmpty ? name : '$name ($unavailabilityReason)',
        );
      }
    }

    if (invalid.isNotEmpty) {
      _showInlineError(
        'Some items are unavailable or exceed stock: ${invalid.take(3).join(', ')}',
      );
      return;
    }

    OrderFinalizationResult? finalization;
    if (!_addToExistingOrder) {
      if (_tableSelectionEnabled && _tableCount <= 0) {
        _showInlineError(
          'Table selection is enabled but no tables are configured. Ask an admin to set the table count.',
        );
        return;
      }
      if (_tableSelectionEnabled) {
        await _refreshOccupiedTables(silent: false);
        if (!mounted) return;
      }

      finalization = await showOrderFinalizationDialog(
        context,
        totalAmount: _totalAmount,
        gcashConfig: GcashPaymentConfig(
          enabled: _gcashEnabled,
          accountName: _gcashAccountName,
          accountNumber: _gcashAccountNumber,
          qrBase64: _gcashQrBase64,
        ),
        tableSelection: _tableSelectionEnabled
            ? OrderTableSelection(
                enabled: true,
                tableCount: _tableCount,
                occupiedTables: _occupiedTables,
                tablesWithActiveOrders: _tablesWithActiveOrders,
                mergedMemberToAnchor: _mergedMemberToAnchor,
                mergedGroups: _mergedGroups,
                onClearTable: (tableNumber) async {
                  await ApiService.clearTable(tableNumber);
                  if (!mounted) return;
                  await _refreshOccupiedTables();
                },
                onMergeTables: (anchor, members) async {
                  await ApiService.mergeTables(
                      anchorTable: anchor, memberTables: members);
                  if (!mounted) return;
                  await _refreshOccupiedTables();
                },
              )
            : null,
      );
      if (finalization == null || !mounted) return;

      final selectedTable = finalization.tableNumber;
      if (selectedTable != null && _occupiedTables.contains(selectedTable)) {
        // A freshly-merged anchor is occupied by its merge session; allow it.
        final mergedGroup = _mergedGroups[selectedTable];
        final isMergedAnchor = mergedGroup != null && mergedGroup.length > 1;
        if (!isMergedAnchor) {
          _showInlineError(
            'Table $selectedTable is no longer available. Please choose another table.',
          );
          return;
        }
      }
    }

    if (_addToExistingOrder && _targetPendingOrderId.trim().isEmpty) {
      await _pickPendingOrder();
      if (!mounted) return;
      if (_targetPendingOrderId.trim().isEmpty) {
        return;
      }
    }

    setState(() {
      _cartSheetTick.value++;
      _isLoading = true;
    });

    try {
      final List<Map<String, dynamic>> orderItems;
      if (_addToExistingOrder) {
        final deltas = <Map<String, dynamic>>[];
        for (final item in _cartItems) {
          final menuId = (item['id'] ?? '').toString().trim();
          if (menuId.isEmpty) continue;
          final qtyRaw = item['quantity'];
          final qty = qtyRaw is num
              ? qtyRaw.toInt()
              : int.tryParse((qtyRaw ?? '').toString()) ?? 0;
          final baseline = _baselineQtyByMenuId[menuId] ?? 0;
          final deltaQty = qty - baseline;
          if (deltaQty <= 0) continue;
          final price = item['price'];
          final priceNum = price is num
              ? price.toDouble()
              : double.tryParse((price ?? '').toString()) ?? 0.0;
          deltas.add({
            'menuItemId': menuId,
            'name': item['name'],
            'quantity': deltaQty,
            'price': priceNum,
            'subtotal': priceNum * deltaQty,
          });
        }
        if (deltas.isEmpty) {
          setState(() {
            _cartSheetTick.value++;
            _isLoading = false;
          });
          _showInlineError('No new items to add.');
          return;
        }
        orderItems = deltas;
      } else {
        orderItems = _cartItems
            .map((item) => {
                  'menuItemId': item['id'],
                  'name': item['name'],
                  'quantity': item['quantity'],
                  'price': item['price'],
                  'subtotal': item['subtotal'],
                })
            .toList();
      }

      if (_addToExistingOrder) {
        // Reuse the same id for any retry of this action so the backend can
        // short-circuit a duplicate add.
        final requestId =
            _addRequestId.isNotEmpty ? _addRequestId : _generateOrderId();
        _addRequestId = requestId;
        await ApiService.addItemsToPendingOrder(
          orderId: _targetPendingOrderId,
          items: orderItems,
          addRequestId: requestId,
        );
      } else {
        final created = await ApiService.createOrder(
          items: orderItems,
          paymentMethod: finalization?.payment.method ?? 'cash',
          orderId: _newOrderTempId.isNotEmpty ? _newOrderTempId : null,
          completeNow: false,
          amountReceived: finalization?.payment.amountReceived,
          change: finalization?.payment.change,
          referenceNumber: finalization?.payment.referenceNumber,
          paymentStatus: finalization?.payment.paymentStatus ?? 'pending',
          tableNumber: finalization?.tableNumber,
        );
        final createdOrder =
            (created['data'] as Map?)?.cast<String, dynamic>() ??
                <String, dynamic>{};
        unawaited(_autoPrintKitchenTicket(
          order: createdOrder,
          items: orderItems,
          tableNumber: finalization?.tableNumber,
        ));
        final shouldAutoPrintReceipt = _receiptPrintingEnabled &&
            _autoPrintReceiptEnabled &&
            (_printerAvailability[PrinterRole.counter]?.available ?? false);
        if (shouldAutoPrintReceipt) {
          unawaited(_autoPrintCreatedOrderReceipt(
            order: createdOrder,
            items: orderItems,
            totalAmount: _totalAmount,
            finalization: finalization,
          ));
        }
      }

      if (mounted) {
        setState(() {
          _cartSheetTick.value++;
          _isLoading = false;
          _inlineError = null;
          _inlineErrorContext = null;
          _inlineErrorRetry = null;
          _inlineErrorActionLabel = null;
          _cartSuccessMessage = _addToExistingOrder
              ? 'Items added to order!'
              : 'Order created with payment. Mark items prepared in Orders when ready.';
        });
        _successDismissTimer?.cancel();
        _successDismissTimer = Timer(const Duration(seconds: 5), () {
          if (!mounted) return;
          setState(() => _cartSuccessMessage = null);
        });
        _clearCart(dismissSuccess: false);

        unawaited(_loadMenuItems(showErrors: false));

        // Success haptic feedback
        HapticHelper.orderComplete();
      }
    } catch (e) {
      if (StaffShiftGate.isTimeInRequiredError(e)) {
        _applyShiftStatus(onDuty: false);
        _showShiftWarningInCart();
        return;
      }
      // Create/add-to-pending may have committed before the response failed.
      // Never offer a blind retry here; tell the cashier to verify in Orders.
      _showInlineError(
        'The order may have been saved. Check Orders before trying again: $e',
        operationContext: 'order',
      );
    }
  }

  List<Map<String, dynamic>> _processMenuItems(
    List<Map<String, dynamic>> menuItems,
    List<Map<String, dynamic>> inventoryItems,
  ) {
    return _enrichMenuItems(menuItems, inventoryItems);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: _menuStream,
      builder: (context, menuSnapshot) {
        return FutureBuilder<Map<String, dynamic>>(
          future: _inventoryFuture,
          builder: (context, inventorySnapshot) {
            final menuData = menuSnapshot.data;
            final inventoryData = inventorySnapshot.hasData
                ? inventorySnapshot.data
                : _lastInventorySnapshotData;
            final menuChanged =
                menuData != null && !identical(menuData, _lastMenuSnapshotData);
            final inventoryChanged = inventorySnapshot.hasData &&
                !identical(inventorySnapshot.data, _lastInventorySnapshotData);
            if (menuChanged) _lastMenuSnapshotData = menuData;
            if (inventoryChanged) {
              _lastInventorySnapshotData = inventorySnapshot.data;
            }
            final inventoryItems = inventoryData != null
                ? List<Map<String, dynamic>>.from(
                    inventoryData['data'] ?? const [])
                : <Map<String, dynamic>>[];
            if (menuChanged || inventoryChanged) {
              _menuItems = _processMenuItems(
                menuData ?? _lastMenuSnapshotData ?? const [],
                inventoryItems,
              );
            }
            if (_lastMenuSnapshotData != null &&
                _lastInventorySnapshotData != null) {
              _hasLoadedMenu = true;
            }
            final showInitialSkeleton = !_hasLoadedMenu;

            return LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth;
                final isCompact = width < 780;
                final isShortHeight = constraints.maxHeight < 420;
                final crossAxisCount = width < 520
                    ? 2
                    : width >= 1100
                        ? 4
                        : width >= 820
                            ? 3
                            : 2;
                final childAspectRatio = width < 520
                    ? (isShortHeight ? 0.60 : 0.64)
                    : crossAxisCount == 2
                        ? (isShortHeight ? 0.64 : 0.68)
                        : crossAxisCount == 3
                            ? (isShortHeight ? 0.70 : 0.74)
                            : (isShortHeight ? 0.78 : 0.82);

                final menuSearchActive = _menuSearchQuery.trim().isNotEmpty;
                final filteredMenuItems = _filteredMenuItems();

                return Scaffold(
                  appBar: widget.showAppBar
                      ? SmartEatHeader(
                          leading: Navigator.of(context).canPop()
                              ? IconButton(
                                  icon: const Icon(Icons.arrow_back),
                                  onPressed: () =>
                                      Navigator.of(context).maybePop(),
                                )
                              : null,
                          titleText: _addToExistingOrder &&
                                  _targetPendingOrderId.trim().isNotEmpty
                              ? 'Add Items - Order #${_shortOrderId(_targetPendingOrderId)}'
                              : 'Point of Sale',
                          actions: [
                            const SageHeaderButton(),
                            if (isCompact)
                              IconButton(
                                tooltip: _addToExistingOrder
                                    ? 'Add to Order'
                                    : 'New Order',
                                onPressed: () async {
                                  if (_isLoading) return;
                                  final next = !_addToExistingOrder;
                                  setState(() {
                                    _addToExistingOrder = next;
                                    _addRequestId = '';
                                    if (!next) {
                                      _targetPendingOrderId = '';
                                      _baselineQtyByMenuId.clear();
                                    }
                                  });
                                  if (next) {
                                    await _pickPendingOrder();
                                    if (!mounted) return;
                                    if (_targetPendingOrderId.trim().isEmpty) {
                                      setState(() {
                                        _addToExistingOrder = false;
                                      });
                                    }
                                  }
                                },
                                icon: Icon(
                                  _addToExistingOrder
                                      ? Icons.playlist_add_check
                                      : Icons.playlist_add,
                                ),
                              )
                            else
                              TextButton.icon(
                                onPressed: () async {
                                  if (_isLoading) return;
                                  final next = !_addToExistingOrder;
                                  setState(() {
                                    _addToExistingOrder = next;
                                    _addRequestId = '';
                                    if (!next) {
                                      _targetPendingOrderId = '';
                                      _baselineQtyByMenuId.clear();
                                    }
                                  });
                                  if (next) {
                                    await _pickPendingOrder();
                                    if (!mounted) return;
                                    if (_targetPendingOrderId.trim().isEmpty) {
                                      setState(() {
                                        _addToExistingOrder = false;
                                      });
                                    }
                                  }
                                },
                                icon: Icon(
                                  _addToExistingOrder
                                      ? Icons.playlist_add_check
                                      : Icons.playlist_add,
                                ),
                                label: Text(
                                  _addToExistingOrder
                                      ? 'Add to Order'
                                      : 'New Order',
                                ),
                              ),
                            if (isCompact)
                              IconButton(
                                tooltip: _cartItems.isEmpty
                                    ? 'Cart'
                                    : 'Cart (${_cartItems.length})',
                                onPressed: _openCartSheet,
                                icon: const Icon(Icons.shopping_cart_outlined),
                              ),
                            IconButton(
                              icon: const Icon(Icons.refresh),
                              onPressed: _loadMenuItems,
                            ),
                          ],
                        )
                      : null,
                  bottomNavigationBar: isCompact
                      ? SafeArea(
                          top: false,
                          child: Container(
                            constraints: const BoxConstraints(minHeight: 56),
                            padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                            decoration: BoxDecoration(
                              color: Theme.of(context).colorScheme.surface,
                              border: Border(
                                top: BorderSide(
                                    color:
                                        Theme.of(context).colorScheme.outline),
                              ),
                            ),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Text(
                                        '₱${_totalAmount.toStringAsFixed(2)}',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleMedium
                                            ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                            ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        _cartItems.isEmpty
                                            ? 'No items'
                                            : '${_cartItems.length} item(s) in cart',
                                        style: Theme.of(context)
                                            .textTheme
                                            .bodySmall
                                            ?.copyWith(
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                              fontWeight: FontWeight.w600,
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  height: 36,
                                  child: FilledButton.icon(
                                    // Always opens the cart sheet, which owns
                                    // the pending/complete choice. Submitting
                                    // from here would bypass that decision.
                                    onPressed:
                                        _isLoading ? null : _openCartSheet,
                                    style: FilledButton.styleFrom(
                                      backgroundColor:
                                          Theme.of(context).colorScheme.primary,
                                      foregroundColor: Theme.of(context)
                                          .colorScheme
                                          .onPrimary,
                                      minimumSize: const Size(0, 36),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 6,
                                      ),
                                      tapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: VisualDensity.compact,
                                    ),
                                    icon: const Icon(
                                      Icons.shopping_cart_outlined,
                                      size: 18,
                                    ),
                                    label: Text(
                                      _cartItems.isEmpty
                                          ? 'View Cart'
                                          : _addToExistingOrder
                                              ? 'Add Items'
                                              : 'Checkout',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(fontSize: 12),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : null,
                  body: Stack(
                    children: [
                      isCompact
                          ? Column(
                              children: [
                                _buildInlineErrorBanner(),
                                _buildCatalogControls(),
                                Expanded(
                                  child: showInitialSkeleton
                                      ? SkeletonPOS(
                                          crossAxisCount: crossAxisCount,
                                          childAspectRatio: childAspectRatio,
                                          isCompact: isCompact,
                                        )
                                      : (filteredMenuItems.isEmpty &&
                                              menuSearchActive
                                          ? Center(
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(24),
                                                child: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(Icons.search_off,
                                                        size: 40,
                                                        color: Theme.of(context)
                                                            .colorScheme
                                                            .onSurfaceVariant),
                                                    const SizedBox(height: 12),
                                                    Text(
                                                        'No items match "${_menuSearchQuery.trim()}"',
                                                        textAlign:
                                                            TextAlign.center),
                                                    const SizedBox(height: 8),
                                                    TextButton(
                                                      onPressed: () {
                                                        widget.globalSearchQuery
                                                            ?.value = '';
                                                        setState(() {
                                                          _menuSearchQuery = '';
                                                        });
                                                      },
                                                      child: const Text(
                                                          'Clear search'),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            )
                                          : (_showMenuList
                                              ? _buildMenuList(
                                                  filteredMenuItems)
                                              : (menuSearchActive ||
                                                      _selectedCategory !=
                                                          'All')
                                                  ? GridView.builder(
                                                      padding:
                                                          const EdgeInsets.all(
                                                              12),
                                                      gridDelegate:
                                                          SliverGridDelegateWithFixedCrossAxisCount(
                                                        crossAxisCount:
                                                            crossAxisCount,
                                                        childAspectRatio:
                                                            childAspectRatio,
                                                        crossAxisSpacing: 12,
                                                        mainAxisSpacing: 12,
                                                      ),
                                                      itemCount:
                                                          filteredMenuItems
                                                              .length,
                                                      itemBuilder:
                                                          (context, index) {
                                                        final item =
                                                            filteredMenuItems[
                                                                index];
                                                        final id =
                                                            (item['id'] ?? '')
                                                                .toString()
                                                                .trim();
                                                        final qty = id.isEmpty
                                                            ? 0
                                                            : _qtyInCart(id);
                                                        return _MenuItemCard(
                                                          item: item,
                                                          quantityInCart: qty,
                                                          onIncrement: () =>
                                                              _setQtyForItem(
                                                                  item,
                                                                  qty + 1),
                                                          onDecrement: () =>
                                                              _setQtyForItem(
                                                                  item,
                                                                  qty - 1),
                                                        );
                                                      },
                                                    )
                                                  : _buildMenuByCategory(
                                                      items: filteredMenuItems,
                                                      crossAxisCount:
                                                          crossAxisCount,
                                                      childAspectRatio:
                                                          childAspectRatio,
                                                    ))),
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                Expanded(
                                  flex: 3,
                                  child: Column(
                                    children: [
                                      _buildInlineErrorBanner(),
                                      _buildCatalogControls(),
                                      Expanded(
                                        child: showInitialSkeleton
                                            ? SkeletonPOS(
                                                crossAxisCount: crossAxisCount,
                                                childAspectRatio:
                                                    childAspectRatio,
                                                isCompact: isCompact,
                                              )
                                            : (filteredMenuItems.isEmpty &&
                                                    menuSearchActive
                                                ? Center(
                                                    child: Padding(
                                                      padding:
                                                          const EdgeInsets.all(
                                                              24),
                                                      child: Column(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        children: [
                                                          Icon(Icons.search_off,
                                                              size: 40,
                                                              color: Theme.of(
                                                                      context)
                                                                  .colorScheme
                                                                  .onSurfaceVariant),
                                                          const SizedBox(
                                                              height: 12),
                                                          Text(
                                                              'No items match "${_menuSearchQuery.trim()}"',
                                                              textAlign:
                                                                  TextAlign
                                                                      .center),
                                                          const SizedBox(
                                                              height: 8),
                                                          TextButton(
                                                            onPressed: () {
                                                              widget
                                                                  .globalSearchQuery
                                                                  ?.value = '';
                                                              setState(() {
                                                                _menuSearchQuery =
                                                                    '';
                                                              });
                                                            },
                                                            child: const Text(
                                                                'Clear search'),
                                                          ),
                                                        ],
                                                      ),
                                                    ),
                                                  )
                                                : (_showMenuList
                                                    ? _buildMenuList(
                                                        filteredMenuItems)
                                                    : (menuSearchActive ||
                                                            _selectedCategory !=
                                                                'All')
                                                        ? GridView.builder(
                                                            padding:
                                                                const EdgeInsets
                                                                    .all(12),
                                                            gridDelegate:
                                                                SliverGridDelegateWithFixedCrossAxisCount(
                                                              crossAxisCount:
                                                                  crossAxisCount,
                                                              childAspectRatio:
                                                                  childAspectRatio,
                                                              crossAxisSpacing:
                                                                  12,
                                                              mainAxisSpacing:
                                                                  12,
                                                            ),
                                                            itemCount:
                                                                filteredMenuItems
                                                                    .length,
                                                            itemBuilder:
                                                                (context,
                                                                    index) {
                                                              final item =
                                                                  filteredMenuItems[
                                                                      index];
                                                              final id =
                                                                  (item['id'] ??
                                                                          '')
                                                                      .toString()
                                                                      .trim();
                                                              final qty = id
                                                                      .isEmpty
                                                                  ? 0
                                                                  : _qtyInCart(
                                                                      id);
                                                              return _MenuItemCard(
                                                                item: item,
                                                                quantityInCart:
                                                                    qty,
                                                                onIncrement: () =>
                                                                    _setQtyForItem(
                                                                        item,
                                                                        qty +
                                                                            1),
                                                                onDecrement: () =>
                                                                    _setQtyForItem(
                                                                        item,
                                                                        qty -
                                                                            1),
                                                              );
                                                            },
                                                          )
                                                        : _buildMenuByCategory(
                                                            items:
                                                                filteredMenuItems,
                                                            crossAxisCount:
                                                                crossAxisCount,
                                                            childAspectRatio:
                                                                childAspectRatio,
                                                          ))),
                                      ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: width >= 1200 ? 420 : 360,
                                  child: Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        0, 16, 16, 16),
                                    child: _CartPanel(
                                      cartItems: _cartItems,
                                      totalAmount: _totalAmount,
                                      isLoading: showInitialSkeleton,
                                      successMessage: _cartSuccessMessage,
                                      errorMessage: _inlineErrorMessage,
                                      onDismissError: _clearInlineError,
                                      shiftBlocked: _orderActionsShiftBlocked,
                                      showShiftWarning:
                                          _shiftRequired && !_shiftOnDuty,
                                      onShiftBlockedTap: _onShiftBlockedTap,
                                      onGoToProfile: _openProfileForTimeIn,
                                      isAddToExistingOrder: _addToExistingOrder,
                                      orderId: _addToExistingOrder
                                          ? _targetPendingOrderId
                                          : _newOrderTempId,
                                      isNewOrder: !_addToExistingOrder,
                                      baselineQtyByMenuId: _baselineQtyByMenuId,
                                      showPrinterSetup: !_addToExistingOrder,
                                      showKitchenPrinterSetup:
                                          !_addToExistingOrder &&
                                              _kitchenPrintingEnabled,
                                      showPrinterUnavailableHint:
                                          _showPrinterUnavailableHint,
                                      printerHintRole: _printerHintRole,
                                      printerAvailability: _printerAvailability,
                                      onSetupPrinter: _openPrinterSetup,
                                      onQuantityChanged: (index, qty) =>
                                          _updateQuantity(index, qty),
                                      onRemove: (index) =>
                                          _removeFromCart(index),
                                      onCreateOrder: () => _createOrder(),
                                      onClearCart: _clearCart,
                                      actionLabel: _addToExistingOrder
                                          ? 'Add Items'
                                          : 'Create Order',
                                    ),
                                  ),
                                ),
                              ],
                            ),
                      if (_isLoading && !showInitialSkeleton)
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
          },
        );
      },
    );
  }
}

class _CartPanel extends StatelessWidget {
  const _CartPanel({
    Key? key,
    required this.cartItems,
    required this.totalAmount,
    required this.isLoading,
    this.successMessage,
    this.errorMessage,
    this.onDismissError,
    this.shiftBlocked = false,
    this.showShiftWarning = false,
    this.onShiftBlockedTap,
    this.onGoToProfile,
    required this.isAddToExistingOrder,
    required this.orderId,
    required this.isNewOrder,
    required this.baselineQtyByMenuId,
    this.showPrinterSetup = false,
    this.showKitchenPrinterSetup = false,
    this.showPrinterUnavailableHint = false,
    this.printerHintRole = PrinterRole.counter,
    required this.printerAvailability,
    this.onSetupPrinter,
    required this.onQuantityChanged,
    required this.onRemove,
    required this.onCreateOrder,
    required this.onClearCart,
    this.actionLabel = 'Create Order',
  }) : super(key: key);

  final List<Map<String, dynamic>> cartItems;
  final double totalAmount;
  final bool isLoading;

  /// In-cart confirmation banner, e.g. after an order is created.
  final String? successMessage;
  final String? errorMessage;
  final VoidCallback? onDismissError;
  final bool shiftBlocked;
  final bool showShiftWarning;
  final VoidCallback? onShiftBlockedTap;
  final VoidCallback? onGoToProfile;
  final bool isAddToExistingOrder;
  final String orderId;
  final bool isNewOrder;
  final Map<String, int> baselineQtyByMenuId;
  final bool showPrinterSetup;
  final bool showKitchenPrinterSetup;
  final bool showPrinterUnavailableHint;
  final PrinterRole printerHintRole;
  final Map<PrinterRole, PrinterAvailabilityResult> printerAvailability;
  final void Function(PrinterRole role)? onSetupPrinter;
  final void Function(int index, int quantity) onQuantityChanged;
  final void Function(int index) onRemove;

  /// Creates the order (preparing) so it can be tracked and completed later.
  final Future<void> Function() onCreateOrder;

  final VoidCallback onClearCart;
  final String actionLabel;

  Widget _withShiftBlockedTap(Widget child) {
    if (!shiftBlocked || onShiftBlockedTap == null) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onShiftBlockedTap,
      child: child,
    );
  }

  String _shortOrderId(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.length <= 6 ? trimmed : trimmed.substring(0, 6);
  }

  int _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse((v ?? '').toString()) ?? 0;
  }

  String _formatDateTime(DateTime dateTime) {
    final hour = dateTime.hour > 12
        ? dateTime.hour - 12
        : (dateTime.hour == 0 ? 12 : dateTime.hour);
    final minute = dateTime.minute.toString().padLeft(2, '0');
    final period = dateTime.hour >= 12 ? 'PM' : 'AM';
    final month = dateTime.month.toString().padLeft(2, '0');
    final day = dateTime.day.toString().padLeft(2, '0');
    final year = dateTime.year;
    return '$month/$day/$year $hour:$minute $period';
  }

  Widget _buildAddToOrderSections(BuildContext context) {
    final theme = Theme.of(context);
    final existingIndexes = <int>[];
    final newIndexes = <int>[];

    for (var i = 0; i < cartItems.length; i++) {
      final item = cartItems[i];
      final id = (item['id'] ?? '').toString().trim();
      final qty = _asInt(item['quantity']);
      final baseline = id.isEmpty ? 0 : (baselineQtyByMenuId[id] ?? 0);
      if (baseline > 0) {
        existingIndexes.add(i);
      }
      if (qty > baseline) {
        newIndexes.add(i);
      }
    }

    final rows = <_CartSectionRow>[];
    rows.add(const _CartSectionRow.header('Existing items'));
    if (existingIndexes.isEmpty) {
      rows.add(const _CartSectionRow.note('No existing items'));
    } else {
      for (final idx in existingIndexes) {
        rows.add(_CartSectionRow.existing(idx));
      }
    }

    rows.add(const _CartSectionRow.header('New items'));
    if (newIndexes.isEmpty) {
      rows.add(const _CartSectionRow.note('No new items added yet'));
    } else {
      for (final idx in newIndexes) {
        rows.add(_CartSectionRow.delta(idx));
      }
    }

    return ListView.separated(
      padding: const EdgeInsets.all(8),
      itemCount: rows.length,
      separatorBuilder: (_, __) =>
          Divider(color: Theme.of(context).dividerColor, height: 1),
      itemBuilder: (context, i) {
        final row = rows[i];
        switch (row.type) {
          case _CartSectionRowType.header:
            return Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
              child: Text(
                row.label,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w800,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            );
          case _CartSectionRowType.note:
            return Padding(
              padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
              child: Text(
                row.label,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            );
          case _CartSectionRowType.existing:
            final index = row.index;
            final cartItem = cartItems[index];
            final id = (cartItem['id'] ?? '').toString().trim();
            final baseline = id.isEmpty ? 0 : (baselineQtyByMenuId[id] ?? 0);
            final priceRaw = cartItem['price'];
            final price = priceRaw is num
                ? priceRaw.toDouble()
                : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;
            final baselineSubtotal = baseline * price;
            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              title: Text(
                (cartItem['name'] ?? '').toString(),
                style: theme.textTheme.bodyMedium,
              ),
              subtitle: Text(
                'Existing x$baseline',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              trailing: Text(
                '₱${baselineSubtotal.toStringAsFixed(2)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            );
          case _CartSectionRowType.delta:
            final index = row.index;
            final cartItem = cartItems[index];
            final id = (cartItem['id'] ?? '').toString().trim();
            final qty = _asInt(cartItem['quantity']);
            final baseline = id.isEmpty ? 0 : (baselineQtyByMenuId[id] ?? 0);
            final delta = (qty - baseline).clamp(0, 1000000);

            final priceRaw = cartItem['price'];
            final price = priceRaw is num
                ? priceRaw.toDouble()
                : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;
            final deltaSubtotal = delta * price;

            void setDelta(int nextDelta) {
              final safe = nextDelta.clamp(0, 1000000);
              onQuantityChanged(index, baseline + safe);
            }

            return ListTile(
              dense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8),
              title: Text(
                (cartItem['name'] ?? '').toString(),
                style: theme.textTheme.bodyMedium,
              ),
              subtitle: Text(
                'New x$delta',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              trailing: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      onPressed: delta <= 0 ? null : () => setDelta(delta - 1),
                      icon: const Icon(Icons.remove_circle_outline),
                      color: theme.colorScheme.primary,
                    ),
                    Text(
                      delta.toString(),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    IconButton(
                      onPressed: () => setDelta(delta + 1),
                      icon: const Icon(Icons.add_circle_outline),
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      '₱${deltaSubtotal.toStringAsFixed(2)}',
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      onPressed: delta <= 0 ? null : () => setDelta(0),
                      icon: Icon(
                        Icons.delete_outline,
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ],
                ),
              ),
            );
        }
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final orderDisabled = cartItems.isEmpty || isLoading || shiftBlocked;

    return Card(
      color: theme.colorScheme.surfaceVariant,
      margin: EdgeInsets.zero,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: theme.colorScheme.outline),
      ),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Cart',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          _formatDateTime(DateTime.now()),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if ((isAddToExistingOrder || isNewOrder) &&
                          orderId.trim().isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 2),
                          child: Text(
                            isNewOrder
                                ? 'New Order #${_shortOrderId(orderId)}'
                                : 'Order #${_shortOrderId(orderId)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: isNewOrder
                                  ? theme.colorScheme.primary
                                  : theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'Clear cart',
                  onPressed: cartItems.isEmpty ? null : onClearCart,
                  icon: Icon(
                    Icons.delete_outline,
                    color: cartItems.isEmpty
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.error,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '₱${totalAmount.toStringAsFixed(2)}',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
          Divider(color: theme.dividerColor, height: 1),
          if (errorMessage != null && errorMessage!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: InlineErrorBanner(
                key: const Key('pos-cart-inline-error'),
                message: errorMessage!,
                onRetry: onDismissError,
                actionLabel: 'Dismiss',
              ),
            ),
          if (showShiftWarning)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: InlineErrorBanner(
                key: const Key('pos-cart-shift-warning'),
                message: StaffShiftGate.notOnDutyOrderMessage,
                severity: ErrorSeverity.warning,
                onSecondaryAction: onGoToProfile,
                secondaryActionLabel: 'Time In',
              ),
            ),
          Expanded(
            child: cartItems.isEmpty
                ? Center(
                    child: Text(
                      'No items in cart',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : (isAddToExistingOrder
                    ? _buildAddToOrderSections(context)
                    : ListView.separated(
                        padding: const EdgeInsets.all(8),
                        itemCount: cartItems.length,
                        separatorBuilder: (_, __) =>
                            Divider(color: theme.dividerColor, height: 1),
                        itemBuilder: (context, index) {
                          final cartItem = cartItems[index];
                          return _CartItemTile(
                            cartItem: cartItem,
                            onQuantityChanged: (quantity) =>
                                onQuantityChanged(index, quantity),
                            onRemove: () => onRemove(index),
                          );
                        },
                      )),
          ),
          if (successMessage != null && successMessage!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.check_circle,
                      size: 20,
                      color: theme.colorScheme.onSecondaryContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        successMessage!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSecondaryContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (showPrinterSetup && onSetupPrinter != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ReceiptPrinterTile(
                    roleLabel: 'Counter printer',
                    printerName:
                        printerAvailability[PrinterRole.counter]?.printerName ??
                            '',
                    connected:
                        printerAvailability[PrinterRole.counter]?.available ??
                            false,
                    connectionType:
                        printerAvailability[PrinterRole.counter]?.isUsb == true
                            ? 'USB'
                            : 'Bluetooth',
                    onSetup:
                        printerAvailability[PrinterRole.counter]?.isUsb == true
                            ? null
                            : () => onSetupPrinter!(PrinterRole.counter),
                  ),
                  if (showKitchenPrinterSetup) ...[
                    const Divider(height: 1),
                    ReceiptPrinterTile(
                      roleLabel: 'Kitchen printer',
                      printerName: printerAvailability[PrinterRole.kitchen]
                              ?.printerName ??
                          '',
                      connected:
                          printerAvailability[PrinterRole.kitchen]?.available ??
                              false,
                      connectionType:
                          printerAvailability[PrinterRole.kitchen]?.isUsb ==
                                  true
                              ? 'USB'
                              : 'Bluetooth',
                      onSetup:
                          printerAvailability[PrinterRole.kitchen]?.isUsb ==
                                  true
                              ? null
                              : () => onSetupPrinter!(PrinterRole.kitchen),
                    ),
                  ],
                ],
              ),
            ),
          if (showPrinterUnavailableHint &&
              !(printerAvailability[printerHintRole]?.available ?? false))
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
              child: ReceiptPrinterHint(
                message: printerAvailability[printerHintRole]?.message ??
                    'Printer is unavailable.',
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: SizedBox(
              width: double.infinity,
              child: _withShiftBlockedTap(
                ElevatedButton.icon(
                  onPressed: orderDisabled ? null : onCreateOrder,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: theme.colorScheme.primary,
                    foregroundColor: theme.colorScheme.onPrimary,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: isLoading
                      ? SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            color: theme.colorScheme.onPrimary,
                            strokeWidth: 2,
                          ),
                        )
                      : Icon(
                          isAddToExistingOrder
                              ? Icons.playlist_add
                              : Icons.add_shopping_cart,
                          size: 20,
                          color: theme.colorScheme.onPrimary,
                        ),
                  label: Text(
                    actionLabel,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

enum _CartSectionRowType { header, note, existing, delta }

class _CartSectionRow {
  const _CartSectionRow._(this.type, this.label, this.index);

  const _CartSectionRow.header(String label)
      : this._(_CartSectionRowType.header, label, -1);

  const _CartSectionRow.note(String label)
      : this._(_CartSectionRowType.note, label, -1);

  const _CartSectionRow.existing(int index)
      : this._(_CartSectionRowType.existing, '', index);

  const _CartSectionRow.delta(int index)
      : this._(_CartSectionRowType.delta, '', index);

  final _CartSectionRowType type;
  final String label;
  final int index;
}

class _MenuItemCard extends StatelessWidget {
  final Map<String, dynamic> item;
  final int quantityInCart;
  final VoidCallback onIncrement;
  final VoidCallback onDecrement;

  const _MenuItemCard({
    Key? key,
    required this.item,
    required this.quantityInCart,
    required this.onIncrement,
    required this.onDecrement,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final isShortHeight = MediaQuery.of(context).size.height < 420;
    final inventoryItemId = (item['inventoryItemId'] ?? '').toString().trim();
    final recipeId = (item['recipeId'] ?? '').toString().trim();
    final isLinked = inventoryItemId.isNotEmpty || recipeId.isNotEmpty;
    final servingsRaw = item['availableServings'];
    final servings = servingsRaw is num
        ? servingsRaw.toInt()
        : int.tryParse((servingsRaw ?? '').toString()) ?? 0;
    final manualAvailability = item['isAvailable'];
    final manualOn = manualAvailability is bool ? manualAvailability : true;
    final rawIssues = item['stockIssues'];
    final hasStockIssues = rawIssues is List && rawIssues.isNotEmpty;
    final unavailabilityReason = menuUnavailabilityReason(item);
    final stockOut = isLinked && (servings <= 0 || hasStockIssues);
    final isAvailable = manualOn && !stockOut;
    final canAdd = isAvailable;
    final statusText =
        unavailabilityReason.isEmpty ? 'Available' : unavailabilityReason;

    final priceRaw = item['price'] ?? 0;
    final price = priceRaw is num
        ? priceRaw.toDouble()
        : double.tryParse(priceRaw.toString()) ?? 0.0;
    final fullName = (item['name'] ?? '').toString();
    final initials = menuItemInitials(fullName);
    final theme = Theme.of(context);

    return Card(
      elevation: 0,
      color: isAvailable
          ? theme.colorScheme.surfaceVariant
          : theme.colorScheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: EdgeInsets.all(isShortHeight ? 8 : 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: AspectRatio(
                aspectRatio: 0.92,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    width: double.infinity,
                    color: theme.colorScheme.surface,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Container(
                          color: theme.colorScheme.surfaceVariant,
                          alignment: Alignment.center,
                          child: Text(
                            initials,
                            style: theme.textTheme.displaySmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                        ),
                        Container(
                          decoration: BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                Colors.black.withValues(alpha: 0.0),
                                AppTheme.sageNavy.withValues(alpha: 0.72),
                              ],
                              begin: Alignment.topCenter,
                              end: Alignment.bottomCenter,
                            ),
                          ),
                        ),
                        Positioned(
                          top: 8,
                          right: 12,
                          child: Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Container(
                              width: 10,
                              height: 10,
                              decoration: BoxDecoration(
                                color: isAvailable
                                    ? theme.colorScheme.secondary
                                    : theme.colorScheme.error,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          child: Container(
                            height: isShortHeight ? 60 : 72,
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  AppTheme.sageNavy.withValues(alpha: 0.72),
                                  Colors.black.withValues(alpha: 0.94),
                                ],
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                              ),
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: fullName,
                                    child: Text(
                                      fullName,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style:
                                          theme.textTheme.bodyLarge?.copyWith(
                                                color: Colors.white,
                                                fontWeight: FontWeight.w800,
                                              ) ??
                                              const TextStyle(
                                                color: Colors.white,
                                                fontSize: 14,
                                                fontWeight: FontWeight.w800,
                                              ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  '₱${price.toStringAsFixed(2)}',
                                  style: theme.textTheme.bodyLarge?.copyWith(
                                    color: AppTheme.sageCyan,
                                    fontWeight: FontWeight.w900,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(height: isShortHeight ? 8 : 10),
            SizedBox(
              width: double.infinity,
              child: quantityInCart > 0
                  ? Container(
                      height: isShortHeight ? 28 : 30,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surface,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: theme.colorScheme.outline),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            onPressed: onDecrement,
                            icon: const Icon(Icons.remove),
                          ),
                          Text(
                            quantityInCart.toString(),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            padding: EdgeInsets.zero,
                            onPressed: canAdd ? onIncrement : null,
                            icon: const Icon(Icons.add),
                          ),
                        ],
                      ),
                    )
                  : isAvailable
                      ? SizedBox(
                          height: isShortHeight ? 28 : 30,
                          child: FilledButton(
                            onPressed: canAdd ? onIncrement : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.primary,
                              foregroundColor: theme.colorScheme.onPrimary,
                              minimumSize: Size.zero,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 10),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              visualDensity: VisualDensity.compact,
                            ),
                            child: const Text(
                              'Add to cart',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        )
                      : Container(
                          height: isShortHeight ? 28 : 30,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.16),
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Tooltip(
                            message: statusText,
                            child: Text(
                              statusText,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                        ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CartItemTile extends StatelessWidget {
  final Map<String, dynamic> cartItem;
  final Function(int) onQuantityChanged;
  final VoidCallback onRemove;

  const _CartItemTile({
    Key? key,
    required this.cartItem,
    required this.onQuantityChanged,
    required this.onRemove,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final qty = (cartItem['quantity'] as int?) ??
        int.tryParse((cartItem['quantity'] ?? '').toString()) ??
        1;
    final price = (cartItem['price'] is num)
        ? (cartItem['price'] as num).toDouble()
        : double.tryParse((cartItem['price'] ?? '').toString()) ?? 0.0;
    final subtotal = (cartItem['subtotal'] is num)
        ? (cartItem['subtotal'] as num).toDouble()
        : double.tryParse((cartItem['subtotal'] ?? '').toString()) ??
            (qty * price);

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      title: Text(
        cartItem['name'] ?? '',
        style: theme.textTheme.bodyMedium,
      ),
      subtitle: Text(
        '₱${subtotal.toStringAsFixed(2)}',
        style: theme.textTheme.bodySmall?.copyWith(
          fontWeight: FontWeight.bold,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: qty <= 1 ? null : () => onQuantityChanged(qty - 1),
              color: theme.colorScheme.primary,
            ),
            SizedBox(
              width: 28,
              child: Text(
                qty.toString(),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.add_circle_outline),
              onPressed: () => onQuantityChanged(qty + 1),
              color: theme.colorScheme.primary,
            ),
            IconButton(
              icon: Icon(Icons.delete, color: theme.colorScheme.error),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }
}
