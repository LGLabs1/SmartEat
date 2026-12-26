import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../models/inventory_item.dart';
import '../../../../theme.dart';
import '../../../../widgets/dashboard/empty_state.dart';
import '../../../../widgets/dashboard/kpi_card.dart';
import '../../../../features/finance/data/report_period.dart';
import '../../../../widgets/period/period_navigator.dart';
import '../../../../widgets/responsive_search_field.dart';
import '../../data/models/purchase_receipt.dart';
import '../../domain/services/unit_conversion.dart';

/// Durable purchase history (GRN). Shows every recorded receipt with a KPI
/// summary, search/filter controls, and expandable per-line breakdowns.
class PurchasesScreen extends StatefulWidget {
  final List<PurchaseReceipt> purchases;
  final List<InventoryItem> items;
  final VoidCallback? onOpenPurchaseList;
  final Future<void> Function()? onSyncToFinance;
  final bool showAppBar;

  const PurchasesScreen({
    Key? key,
    required this.purchases,
    this.items = const [],
    this.onOpenPurchaseList,
    this.onSyncToFinance,
    this.showAppBar = true,
  }) : super(key: key);

  @override
  State<PurchasesScreen> createState() => _PurchasesScreenState();
}

class _PurchasesScreenState extends State<PurchasesScreen> {
  final TextEditingController _search = TextEditingController();
  String? _supplierFilter;
  ReportPeriodSelection _selection = ReportPeriodSelection(
    month: ReportPeriod.month(DateTime.now()),
  );

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  String _money(double amount) =>
      NumberFormat.currency(symbol: '₱', decimalDigits: 2).format(amount);

  double _total(PurchaseReceipt p) =>
      p.items.fold<double>(0, (s, i) => s + (i.qtyBase * i.unitCostPerBase));

  String _itemName(String itemId) {
    for (final i in widget.items) {
      if (i.id == itemId) return i.name;
    }
    return itemId;
  }

  String _qty(double v) => UnitConversion.formatNumber(v);

  List<PurchaseReceipt> get _filtered {
    final q = _search.text.trim().toLowerCase();
    final list = widget.purchases.where((p) {
      if (_supplierFilter != null &&
          (p.supplierName ?? '').trim() != _supplierFilter) {
        return false;
      }
      if (!ReportPeriod.contains(_selection.range(), p.receivedAt)) {
        return false;
      }
      if (q.isNotEmpty) {
        if (!p.receiptNumber.toLowerCase().contains(q) &&
            !(p.supplierName ?? '').toLowerCase().contains(q) &&
            !(p.notes ?? '').toLowerCase().contains(q) &&
            !p.items
                .any((i) => _itemName(i.itemId).toLowerCase().contains(q))) {
          return false;
        }
      }
      return true;
    }).toList();

    list.sort((a, b) => b.receivedAt.compareTo(a.receivedAt));
    return list;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final filtered = _filtered;

    final totalSpend = filtered.fold<double>(0, (s, p) => s + _total(p));
    final totalLines = filtered.fold<int>(0, (s, p) => s + p.items.length);
    final periodLabel = _selection.label();
    final periodDescription =
        'Purchase spend for the selected period (based on receipt dates).';

    final suppliers = <String>{
      for (final p in widget.purchases)
        if ((p.supplierName ?? '').trim().isNotEmpty) p.supplierName!.trim(),
    }.toList()
      ..sort();

    return Scaffold(
      appBar: widget.showAppBar
          ? AppBar(
              title: const Text('Purchases (GRN)'),
              actions: [
                if (widget.onSyncToFinance != null)
                  IconButton(
                    icon: const Icon(Icons.sync_alt),
                    tooltip: 'Sync purchases to Finance',
                    onPressed: () => widget.onSyncToFinance!(),
                  ),
              ],
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: KpiCard(
                        title: 'Receipts',
                        value: '${filtered.length}',
                        icon: Icons.receipt_long_outlined,
                        color: theme.colorScheme.primary,
                        description:
                            'Purchase receipt records in the current filter.',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: KpiCard(
                        title: 'Total Spend',
                        value: _money(totalSpend),
                        icon: Icons.payments_outlined,
                        color: Colors.deepPurpleAccent,
                        description:
                            'Total amount from purchase receipts in the current filter.',
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: KpiCard(
                        title: periodLabel,
                        value: _money(totalSpend),
                        icon: Icons.calendar_month_outlined,
                        color: AppTheme.sageSuccess,
                        description: periodDescription,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: KpiCard(
                        title: 'Line Items',
                        value: '$totalLines',
                        icon: Icons.list_alt_outlined,
                        color: AppTheme.sageAccent,
                        description:
                            'Total purchased line items across filtered receipts.',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ResponsiveSearchField(
                  tooltip: 'Search purchases',
                  fieldBuilder: (context, {required bool autofocus}) =>
                      TextField(
                    autofocus: autofocus,
                    controller: _search,
                    onChanged: (_) => setState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Search by receipt, supplier, item...',
                      prefixIcon: Icon(Icons.search),
                      isDense: true,
                    ),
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
                    if (suppliers.isNotEmpty) _supplierDropdown(suppliers),
                    if (widget.onOpenPurchaseList != null)
                      FilledButton.icon(
                        key: const Key('purchases-shopping-list-button'),
                        onPressed: widget.onOpenPurchaseList,
                        icon: const Icon(Icons.playlist_add_check_outlined,
                            size: 16),
                        label: const Text('Shopping List'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
              children: [
                Card(
                  elevation: 0,
                  color: theme.colorScheme.primary.withValues(alpha: 0.06),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(
                      color: theme.colorScheme.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  child: const ListTile(
                    leading: Icon(Icons.account_balance_wallet_outlined),
                    title: Text('Purchases post to Expenses automatically'),
                    subtitle: Text(
                      'Recording a purchase (or completing the purchase list) creates a matching expense in Finance, linked to this receipt.',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                if (filtered.isEmpty)
                  const Padding(
                    padding: EdgeInsets.only(top: 24),
                    child: EmptyState(
                      icon: Icons.shopping_cart_outlined,
                      title: 'No purchases yet',
                      subtitle:
                          'Purchase receipts (GRN) appear here when you record stock purchases.',
                    ),
                  )
                else
                  ...filtered.map((p) => _ReceiptCard(
                        receipt: p,
                        total: _total(p),
                        money: _money,
                        qty: _qty,
                        itemName: _itemName,
                        dateLabel: DateFormat('MMM d, yyyy • h:mm a')
                            .format(p.receivedAt),
                      )),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _supplierDropdown(List<String> suppliers) {
    return SizedBox(
      width: 220,
      child: DropdownButtonFormField<String?>(
        initialValue: _supplierFilter,
        isExpanded: true,
        decoration: const InputDecoration(
          isDense: true,
          prefixIcon: Icon(Icons.local_shipping_outlined),
          border: OutlineInputBorder(),
        ),
        hint: const Text('All suppliers'),
        items: [
          const DropdownMenuItem(value: null, child: Text('All suppliers')),
          ...suppliers.map(
            (s) => DropdownMenuItem(value: s, child: Text(s)),
          ),
        ],
        onChanged: (v) => setState(() => _supplierFilter = v),
      ),
    );
  }
}

class _ReceiptCard extends StatelessWidget {
  const _ReceiptCard({
    required this.receipt,
    required this.total,
    required this.money,
    required this.qty,
    required this.itemName,
    required this.dateLabel,
  });

  final PurchaseReceipt receipt;
  final double total;
  final String Function(double) money;
  final String Function(double) qty;
  final String Function(String) itemName;
  final String dateLabel;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      margin: const EdgeInsets.only(bottom: 10),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Icon(Icons.receipt_long_outlined,
              size: 20, color: scheme.primary),
        ),
        title: Text(
          receipt.receiptNumber.isEmpty ? 'Receipt' : receipt.receiptNumber,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 2),
            Text(dateLabel, style: const TextStyle(fontSize: 12)),
            if ((receipt.supplierName ?? '').trim().isNotEmpty)
              Text(
                'Supplier: ${receipt.supplierName}',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
              ),
          ],
        ),
        trailing: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              money(total),
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
            ),
            const SizedBox(height: 3),
            _statusChip(receipt.status),
          ],
        ),
        children: [
          Container(
            width: double.infinity,
            color: scheme.surfaceVariant.withValues(alpha: 0.35),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (receipt.items.isEmpty)
                  const Text('No items recorded')
                else ...[
                  Row(
                    children: [
                      Expanded(
                        flex: 4,
                        child: Text('Item',
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurfaceVariant)),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text('Qty',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurfaceVariant)),
                      ),
                      Expanded(
                        flex: 3,
                        child: Text('Amount',
                            textAlign: TextAlign.right,
                            style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: scheme.onSurfaceVariant)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  ...receipt.items.map((item) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 4,
                              child: Text(
                                itemName(item.itemId),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                '${qty(item.effectiveQtyPurchased)} ${item.purchaseUnit ?? ''}'
                                    .trim(),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant),
                              ),
                            ),
                            Expanded(
                              flex: 3,
                              child: Text(
                                money(item.qtyBase * item.unitCostPerBase),
                                textAlign: TextAlign.right,
                                style: const TextStyle(
                                    fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      )),
                  const Divider(height: 18),
                  Row(
                    children: [
                      const Expanded(
                        child: Text('Total',
                            style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                      Text(
                        money(total),
                        style: const TextStyle(
                            fontWeight: FontWeight.w800, fontSize: 15),
                      ),
                    ],
                  ),
                ],
                if ((receipt.receivedBy ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Received by: ${receipt.receivedBy}',
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
                if ((receipt.notes ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Notes: ${receipt.notes}',
                    style:
                        TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statusChip(String status) {
    final s = status.toUpperCase();
    final color = s == 'RECEIVED' || s == 'COMPLETED'
        ? AppTheme.sageSuccess
        : AppTheme.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        s,
        style: TextStyle(
          fontSize: 10,
          fontWeight: FontWeight.w700,
          color: color,
        ),
      ),
    );
  }
}
