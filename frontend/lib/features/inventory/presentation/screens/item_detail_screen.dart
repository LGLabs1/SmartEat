import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../data/models/stock_adjustment.dart';
import '../../data/models/stock_movement.dart';
import '../../../../../models/inventory_item.dart';
import '../../domain/services/unit_conversion.dart';
import '../../../../../services/api_service.dart';
import '../../../../../theme.dart';
import '../../../../../widgets/dashboard/empty_state.dart';
import '../../../../../widgets/dashboard/kpi_card.dart';
import '../../../../../widgets/sage_header_button.dart';
import '../../../../../widgets/skeleton_loaders.dart';
import '../../../../../widgets/smart_eat_header.dart';
import '../widgets/add_item_dialog.dart';
import '../widgets/adjustment_dialog.dart';

class ItemDetailScreen extends StatefulWidget {
  final InventoryItem item;
  final ValueChanged<InventoryItem>? onItemUpdated;
  final ValueChanged<String>? onItemDeleted;
  final Future<void> Function(StockAdjustment adjustment)? onAdjustStock;
  final String? performedBy;

  const ItemDetailScreen({
    Key? key,
    required this.item,
    this.onItemUpdated,
    this.onItemDeleted,
    this.onAdjustStock,
    this.performedBy,
  }) : super(key: key);

  @override
  State<ItemDetailScreen> createState() => _ItemDetailScreenState();
}

class _ItemDetailScreenState extends State<ItemDetailScreen> {
  late InventoryItem _item;
  bool _loadingUsage = true;
  bool _loadingDetails = true;
  bool _hasLoadedUsage = false;
  bool _hasLoadedDetails = false;
  Map<String, dynamic>? _ingredientUsage;
  List<StockMovement> _movements = const [];

  @override
  void initState() {
    super.initState();
    _item = widget.item;
    _loadUsage();
    _loadDetails();
  }

  Future<void> _loadDetails() async {
    final itemId = _item.id;
    try {
      final results = await Future.wait([
        ApiService.getInventoryItems(),
        ApiService.getStockMovements(),
      ]);
      final rawItems = results.first['data'];
      final rawMovements = results.last['data'];
      InventoryItem? freshItem;
      if (rawItems is List) {
        for (final raw in rawItems) {
          if (raw is Map<String, dynamic> &&
              (raw['id'] ?? '').toString() == itemId) {
            freshItem = InventoryItem.fromJson(raw);
            break;
          }
        }
      }
      final movements = <StockMovement>[];
      if (rawMovements is List) {
        for (final raw in rawMovements) {
          if (raw is! Map<String, dynamic>) continue;
          if ((raw['itemId'] ?? '').toString() != itemId) continue;
          movements.add(StockMovement.fromJson(raw));
        }
      }
      movements.sort((a, b) => b.timestamp.compareTo(a.timestamp));
      if (!mounted) return;
      setState(() {
        if (freshItem != null) _item = freshItem;
        _movements = movements;
        _loadingDetails = false;
        _hasLoadedDetails = true;
      });
      if (freshItem != null) widget.onItemUpdated?.call(freshItem);
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingDetails = false;
          _hasLoadedDetails = true;
        });
      }
    }
  }

  Future<void> _openEdit() async {
    var wasDeleted = false;
    final updated = await showDialog<InventoryItem>(
      context: context,
      builder: (_) => AddItemDialog(
        initialItem: _item,
        performedBy: widget.performedBy,
        onItemDeleted: () => wasDeleted = true,
        onAdjustStock: (adjustment) async {
          await widget.onAdjustStock?.call(adjustment);
          await _loadDetails();
          return _item;
        },
      ),
    );
    if (!mounted) return;
    if (wasDeleted) {
      widget.onItemDeleted?.call(_item.id);
      Navigator.of(context).pop();
      return;
    }
    if (updated == null) return;
    setState(() => _item = updated);
    widget.onItemUpdated?.call(updated);
    await _loadDetails();
  }

  Future<void> _openAdjust() async {
    final adjustment = await showDialog<StockAdjustment>(
      context: context,
      builder: (_) => AdjustmentDialog(
        items: [_item],
        initialItem: _item,
        performedBy: widget.performedBy,
      ),
    );
    if (adjustment == null) return;
    await widget.onAdjustStock?.call(adjustment);
    if (!mounted) return;
    await _loadDetails();
  }

  Future<void> _loadUsage() async {
    try {
      final res = await ApiService.getIngredientUsageByMenuItem(days: 30);
      final data = res['data'] as Map<String, dynamic>? ?? const {};
      final ingredients =
          List<Map<String, dynamic>>.from(data['ingredients'] ?? const []);
      final match = ingredients.cast<Map<String, dynamic>?>().firstWhere(
            (i) =>
                (i?['inventoryItemId'] ?? '').toString() == _item.id ||
                (i?['name'] ?? '').toString().trim().toLowerCase() ==
                    _item.name.trim().toLowerCase(),
            orElse: () => null,
          );
      if (!mounted) return;
      setState(() {
        _ingredientUsage = match;
        _loadingUsage = false;
        _hasLoadedUsage = true;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingUsage = false;
          _hasLoadedUsage = true;
        });
      }
    }
  }

  String _formatCurrency(double amount) {
    return NumberFormat.currency(symbol: '₱', decimalDigits: 2).format(amount);
  }

  String _movementLabel(StockMovementType type) {
    switch (type) {
      case StockMovementType.purchase:
        return 'Purchase';
      case StockMovementType.adjustIncrease:
        return 'Adjustment +';
      case StockMovementType.adjustDecrease:
        return 'Adjustment -';
      case StockMovementType.saleConsumption:
        return 'Order usage';
      case StockMovementType.writeOff:
        return 'Write-off';
      case StockMovementType.damaged:
        return 'Damaged';
      case StockMovementType.countCorrection:
        return 'Count correction';
    }
  }

  Widget _sectionLabel(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
            ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final theme = Theme.of(context);
    final isLowStock = item.isLowStock;
    final isOutOfStock = item.currentStock <= 0;

    final statusChip = isOutOfStock
        ? Chip(
            label: const Text('Out of Stock'),
            backgroundColor: theme.colorScheme.error.withValues(alpha: 0.1),
            labelStyle: TextStyle(color: theme.colorScheme.error, fontSize: 11),
            visualDensity: VisualDensity.compact,
          )
        : isLowStock
            ? Chip(
                label: const Text('Low Stock'),
                backgroundColor: AppTheme.warning.withValues(alpha: 0.1),
                labelStyle:
                    const TextStyle(color: AppTheme.warning, fontSize: 11),
                visualDensity: VisualDensity.compact,
              )
            : Chip(
                label: const Text('In Stock'),
                backgroundColor: AppTheme.sageSuccess.withValues(alpha: 0.1),
                labelStyle:
                    const TextStyle(color: AppTheme.sageSuccess, fontSize: 11),
                visualDensity: VisualDensity.compact,
              );

    return Theme(
      data: AppTheme.dashboardTheme,
      child: Scaffold(
        backgroundColor: AppTheme.sageNavy,
        appBar: SmartEatHeader(
          titleText: item.name,
          showBackButton: true,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(item.name),
              Text(
                item.category,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.normal,
                  color: Colors.white.withValues(alpha: 0.7),
                ),
              ),
            ],
          ),
          actions: [
            const SageHeaderButton(),
            IconButton(
              icon: const Icon(Icons.tune),
              tooltip: 'Adjust Stock',
              onPressed: _openAdjust,
            ),
            IconButton(
              icon: const Icon(Icons.edit_outlined),
              tooltip: 'Edit Item',
              onPressed: _openEdit,
            ),
          ],
        ),
        body: !_hasLoadedDetails || !_hasLoadedUsage
            ? const SkeletonItemDetail()
            : LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 760;
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Card(
                          elevation: 3,
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              gradient: LinearGradient(
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                                colors: [
                                  theme.colorScheme.primary
                                      .withValues(alpha: 0.06),
                                  isOutOfStock
                                      ? theme.colorScheme.error
                                          .withValues(alpha: 0.08)
                                      : isLowStock
                                          ? AppTheme.warning
                                              .withValues(alpha: 0.08)
                                          : AppTheme.sageSuccess
                                              .withValues(alpha: 0.06),
                                ],
                              ),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      CircleAvatar(
                                        radius: 20,
                                        backgroundColor: isOutOfStock
                                            ? theme.colorScheme.error
                                                .withValues(alpha: 0.15)
                                            : isLowStock
                                                ? AppTheme.warning
                                                    .withValues(alpha: 0.15)
                                                : theme.colorScheme.primary
                                                    .withValues(alpha: 0.15),
                                        child: Icon(Icons.inventory_2_outlined,
                                            color: isOutOfStock
                                                ? theme.colorScheme.error
                                                : isLowStock
                                                    ? AppTheme.warning
                                                    : theme.colorScheme.primary,
                                            size: 20),
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Wrap(
                                              spacing: 6,
                                              runSpacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                Text(
                                                  item.name,
                                                  style: theme
                                                      .textTheme.titleMedium
                                                      ?.copyWith(
                                                          fontWeight:
                                                              FontWeight.bold),
                                                ),
                                                statusChip,
                                                if (item.sku != null &&
                                                    item.sku!.isNotEmpty)
                                                  Chip(
                                                    label: Text(
                                                        'SKU: ${item.sku}'),
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                  ),
                                                if (item.brand != null &&
                                                    item.brand!.isNotEmpty)
                                                  Chip(
                                                    label: Text(
                                                        'Brand: ${item.brand}'),
                                                    visualDensity:
                                                        VisualDensity.compact,
                                                  ),
                                              ],
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              item.category,
                                              style: theme.textTheme.bodySmall
                                                  ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                            if (item.description != null &&
                                                item.description!
                                                    .isNotEmpty) ...[
                                              const SizedBox(height: 4),
                                              Text(
                                                item.description!,
                                                style:
                                                    theme.textTheme.bodySmall,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (item.maxStock > 0) ...[
                                    const SizedBox(height: 10),
                                    Row(
                                      children: [
                                        Expanded(
                                          child: ClipRRect(
                                            borderRadius:
                                                BorderRadius.circular(6),
                                            child: LinearProgressIndicator(
                                              value: (item.currentStock /
                                                      item.maxStock)
                                                  .clamp(0.0, 1.0),
                                              minHeight: 8,
                                              backgroundColor: theme.colorScheme
                                                  .surfaceContainerHighest,
                                              color: isOutOfStock
                                                  ? theme.colorScheme.error
                                                  : isLowStock
                                                      ? AppTheme.warning
                                                      : AppTheme.sageSuccess,
                                            ),
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          '${(item.currentStock / item.maxStock * 100).clamp(0.0, 999).toStringAsFixed(0)}%',
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.bold,
                                            color: isOutOfStock
                                                ? theme.colorScheme.error
                                                : isLowStock
                                                    ? AppTheme.warning
                                                    : AppTheme.sageSuccess,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                        ),
                        _sectionLabel(context, 'STOCK LEVELS'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            SizedBox(
                              width: isWide
                                  ? 180
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Current Stock',
                                value:
                                    '${UnitConversion.formatNumber(item.currentStock)} ${item.effectiveBaseUnit}',
                                color: isOutOfStock
                                    ? theme.colorScheme.error
                                    : isLowStock
                                        ? AppTheme.warning
                                        : AppTheme.sageSuccess,
                                icon: Icons.layers_outlined,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 240
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Min / Reorder / Max',
                                value:
                                    '${UnitConversion.formatNumber(item.minStock)} / ${UnitConversion.formatNumber(item.reorderPoint)} / ${UnitConversion.formatNumber(item.maxStock)}',
                                icon: Icons.trending_down_outlined,
                                color: AppTheme.sageAccent,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 180
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Safety / Lead Time',
                                value:
                                    '${UnitConversion.formatNumber(item.safetyStock)} / ${item.leadTimeDays}d',
                                icon: Icons.security_outlined,
                                color: Colors.deepPurpleAccent,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 160
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Consumption',
                                value: item.consumptionMode ==
                                        ConsumptionMode.recipePending
                                    ? 'Recipe-pending'
                                    : 'Direct',
                                icon: Icons.sync_alt_outlined,
                                color: item.consumptionMode ==
                                        ConsumptionMode.recipePending
                                    ? AppTheme.warning
                                    : AppTheme.sageCyan,
                              ),
                            ),
                          ],
                        ),
                        _sectionLabel(context, 'COST & PRICING'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            SizedBox(
                              width: isWide
                                  ? 160
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Unit Cost',
                                value: _formatCurrency(item.unitCost),
                                icon: Icons.payments_outlined,
                                color: AppTheme.sageSuccess,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 160
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Selling Price',
                                value: _formatCurrency(item.sellingPrice),
                                icon: Icons.sell_outlined,
                                color: AppTheme.warning,
                              ),
                            ),
                            SizedBox(
                              width: isWide ? 240 : constraints.maxWidth,
                              child: KpiCard(
                                title: 'Last / Avg Cost',
                                value:
                                    '${_formatCurrency(item.lastPurchaseCost)} / ${_formatCurrency(item.avgCost)}',
                                icon: Icons.calculate_outlined,
                                color: AppTheme.sageAccent,
                              ),
                            ),
                          ],
                        ),
                        _sectionLabel(context, 'SUPPLIER & UNITS'),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (item.purchaseUnit != null &&
                                item.purchaseUnit!.isNotEmpty)
                              SizedBox(
                                width: isWide
                                    ? 150
                                    : (constraints.maxWidth - 16) / 2,
                                child: KpiCard(
                                  title: 'Purchase Unit',
                                  value: item.purchaseUnit!,
                                  icon: Icons.shopping_cart_outlined,
                                  color: AppTheme.sageCyan,
                                ),
                              ),
                            if (item.saleUnit != null &&
                                item.saleUnit!.isNotEmpty)
                              SizedBox(
                                width: isWide
                                    ? 140
                                    : (constraints.maxWidth - 16) / 2,
                                child: KpiCard(
                                  title: 'Sale Unit',
                                  value: item.saleUnit!,
                                  icon: Icons.local_offer_outlined,
                                  color: AppTheme.sageAccent,
                                ),
                              ),
                            SizedBox(
                              width: isWide
                                  ? 140
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Conv. Factor',
                                value: item.conversionFactor.toString(),
                                icon: Icons.compare_arrows_outlined,
                                color: AppTheme.sageSuccess,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 140
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Shelf Life',
                                value: item.shelfLifeDays == null
                                    ? 'Not set'
                                    : '${item.shelfLifeDays} days',
                                icon: Icons.event_available_outlined,
                                color: AppTheme.sageCyan,
                              ),
                            ),
                            SizedBox(
                              width: isWide
                                  ? 180
                                  : (constraints.maxWidth - 16) / 2,
                              child: KpiCard(
                                title: 'Added On',
                                value: DateFormat('MMM d, yyyy')
                                    .format(item.createdAt),
                                icon: Icons.calendar_today_outlined,
                                color: AppTheme.sageAccent,
                              ),
                            ),
                            SizedBox(
                              width: isWide ? 220 : constraints.maxWidth,
                              child: KpiCard(
                                title: 'Supplier',
                                value: item.supplier.isNotEmpty
                                    ? item.supplier
                                    : 'N/A',
                                icon: Icons.local_shipping_outlined,
                                color: Colors.deepPurpleAccent,
                              ),
                            ),
                          ],
                        ),
                        if (item.notes != null && item.notes!.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(Icons.note_outlined,
                                      size: 18,
                                      color:
                                          theme.colorScheme.onSurfaceVariant),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text('Notes',
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(
                                                    fontWeight:
                                                        FontWeight.bold)),
                                        const SizedBox(height: 2),
                                        Text(
                                          item.notes!,
                                          style: theme.textTheme.bodySmall,
                                          maxLines: 3,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                        _sectionLabel(context, 'STOCK MOVEMENTS'),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.history_outlined,
                                        size: 18,
                                        color: theme.colorScheme.primary),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        'Recent Stock Movements',
                                        style: theme.textTheme.titleSmall
                                            ?.copyWith(
                                                fontWeight: FontWeight.w700),
                                      ),
                                    ),
                                    if (_loadingDetails)
                                      const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                            strokeWidth: 2),
                                      ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                if (_movements.isEmpty && !_loadingDetails)
                                  const EmptyState(
                                    icon: Icons.history_toggle_off_outlined,
                                    title: 'No movements recorded',
                                    subtitle:
                                        'Purchases, adjustments, and order usage will appear here.',
                                  )
                                else
                                  ..._movements.take(8).map((movement) {
                                    final isIncrease = movement.changeBase > 0;
                                    final accent = isIncrease
                                        ? AppTheme.sageSuccess
                                        : theme.colorScheme.error;
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 5),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Icon(
                                            isIncrease
                                                ? Icons.arrow_upward
                                                : Icons.arrow_downward,
                                            size: 15,
                                            color: accent,
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  _movementLabel(movement.type),
                                                  style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                  ),
                                                ),
                                                Text(
                                                  '${DateFormat('MMM d, yyyy · h:mm a').format(movement.timestamp)}'
                                                  '${movement.referenceId != null && movement.referenceId!.isNotEmpty ? ' · Ref ${movement.referenceId}' : ''}',
                                                  style: theme
                                                      .textTheme.bodySmall
                                                      ?.copyWith(
                                                    color: theme.colorScheme
                                                        .onSurfaceVariant,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                          Text(
                                            '${isIncrease ? '+' : ''}${UnitConversion.formatNumber(movement.changeBase)} ${item.effectiveBaseUnit}',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                              color: accent,
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  }),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Card(
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(Icons.restaurant_menu_outlined,
                                        size: 18,
                                        color: theme.colorScheme.primary),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                          'Recipe / Menu Usage (last 30 days)',
                                          style: theme.textTheme.titleSmall
                                              ?.copyWith(
                                                  fontWeight: FontWeight.w700)),
                                    ),
                                    if (_loadingUsage)
                                      const SizedBox(
                                          width: 14,
                                          height: 14,
                                          child: CircularProgressIndicator(
                                              strokeWidth: 2)),
                                  ],
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Estimated from completed orders + linked recipes. Separate from Actual COGS (stock movements).',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                      color:
                                          theme.colorScheme.onSurfaceVariant),
                                ),
                                const SizedBox(height: 10),
                                if (_ingredientUsage == null && !_loadingUsage)
                                  Text(
                                    item.consumptionMode ==
                                            ConsumptionMode.recipePending
                                        ? 'No usage found yet. Link this item in a recipe and complete menu sales to see usage.'
                                        : 'No recipe/menu usage linked to this inventory item in the last 30 days.',
                                    style: theme.textTheme.bodySmall,
                                  )
                                else if (_ingredientUsage != null) ...[
                                  Wrap(
                                    spacing: 8,
                                    runSpacing: 8,
                                    children: [
                                      _UsageChip(
                                        label: 'Used qty',
                                        value:
                                            '${UnitConversion.formatNumber(((_ingredientUsage!['usedQty'] as num?)?.toDouble() ?? 0))} ${_ingredientUsage!['unit'] ?? item.effectiveBaseUnit}',
                                      ),
                                      _UsageChip(
                                        label: 'Est. cost',
                                        value: _formatCurrency(
                                            (_ingredientUsage!['estimatedCost']
                                                        as num?)
                                                    ?.toDouble() ??
                                                0),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 10),
                                  Text('Used by menu items',
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                              fontWeight: FontWeight.w700)),
                                  const SizedBox(height: 6),
                                  ...(((_ingredientUsage!['menuItems']
                                                  as List?) ??
                                              const [])
                                          .take(8))
                                      .map((m) {
                                    final name = (m['name'] ?? '').toString();
                                    final q =
                                        (m['usedQty'] as num?)?.toDouble() ?? 0;
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 2),
                                      child: Row(
                                        children: [
                                          Expanded(child: Text(name)),
                                          Text(
                                              '${UnitConversion.formatNumber(q)} ${_ingredientUsage!['unit'] ?? ''}',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.w600)),
                                        ],
                                      ),
                                    );
                                  }),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _UsageChip extends StatelessWidget {
  const _UsageChip({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label,
              style: TextStyle(fontSize: 10, color: scheme.onSurfaceVariant)),
          Text(value, style: const TextStyle(fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}
