import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../models/inventory_item.dart';
import '../../../../services/firebase_service.dart';
import '../../../../theme.dart';
import '../../../../widgets/dashboard/empty_state.dart';
import '../../../../widgets/dashboard/kpi_card.dart';
import '../../../../features/finance/data/report_period.dart';
import '../../../../widgets/period/period_navigator.dart';
import '../../../../widgets/responsive_search_field.dart';
import '../../data/models/stock_movement.dart';
import '../../domain/services/unit_conversion.dart';

String movementTypeLabel(StockMovementType type) {
  switch (type) {
    case StockMovementType.purchase:
      return 'Purchase';
    case StockMovementType.adjustIncrease:
      return 'Adjustment (+)';
    case StockMovementType.adjustDecrease:
      return 'Adjustment (-)';
    case StockMovementType.saleConsumption:
      return 'Sale Consumption';
    case StockMovementType.writeOff:
      return 'Write-off';
    case StockMovementType.damaged:
      return 'Damaged/Waste';
    case StockMovementType.countCorrection:
      return 'Count Correction';
  }
}

/// Full, filterable audit trail of every stock movement (purchases,
/// adjustments, sale consumption, write-offs). Movements are grouped by day
/// with a daily net total, and a KPI strip summarises the filtered window.
class MovementsScreen extends StatefulWidget {
  final List<StockMovement> movements;
  final List<InventoryItem> items;
  final bool showAppBar;

  const MovementsScreen({
    Key? key,
    required this.movements,
    this.items = const [],
    this.showAppBar = true,
  }) : super(key: key);

  @override
  State<MovementsScreen> createState() => _MovementsScreenState();
}

class _MovementsScreenState extends State<MovementsScreen> {
  final TextEditingController _search = TextEditingController();
  String _typeFilter = 'all';
  String? _itemFilter;
  ReportPeriodSelection _selection = ReportPeriodSelection(
    month: ReportPeriod.month(DateTime.now()),
  );
  final Map<String, String?> _actorNameCache = {};
  String? _selfUid;
  String? _selfEmail;
  String? _selfName;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _initActorLabels();
  }

  Future<void> _initActorLabels() async {
    final user = FirebaseService.getCurrentUser();
    _selfUid = user?.uid;
    _selfEmail = user?.email?.trim().toLowerCase();
    final authName = (user?.displayName ?? '').trim();
    if (authName.isNotEmpty) _selfName = authName;
    final uid = _selfUid;
    if (uid != null && uid.isNotEmpty) {
      try {
        final profile = await FirebaseService.getUserProfile(uid);
        final name = _displayNameFromProfile(profile);
        if (mounted && name.isNotEmpty) {
          setState(() => _selfName = name);
        } else if (name.isNotEmpty) {
          _selfName = name;
        }
      } catch (_) {}
    }
    await _resolveActorNames();
  }

  @override
  void didUpdateWidget(covariant MovementsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.movements != widget.movements) {
      _resolveActorNames();
    }
  }

  bool _looksLikeUid(String value) {
    final v = value.trim();
    if (v.length < 20 || v.length > 40) return false;
    return RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(v) && !v.contains(' ');
  }

  String _displayNameFromProfile(Map<String, dynamic>? profile) {
    if (profile == null) return '';
    final direct =
        (profile['displayName'] ?? profile['name'] ?? '').toString().trim();
    if (direct.isNotEmpty) return direct;
    final first = (profile['firstName'] ?? '').toString().trim();
    final last = (profile['lastName'] ?? '').toString().trim();
    return [first, last].where((p) => p.isNotEmpty).join(' ').trim();
  }

  Future<void> _resolveActorNames() async {
    final ids = widget.movements
        .map((m) => (m.performedBy ?? '').trim())
        .where((id) =>
            id.isNotEmpty && _looksLikeUid(id) && !_actorNameCache.containsKey(id))
        .toSet();
    if (ids.isEmpty) return;
    final updates = <String, String?>{};
    await Future.wait(ids.map((id) async {
      try {
        final profile = await FirebaseService.getUserProfile(id);
        final name = _displayNameFromProfile(profile);
        updates[id] = name.isEmpty ? id : name;
      } catch (_) {
        updates[id] = id;
      }
    }));
    if (!mounted) return;
    setState(() {
      _actorNameCache.addAll(updates);
    });
  }

  String? _actorLabel(String? performedBy) {
    final raw = (performedBy ?? '').trim();
    if (raw.isEmpty) return null;
    if (_selfUid != null && raw == _selfUid) {
      return (_selfName != null && _selfName!.trim().isNotEmpty)
          ? _selfName!
          : raw;
    }
    if (_selfEmail != null &&
        raw.toLowerCase() == _selfEmail &&
        (_selfName ?? '').trim().isNotEmpty) {
      return _selfName!;
    }
    if (_looksLikeUid(raw)) return _actorNameCache[raw] ?? raw;
    return raw;
  }

  String _itemName(String itemId) {
    for (final i in widget.items) {
      if (i.id == itemId) return i.name;
    }
    return itemId.isEmpty ? 'Item' : itemId;
  }

  bool _isIncrease(StockMovementType type) {
    return type == StockMovementType.purchase ||
        type == StockMovementType.adjustIncrease ||
        type == StockMovementType.countCorrection;
  }

  Color _typeColor(StockMovementType type) {
    switch (type) {
      case StockMovementType.purchase:
        return AppTheme.sageAccent;
      case StockMovementType.adjustIncrease:
      case StockMovementType.countCorrection:
        return AppTheme.sageSuccess;
      case StockMovementType.adjustDecrease:
      case StockMovementType.writeOff:
      case StockMovementType.damaged:
      case StockMovementType.saleConsumption:
        return AppTheme.error;
    }
  }

  IconData _typeIcon(StockMovementType type) {
    switch (type) {
      case StockMovementType.purchase:
        return Icons.shopping_cart_outlined;
      case StockMovementType.adjustIncrease:
        return Icons.add_circle_outline;
      case StockMovementType.adjustDecrease:
        return Icons.remove_circle_outline;
      case StockMovementType.saleConsumption:
        return Icons.point_of_sale_outlined;
      case StockMovementType.writeOff:
        return Icons.delete_outline;
      case StockMovementType.damaged:
        return Icons.warning_amber_outlined;
      case StockMovementType.countCorrection:
        return Icons.rule_outlined;
    }
  }

  String _money(double v) =>
      NumberFormat.currency(symbol: '₱', decimalDigits: 2).format(v);

  String _qty(double v) => UnitConversion.formatNumber(v);

  List<StockMovement> get _filtered {
    final q = _search.text.trim().toLowerCase();
    var list = widget.movements.where((m) {
      if (_typeFilter == 'increase' && !_isIncrease(m.type)) return false;
      if (_typeFilter == 'decrease' && _isIncrease(m.type)) return false;
      if (_typeFilter == 'purchase' && m.type != StockMovementType.purchase) {
        return false;
      }
      if (_typeFilter == 'adjust' &&
          m.type != StockMovementType.adjustIncrease &&
          m.type != StockMovementType.adjustDecrease) {
        return false;
      }
      if (_itemFilter != null && m.itemId != _itemFilter) return false;
      if (!ReportPeriod.contains(_selection.range(), m.timestamp)) {
        return false;
      }
      if (q.isNotEmpty) {
        final name = _itemName(m.itemId).toLowerCase();
        final ref = (m.referenceId ?? '').toLowerCase();
        final notes = (m.notes ?? '').toLowerCase();
        final reason = (m.reasonCode ?? '').toLowerCase();
        if (!name.contains(q) &&
            !ref.contains(q) &&
            !notes.contains(q) &&
            !reason.contains(q) &&
            !movementTypeLabel(m.type).toLowerCase().contains(q)) {
          return false;
        }
      }
      return true;
    }).toList();

    list.sort((a, b) => b.timestamp.compareTo(a.timestamp));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = _filtered;

    final unitsIn = filtered
        .where((m) => m.changeBase > 0)
        .fold<double>(0, (s, m) => s + m.changeBase);
    final unitsOut = filtered
        .where((m) => m.changeBase < 0)
        .fold<double>(0, (s, m) => s + m.changeBase.abs());
    final spend = filtered
        .where((m) => m.type == StockMovementType.purchase)
        .fold<double>(0, (s, m) => s + (m.changeBase * m.unitCostAtEvent));

    // Group the filtered movements by calendar day (most recent first).
    final groups = <DateTime, List<StockMovement>>{};
    for (final m in filtered) {
      final day =
          DateTime(m.timestamp.year, m.timestamp.month, m.timestamp.day);
      groups.putIfAbsent(day, () => []).add(m);
    }
    final days = groups.keys.toList()..sort((a, b) => b.compareTo(a));

    return Scaffold(
      appBar: widget.showAppBar
          ? AppBar(title: const Text('Movement History'))
          : null,
      body: Column(
        children: [
          _buildHeader(
              context, theme, filtered.length, unitsIn, unitsOut, spend),
          const Divider(height: 1),
          Expanded(
            child: filtered.isEmpty
                ? const Padding(
                    padding: EdgeInsets.all(16),
                    child: EmptyState(
                      icon: Icons.history,
                      title: 'No movement history',
                      subtitle:
                          'Stock movements from purchases, adjustments, and sales appear here as inventory changes.',
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                    itemCount: days.length,
                    itemBuilder: (context, i) {
                      final day = days[i];
                      final rows = groups[day]!;
                      final net =
                          rows.fold<double>(0, (s, m) => s + m.changeBase);
                      return _DayGroup(
                        day: day,
                        netChange: net,
                        count: rows.length,
                        children: rows
                            .map((m) => _MovementCard(
                                  movement: m,
                                  itemName: _itemName(m.itemId),
                                  actorLabel: _actorLabel(m.performedBy),
                                  isIncrease: _isIncrease(m.type),
                                  color: _typeColor(m.type),
                                  icon: _typeIcon(m.type),
                                  qty: _qty,
                                  money: _money,
                                ))
                            .toList(),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(
    BuildContext context,
    ThemeData theme,
    int count,
    double unitsIn,
    double unitsOut,
    double spend,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: KpiCard(
                  title: 'Movements',
                  value: '$count',
                  icon: Icons.swap_vert,
                  color: theme.colorScheme.primary,
                  description:
                      'Number of stock movement records in the current filter/range.',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KpiCard(
                  title: 'Units In',
                  value: _qty(unitsIn),
                  icon: Icons.arrow_upward,
                  color: AppTheme.sageSuccess,
                  description:
                      'Quantity added by inbound movements (e.g., purchases/adjustments in) in the current view.',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KpiCard(
                  title: 'Units Out',
                  value: _qty(unitsOut),
                  icon: Icons.arrow_downward,
                  color: AppTheme.error,
                  description:
                      'Quantity removed by outbound movements (e.g., sale consumption, damage, write-off) in the current view.',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: KpiCard(
                  title: 'Purchase Spend',
                  value: _money(spend),
                  icon: Icons.payments_outlined,
                  color: Colors.deepPurpleAccent,
                  description:
                      'Total cost impact from purchase/inbound costed movements in the current view.',
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          ResponsiveSearchField(
            tooltip: 'Search movements',
            fieldBuilder: (context, {required bool autofocus}) => TextField(
              autofocus: autofocus,
              controller: _search,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Search by item, reference, notes...',
                prefixIcon: Icon(Icons.search),
                isDense: true,
              ),
            ),
          ),
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _typeChip('All', 'all'),
                _typeChip('Increases', 'increase'),
                _typeChip('Decreases', 'decrease'),
                _typeChip('Purchases', 'purchase'),
                _typeChip('Adjustments', 'adjust'),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              PeriodNavigator(
                selection: _selection,
                onChanged: (selection) =>
                    setState(() => _selection = selection),
              ),
              _itemDropdown(context),
            ],
          ),
        ],
      ),
    );
  }

  Widget _typeChip(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        label: Text(label),
        selected: _typeFilter == value,
        onSelected: (_) => setState(() => _typeFilter = value),
      ),
    );
  }

  Widget _itemDropdown(BuildContext context) {
    final items = widget.items;
    if (items.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      width: 220,
      child: DropdownButtonFormField<String?>(
        initialValue: _itemFilter,
        isExpanded: true,
        decoration: const InputDecoration(
          isDense: true,
          prefixIcon: Icon(Icons.inventory_2_outlined),
          border: OutlineInputBorder(),
        ),
        hint: const Text('All items'),
        items: [
          const DropdownMenuItem(value: null, child: Text('All items')),
          ...items.map(
            (i) => DropdownMenuItem(value: i.id, child: Text(i.name)),
          ),
        ],
        onChanged: (v) => setState(() => _itemFilter = v),
      ),
    );
  }
}

class _DayGroup extends StatelessWidget {
  const _DayGroup({
    required this.day,
    required this.netChange,
    required this.count,
    required this.children,
  });

  final DateTime day;
  final double netChange;
  final int count;
  final List<Widget> children;

  String _dayLabel(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    if (day == today) return 'Today';
    if (day == yesterday) return 'Yesterday';
    return DateFormat('EEEE, MMM d, yyyy').format(day);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final netPositive = netChange >= 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _dayLabel(context),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
              Text(
                '$count',
                style: TextStyle(
                  fontSize: 12,
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: (netPositive ? AppTheme.sageSuccess : AppTheme.error)
                      .withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                          '${netPositive ? '+' : ''}${UnitConversion.formatNumber(netChange)} net',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: netPositive ? AppTheme.sageSuccess : AppTheme.error,
                  ),
                ),
              ),
            ],
          ),
        ),
        ...children,
      ],
    );
  }
}

class _MovementCard extends StatelessWidget {
  const _MovementCard({
    required this.movement,
    required this.itemName,
    required this.actorLabel,
    required this.isIncrease,
    required this.color,
    required this.icon,
    required this.qty,
    required this.money,
  });

  final StockMovement movement;
  final String itemName;
  final String? actorLabel;
  final bool isIncrease;
  final Color color;
  final IconData icon;
  final String Function(double) qty;
  final String Function(double) money;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final m = movement;
    final hasCost = m.totalCostImpact.abs() > 0 ||
        (m.unitCostAtEvent > 0 && m.type == StockMovementType.purchase);
    final costValue = m.type == StockMovementType.purchase
        ? m.changeBase * m.unitCostAtEvent
        : m.totalCostImpact;

    final actor = (actorLabel != null && actorLabel!.trim().isNotEmpty)
        ? actorLabel!.trim()
        : 'Unknown user';
    final ref = (m.referenceId != null && m.referenceId!.trim().isNotEmpty)
        ? m.referenceId!.trim()
        : (m.id.trim().isNotEmpty ? m.id.trim() : 'N/A');
    final meta = 'by $actor | ref $ref';

    final note = (m.notes != null && m.notes!.trim().isNotEmpty)
        ? m.notes!.trim()
        : (m.reasonCode != null && m.reasonCode!.trim().isNotEmpty
            ? m.reasonCode!.trim()
            : null);

    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 8),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 18, color: color),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          itemName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          movementTypeLabel(m.type),
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: color,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      Text(
                        DateFormat('h:mm a').format(m.timestamp),
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${qty(m.qtyBeforeBase)} → ${qty(m.qtyAfterBase)}',
                        style: TextStyle(
                          fontSize: 12,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
                      ),
                    ),
                  ],
                  if (note != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      note,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        fontStyle: FontStyle.italic,
                        color: scheme.onSurfaceVariant.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${isIncrease ? '+' : '-'}${qty(m.changeBase.abs())}',
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                    color: color,
                  ),
                ),
                if (hasCost) ...[
                  const SizedBox(height: 2),
                  Text(
                    money(costValue.abs()),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
