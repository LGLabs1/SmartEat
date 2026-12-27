import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../../../../../models/inventory_item.dart';
import '../../../../../services/api_service.dart';
import '../../../../../services/receipt_printer_service.dart';
import '../../../../../services/report_pdf_service.dart';
import '../../../../../theme.dart';
import '../../../../../widgets/report_printer_picker.dart';
import '../../../../../features/finance/data/report_period.dart';
import '../../../../../widgets/period/period_navigator.dart';
import '../../../../../widgets/skeleton_loaders.dart';
import '../../data/models/purchase_receipt.dart';
import '../../data/models/stock_movement.dart';
import '../../domain/services/fifo_queue.dart';
import '../../domain/services/unit_conversion.dart';
import '../../domain/usecases/cogs.dart';
import '../../domain/usecases/health_score.dart';
import '../../domain/usecases/inventory_value.dart';
import '../../domain/usecases/reports.dart';
import '../widgets/health_score_card.dart';

class ReportsScreen extends StatefulWidget {
  final List<InventoryItem> items;
  final List<StockMovement> movements;
  final List<PurchaseReceipt> purchases;
  final Map<String, List<FifoLot>> fifoLotsByItem;
  final bool showAppBar;

  const ReportsScreen({
    Key? key,
    required this.items,
    required this.movements,
    this.purchases = const [],
    this.fifoLotsByItem = const {},
    this.showAppBar = true,
  }) : super(key: key);

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  bool _loadingUsage = true;
  bool _hasLoadedUsage = false;
  Map<String, dynamic> _usage = const {};
  int _expiryThresholdDays = 30;
  ReportPeriodSelection _selection = ReportPeriodSelection(
    month: ReportPeriod.month(DateTime.now()),
  );

  @override
  void initState() {
    super.initState();
    _loadUsage();
  }

  Future<void> _loadUsage() async {
    setState(() => _loadingUsage = true);
    try {
      final range = _selection.range();
      final res = await ApiService.getIngredientUsageByMenuItem(
        days: range.end.difference(range.start).inDays + 1,
        startDate: range.start,
        endDate: _selection.exclusiveEnd(),
      );
      if (!mounted) return;
      setState(() {
        _usage = res['data'] as Map<String, dynamic>? ?? const {};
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

  String _qty(num? v, [String unit = '']) {
    final d = (v ?? 0).toDouble();
    final s = UnitConversion.formatNumber(d);
    return unit.trim().isEmpty ? s : '$s $unit';
  }

  List<ReportPdfSection> _buildReportSections() {
    final items = widget.items;
    final periodRange = _selection.range();
    final movements = widget.movements
        .where((m) => ReportPeriod.contains(periodRange, m.timestamp))
        .toList();
    final health = InventoryHealthScoreUseCase()
        .compute(items: items, movements: widget.movements);
    final lowStock = LowStockReportUseCase().compute(items);
    final value = InventoryValueUseCase().computeTotalValue(items, null);
    final cogs = CogsUseCase().compute(movements);
    final restock = RestockSuggestionsUseCase().compute(items);
    final waste = WasteReportUseCase().compute(movements);
    final expiring = ExpiringSoonReportUseCase().compute(
      items: items,
      fifoLotsByItem: widget.fifoLotsByItem,
      purchases: widget.purchases,
      thresholdDays: _expiryThresholdDays,
    );

    double consumptionQty = 0;
    double consumptionCost = 0;
    for (final movement in movements) {
      if (movement.type == StockMovementType.saleConsumption) {
        consumptionQty += movement.changeBase.abs();
        consumptionCost += movement.totalCostImpact.abs();
      }
    }

    final ingredients = (_usage['ingredients'] as List?) ?? const [];
    final usageLines = <String>[];
    for (final raw in ingredients.take(6)) {
      if (raw is! Map) continue;
      final name = (raw['name'] ?? '').toString();
      final qty = _qty(raw['usedQty'] as num?, (raw['unit'] ?? '').toString());
      final cost = (raw['estimatedCost'] as num?)?.toDouble() ?? 0;
      usageLines.add('$name: $qty / ${_formatCurrency(cost)}');
    }

    return [
      ReportPdfSection(
        title: 'Key metrics',
        lines: [
          'Generated: ${DateFormat('MMM d, yyyy h:mm a').format(DateTime.now())}',
          'Health score: ${health.score.toStringAsFixed(0)}/100 (${health.band})',
          'Inventory value: ${_formatCurrency(value)}',
          'Actual COGS: ${_formatCurrency(cogs)}',
          'Consumption: ${_qty(consumptionQty)} / ${_formatCurrency(consumptionCost)}',
          'Waste: ${_qty(waste.qty)} / ${_formatCurrency(waste.cost)}',
        ],
      ),
      ReportPdfSection(
        title: 'Low stock (${lowStock.length})',
        lines: lowStock.isEmpty
            ? ['None']
            : [
                for (final entry in lowStock.take(8))
                  '${entry.isOutOfStock ? "OUT" : "LOW"} ${entry.item.name}: '
                      '${_qty(entry.item.currentStock, entry.item.effectiveBaseUnit)} '
                      '(min ${_qty(entry.item.minStock, entry.item.effectiveBaseUnit)})',
              ],
      ),
      if (expiring.isNotEmpty)
        ReportPdfSection(
          title: 'Expiring or expired within $_expiryThresholdDays days',
          lines: [
            for (final entry in expiring.take(8))
              '${entry.item.name}: '
                  '${_qty(entry.qtyBase, entry.item.effectiveBaseUnit)} '
                  'expires ${DateFormat('MMM d, yyyy').format(entry.expiryDate)}',
          ],
        ),
      ReportPdfSection(
        title: 'Restock suggestions (${restock.length})',
        lines: restock.isEmpty
            ? ['None']
            : [
                for (final entry in restock.take(8))
                  '${entry.item.name}: +${_qty(entry.suggestedQtyBase, entry.item.effectiveBaseUnit)}',
              ],
      ),
      if (usageLines.isNotEmpty)
        ReportPdfSection(
          title: 'Top ingredient usage (${_selection.label()})',
          lines: usageLines,
        ),
    ];
  }

  List<String> _printerLines(List<ReportPdfSection> sections) {
    final lines = <String>[];
    for (var i = 0; i < sections.length; i++) {
      if (i > 0) lines.add(ReceiptPrinterService.documentDivider);
      lines.add('${ReceiptPrinterService.documentSection}${sections[i].title}');
      lines.addAll(sections[i].lines);
    }
    return lines;
  }

  Future<void> _runPdfAction(Future<void> Function() action) async {
    try {
      await action();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open report: $e')),
      );
    }
  }

  Future<void> _printReport() async {
    final role = await ReportPrinterPicker.choose(context);
    if (!mounted || role == null) return;

    final sections = _buildReportSections();
    final result = await ReceiptPrinterService.printDocument(
      title: 'Inventory Report',
      subtitle: _selection.label(),
      lines: _printerLines(sections),
      footer: 'SmartEat Inventory Reports',
      role: role,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          result.printed
              ? 'Inventory report sent to printer.'
              : result.error ?? 'Could not print inventory report.',
        ),
      ),
    );
  }

  Future<void> _sharePdfReport() {
    return _runPdfAction(() => ReportPdfService.shareReport(
          title: 'Inventory Report',
          subtitle: _selection.label(),
          filePrefix: 'inventory_report',
          sections: _buildReportSections(),
          footer: 'SmartEat Inventory Reports',
        ));
  }

  Widget _expiringSoonCard(BuildContext context, List<ExpiringBatch> entries) {
    final theme = Theme.of(context);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Expiring Soon Report', style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              'Uses per-purchase batch expiry. Set average shelf life on an item and review expiry dates when recording purchases.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              children: [
                for (final days in const [7, 14, 30])
                  ChoiceChip(
                    label: Text('$days days'),
                    selected: _expiryThresholdDays == days,
                    onSelected: (_) =>
                        setState(() => _expiryThresholdDays = days),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            if (entries.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  'No active batches expiring or expired within $_expiryThresholdDays days.',
                  style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                ),
              )
            else
              ...entries.take(10).map((entry) {
                final days = entry.daysUntil(DateTime.now());
                final color = days < 0
                    ? theme.colorScheme.error
                    : days <= 7
                        ? AppTheme.warning
                        : AppTheme.sageAccent;
                final label = days < 0
                    ? 'Expired ${days.abs()}d ago'
                    : days == 0
                        ? 'Expires today'
                        : 'In $days days';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: color.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.event_outlined, size: 18, color: color),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                entry.item.name,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w700),
                              ),
                              Text(
                                'Expires ${DateFormat('MMM d, yyyy').format(entry.expiryDate)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(
                              _qty(
                                entry.qtyBase,
                                entry.item.effectiveBaseUnit,
                              ),
                              style:
                                  const TextStyle(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: color,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                );
              }),
            if (entries.length > 10)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Showing 10 of ${entries.length} batches.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final periodRange = _selection.range();
    final movements = widget.movements
        .where((m) => ReportPeriod.contains(periodRange, m.timestamp))
        .toList();
    final health = InventoryHealthScoreUseCase()
        .compute(items: items, movements: widget.movements);
    final lowStock = LowStockReportUseCase().compute(items);
    final value = InventoryValueUseCase().computeTotalValue(items, null);
    final cogs = CogsUseCase().compute(movements);
    final restock = RestockSuggestionsUseCase().compute(items);
    final waste = WasteReportUseCase().compute(movements);
    final expiring = ExpiringSoonReportUseCase().compute(
      items: items,
      fifoLotsByItem: widget.fifoLotsByItem,
      purchases: widget.purchases,
      thresholdDays: _expiryThresholdDays,
    );
    double consumptionQty = 0, consumptionCost = 0;
    var hasSaleConsumption = false;
    for (final m in movements) {
      if (m.type == StockMovementType.saleConsumption) {
        hasSaleConsumption = true;
        consumptionQty += m.changeBase.abs();
        consumptionCost += m.totalCostImpact.abs();
      }
    }

    Widget sectionHeader(String title, Color color) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Container(
              width: 4,
              height: 16,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                    color: color,
                  ),
            ),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: widget.showAppBar
          ? AppBar(title: const Text('Inventory Reports'))
          : null,
      body: _loadingUsage && !_hasLoadedUsage
          ? const SkeletonReports()
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: PeriodNavigator(
                    selection: _selection,
                    onChanged: (selection) {
                      setState(() => _selection = selection);
                      _loadUsage();
                    },
                  ),
                ),
                const SizedBox(height: 16),
                sectionHeader('Key Metrics & Health', AppTheme.sageAccent),
                HealthScoreCard(result: health),
                const SizedBox(height: 16),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppTheme.sageSuccess.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.account_balance_wallet_outlined,
                          color: AppTheme.sageSuccess),
                    ),
                    title: const Text('Inventory Value'),
                    subtitle: const Text('Total value of current stock'),
                    trailing: Text(
                      _formatCurrency(value),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: AppTheme.sageSuccess),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: Colors.deepPurpleAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.trending_down,
                          color: Colors.deepPurpleAccent),
                    ),
                    title: const Text('Actual COGS (sale consumption)'),
                    subtitle: Text(hasSaleConsumption
                        ? 'From sale-consumption stock movements (separate from recipe-costing estimates).'
                        : 'No sale-consumption movements found; Actual COGS unavailable in this view.'),
                    trailing: Text(
                      _formatCurrency(cogs),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.deepPurpleAccent),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppTheme.error.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.delete_sweep_outlined,
                          color: AppTheme.error),
                    ),
                    title: const Text('Inventory Waste'),
                    subtitle: Text(
                        'Damaged/write-off stock movements - Qty ${_qty(waste.qty)}'),
                    trailing: Text(
                      _formatCurrency(waste.cost),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, color: AppTheme.error),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppTheme.sageAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.point_of_sale,
                          color: AppTheme.sageAccent),
                    ),
                    title: const Text('Inventory Consumption'),
                    subtitle: Text(hasSaleConsumption
                        ? 'Sale-consumption qty ${_qty(consumptionQty)}'
                        : 'No sale-consumption movements recorded.'),
                    trailing: Text(
                      _formatCurrency(consumptionCost),
                      style: const TextStyle(
                          fontWeight: FontWeight.bold,
                          color: AppTheme.sageAccent),
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                sectionHeader('Stock Status Reports', AppTheme.warning),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Low Stock Report',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(
                          'Items below reorder/minimum stock levels.',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                        const SizedBox(height: 12),
                        if (lowStock.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Center(
                              child: Text('No low stock items'),
                            ),
                          )
                        else
                          ...lowStock.take(10).map(
                                (e) => Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(child: Text(e.item.name)),
                                      Text(
                                        '${UnitConversion.formatNumber(e.item.currentStock)} / ${UnitConversion.formatNumber(e.item.minStock)} ${e.item.unit}',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: AppTheme.warning),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                _expiringSoonCard(context, expiring),
                const SizedBox(height: 12),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Restock Suggestions (Reorder Target - Current)',
                            style: Theme.of(context).textTheme.titleMedium),
                        const SizedBox(height: 8),
                        Text(
                          'Recommended reorder quantities based on max stock, reorder point, or minimum stock levels.',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                        const SizedBox(height: 12),
                        if (restock.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(
                              color: Theme.of(context)
                                  .colorScheme
                                  .surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: const Center(
                              child: Text('No restock suggestions'),
                            ),
                          )
                        else
                          ...restock.take(10).map(
                                (s) => Padding(
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 4),
                                  child: Row(
                                    mainAxisAlignment:
                                        MainAxisAlignment.spaceBetween,
                                    children: [
                                      Expanded(child: Text(s.item.name)),
                                      Text(
                                        '${UnitConversion.formatNumber(s.suggestedQtyBase)} ${s.item.unit}',
                                        style: const TextStyle(
                                            fontWeight: FontWeight.bold,
                                            color: AppTheme.warning),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                sectionHeader(
                    'Consumption & Usage (Recipe / Menu)', AppTheme.sageCyan),
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('Ingredient usage per menu item',
                                  style:
                                      Theme.of(context).textTheme.titleMedium),
                            ),
                            if (_loadingUsage)
                              const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Estimated from completed orders × linked recipes (${_selection.label()}). Separate from Actual COGS/movement-based stock history.',
                          style:
                              Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                        ),
                        const SizedBox(height: 12),
                        Builder(builder: (context) {
                          final ingredients = List<Map<String, dynamic>>.from(
                              _usage['ingredients'] ?? const []);
                          final menuItems = List<Map<String, dynamic>>.from(
                              _usage['menuItems'] ?? const []);
                          if (!_loadingUsage &&
                              ingredients.isEmpty &&
                              menuItems.isEmpty) {
                            return Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: Theme.of(context)
                                    .colorScheme
                                    .surfaceContainerHighest,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Text(
                                'No recipe-linked menu usage found. Link recipes to menu items and complete orders to populate this.',
                                style: TextStyle(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant),
                              ),
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (ingredients.isNotEmpty) ...[
                                Text('Top ingredients',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge
                                        ?.copyWith(
                                            fontWeight: FontWeight.w700)),
                                const SizedBox(height: 8),
                                ...ingredients.take(10).map((ing) {
                                  final name = (ing['name'] ?? '').toString();
                                  final unit = (ing['unit'] ?? '').toString();
                                  final used =
                                      (ing['usedQty'] as num?)?.toDouble() ?? 0;
                                  final cost = (ing['estimatedCost'] as num?)
                                          ?.toDouble() ??
                                      0;
                                  final usedBy =
                                      (ing['menuItems'] as List?) ?? const [];
                                  final byText = usedBy
                                      .take(2)
                                      .map((m) => (m['name'] ?? '').toString())
                                      .where((s) => s.isNotEmpty)
                                      .join(', ');
                                  return Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 5),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(name,
                                                  style: const TextStyle(
                                                      fontWeight:
                                                          FontWeight.w600)),
                                              if (byText.isNotEmpty)
                                                Text('Used by: $byText',
                                                    style: Theme.of(context)
                                                        .textTheme
                                                        .bodySmall
                                                        ?.copyWith(
                                                            color: Theme.of(
                                                                    context)
                                                                .colorScheme
                                                                .onSurfaceVariant)),
                                            ],
                                          ),
                                        ),
                                        Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.end,
                                          children: [
                                            Text(_qty(used, unit),
                                                style: const TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    color: AppTheme.sageCyan)),
                                            Text(_formatCurrency(cost),
                                                style: Theme.of(context)
                                                    .textTheme
                                                    .bodySmall),
                                          ],
                                        ),
                                      ],
                                    ),
                                  );
                                }),
                              ],
                              if (menuItems.isNotEmpty) ...[
                                const SizedBox(height: 14),
                                Text('By menu item',
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelLarge
                                        ?.copyWith(
                                            fontWeight: FontWeight.w700)),
                                const SizedBox(height: 8),
                                ...menuItems.take(10).map((m) {
                                  final name =
                                      (m['menuItemName'] ?? '').toString();
                                  final sold =
                                      (m['quantitySold'] as num?)?.toDouble() ??
                                          0;
                                  final cost =
                                      (m['estimatedIngredientCost'] as num?)
                                              ?.toDouble() ??
                                          0;
                                  return Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 4),
                                    child: Row(
                                      children: [
                                        Expanded(child: Text(name)),
                                        Text('${_qty(sold)} sold',
                                            style: TextStyle(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurfaceVariant)),
                                        const SizedBox(width: 10),
                                        Text(_formatCurrency(cost),
                                            style: const TextStyle(
                                                fontWeight: FontWeight.w700)),
                                      ],
                                    ),
                                  );
                                }),
                              ],
                            ],
                          );
                        }),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 24),
                sectionHeader(
                    'Movement & Adjustment History', AppTheme.sageAccent),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppTheme.sageAccent.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child:
                          const Icon(Icons.history, color: AppTheme.sageAccent),
                    ),
                    title: const Text('Inventory Movement History'),
                    subtitle: const Text('All stock movements in one place'),
                    onTap: () {},
                  ),
                ),
                const SizedBox(height: 12),
                Card(
                  child: ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(6),
                      decoration: BoxDecoration(
                        color: AppTheme.warning.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.tune, color: AppTheme.warning),
                    ),
                    title: const Text('Stock Adjustments'),
                    subtitle: const Text(
                        'Corrections, write-offs, and count adjustments'),
                    onTap: () {},
                  ),
                ),
                const SizedBox(height: 16),
                Row(children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('inventory-thermal-print-button'),
                      onPressed: _printReport,
                      icon: const Icon(Icons.print_outlined),
                      label: const Text('Print via thermal printer'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: OutlinedButton.icon(
                      key: const Key('inventory-download-pdf-button'),
                      onPressed: _sharePdfReport,
                      icon: const Icon(Icons.download_outlined),
                      label: const Text('Download PDF'),
                    ),
                  ),
                ]),
                const SizedBox(height: 24),
              ],
            ),
    );
  }
}
