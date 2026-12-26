import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../utils/error_messages.dart';

/// Human-readable label for a stored order `paymentMethod` value.
String paymentMethodLabel(String method) => switch (method) {
      'gcash' => 'GCash',
      'other' => 'Other E-Wallet',
      _ => 'Cash',
    };

/// Static GCash receive-QR config shown at checkout (no gateway/auto-verify).
class GcashPaymentConfig {
  const GcashPaymentConfig({
    this.enabled = false,
    this.accountName = '',
    this.accountNumber = '',
    this.qrBase64 = '',
  });

  final bool enabled;
  final String accountName;
  final String accountNumber;
  final String qrBase64;

  bool get hasQr => qrBase64.trim().isNotEmpty;
  bool get hasDetails =>
      accountName.trim().isNotEmpty ||
      accountNumber.trim().isNotEmpty ||
      hasQr;
  bool get isConfigured => enabled && hasDetails;
}

/// Payment details captured at checkout.
///
/// Cash orders carry the amount received and the computed change; GCash orders
/// are recorded as paid. Reference/status fields remain for stored orders.
class PaymentDetails {
  const PaymentDetails({
    required this.method,
    this.amountReceived,
    this.change,
    this.referenceNumber,
    required this.paymentStatus,
  });

  /// `'cash'` or `'gcash'` for new orders; `'other'` may exist on legacy orders.
  final String method;

  /// Cash only: the amount handed over by the customer.
  final double? amountReceived;

  /// Cash only: `amountReceived - total`, never negative once submitted.
  final double? change;

  /// Legacy/stored e-wallet reference / transaction number, if provided.
  final String? referenceNumber;

  /// `'paid'` or `'pending'` on legacy stored orders; newly captured orders are `'paid'`.
  final String paymentStatus;
}

class OrderTableSelection {
  const OrderTableSelection({
    required this.enabled,
    required this.tableCount,
    this.occupiedTables = const <int>{},
    this.tablesWithActiveOrders = const <int>{},
    this.mergedMemberToAnchor = const <int, int>{},
    this.mergedGroups = const <int, List<int>>{},
    this.initialTableNumber,
    this.initialTakeout = false,
    this.onClearTable,
    this.onMergeTables,
    this.allowOccupiedSelection = false,
    this.lockTableSelection = false,
  });

  final bool enabled;
  final int tableCount;
  final Set<int> occupiedTables;
  final Set<int> tablesWithActiveOrders;
  final Map<int, int> mergedMemberToAnchor;
  final Map<int, List<int>> mergedGroups;
  final int? initialTableNumber;
  final bool initialTakeout;
  final Future<void> Function(int tableNumber)? onClearTable;
  final Future<void> Function(int anchorTable, List<int> memberTables)? onMergeTables;
  final bool allowOccupiedSelection;
  final bool lockTableSelection;
}

class OrderFinalizationResult {
  const OrderFinalizationResult({
    required this.payment,
    this.tableNumber,
    this.takeoutSelected = false,
  });

  final PaymentDetails payment;
  final int? tableNumber;
  final bool takeoutSelected;
}

Future<OrderFinalizationResult?> showOrderFinalizationDialog(
  BuildContext context, {
  required double totalAmount,
  OrderTableSelection? tableSelection,
  GcashPaymentConfig gcashConfig = const GcashPaymentConfig(),
}) {
  return showDialog<OrderFinalizationResult>(
    context: context,
    builder: (_) => OrderFinalizationDialog(
      totalAmount: totalAmount,
      tableSelection: tableSelection,
      gcashConfig: gcashConfig,
    ),
  );
}

Future<PaymentDetails?> showPaymentDetailsDialog(
  BuildContext context, {
  required double totalAmount,
  GcashPaymentConfig gcashConfig = const GcashPaymentConfig(),
}) async {
  final result = await showOrderFinalizationDialog(
    context,
    totalAmount: totalAmount,
    gcashConfig: gcashConfig,
  );
  return result?.payment;
}

class OrderFinalizationDialog extends StatefulWidget {
  const OrderFinalizationDialog({
    super.key,
    required this.totalAmount,
    this.tableSelection,
    this.gcashConfig = const GcashPaymentConfig(),
  });

  final double totalAmount;
  final OrderTableSelection? tableSelection;
  final GcashPaymentConfig gcashConfig;

  @override
  State<OrderFinalizationDialog> createState() =>
      _OrderFinalizationDialogState();
}

class _OrderFinalizationDialogState extends State<OrderFinalizationDialog> {
  static const _methods = ['cash', 'gcash'];

  final _amountController = TextEditingController();
  final _tableController = TextEditingController();

  String _method = 'cash';
  String? _error;
  String? _tableError;
  int? _selectedTableNumber;
  List<int> _selectedTableNumbers = const <int>[];
  bool _takeoutSelected = false;
  bool _syncingTable = false;
  bool _clearingTable = false;
  bool _mergingTables = false;
  final Set<int> _clearedTables = <int>{};

  @override
  void initState() {
    super.initState();
    _amountController.addListener(() => setState(() => _error = null));
    _tableController.addListener(_onTableInputChanged);
    final selection = widget.tableSelection;
    if (selection != null && selection.initialTableNumber != null) {
      _selectedTableNumber = selection.initialTableNumber;
      _selectedTableNumbers = <int>[selection.initialTableNumber!];
      _tableController.text = '${selection.initialTableNumber}';
    }
    _takeoutSelected = selection?.initialTakeout ?? false;
  }

  @override
  void dispose() {
    _amountController.dispose();
    _tableController.dispose();
    super.dispose();
  }

  bool get _tableSelectionRequired =>
      widget.tableSelection?.enabled == true &&
      (widget.tableSelection?.tableCount ?? 0) > 0;

  int get _tableCount => widget.tableSelection?.tableCount ?? 0;

  Set<int> get _occupiedTables =>
      widget.tableSelection?.occupiedTables ?? const <int>{};
  Map<int, int> get _mergedMemberToAnchor =>
      widget.tableSelection?.mergedMemberToAnchor ?? const <int, int>{};
  Map<int, List<int>> get _mergedGroups =>
      widget.tableSelection?.mergedGroups ?? const <int, List<int>>{};

  Set<int> get _effectiveOccupiedTables =>
      _occupiedTables.difference(_clearedTables);

  Future<void> Function(int tableNumber)? get _onClearTable =>
      widget.tableSelection?.onClearTable;
  Future<void> Function(int anchorTable, List<int> memberTables)? get _onMergeTables =>
      widget.tableSelection?.onMergeTables;
  bool get _allowOccupiedSelection => widget.tableSelection?.allowOccupiedSelection == true;
  bool get _lockTableSelection => widget.tableSelection?.lockTableSelection == true;

  double? get _amountReceived => double.tryParse(_amountController.text.trim());

  bool get _isCash => _method == 'cash';

  double get _change {
    final received = _amountReceived ?? 0;
    return received - widget.totalAmount;
  }

  List<int> _parseTables(String value) {
    final matches = RegExp(r'\d+').allMatches(value);
    final out = <int>[];
    for (final m in matches) {
      final n = int.tryParse(m.group(0)!);
      if (n == null) continue;
      if (!out.contains(n)) out.add(n);
    }
    return out;
  }

  String _formatOccupiedIndicator() {
    final singles = <int>[];
    final groups = <String>[];
    final seen = <int>{};
    for (final t in (_effectiveOccupiedTables.toList()..sort())) {
      if (seen.contains(t)) continue;
      final group = _mergedGroups[t];
      if (group != null && group.length > 1) {
        groups.add(group.join('+'));
        seen.addAll(group);
      } else {
        final anchor = _mergedMemberToAnchor[t];
        if (anchor != null) {
          final g = _mergedGroups[anchor] ?? <int>[anchor, t];
          if (!seen.contains(anchor)) {
            groups.add((g.toList()..sort()).join('+'));
            seen.addAll(g);
          }
        } else {
          singles.add(t);
          seen.add(t);
        }
      }
    }
    final parts = <String>[...groups, ...singles.map((e) => '$e')];
    return '[${parts.join(', ')}]';
  }

  String? _mergedInfo(int table) {
    final anchor = _mergedMemberToAnchor[table];
    if (anchor == null || anchor == table) return null;
    final group = _mergedGroups[anchor] ?? const <int>[];
    final label = group.length > 1 ? group.join('+') : '$anchor';
    return 'Table $table is merged into Table $anchor. Using Table $anchor (Merged: $label).';
  }

  bool get _isMergeSelection => _selectedTableNumbers.length > 1;

  bool _isMergedAnchor(int table) => (_mergedGroups[table]?.length ?? 0) > 1;

  String? get _tableConflict {
    if (_lockTableSelection) return null;
    if (!_tableSelectionRequired || _takeoutSelected) return null;
    if (_selectedTableNumbers.isEmpty || _selectedTableNumber == null) {
      return 'Select a table or choose Takeout';
    }
    for (final t in _selectedTableNumbers) {
      if (t < 1 || t > _tableCount) {
        return 'Table number must be between 1 and $_tableCount';
      }
    }
    if (_isMergeSelection) {
      if (_onMergeTables == null) return 'Table merging is not available here';
      for (final t in _selectedTableNumbers) {
        final anchor = _mergedMemberToAnchor[t];
        if (anchor != null && anchor != t) {
          return 'Table $t is already merged into Table $anchor';
        }
        if (_isMergedAnchor(t)) {
          return 'Table $t is already a merged group';
        }
        if (widget.tableSelection?.tablesWithActiveOrders.contains(t) == true) {
          return 'Table $t has active orders. Complete them before merging.';
        }
      }
      return null;
    }
    final table = _selectedTableNumber!;
    if (_effectiveOccupiedTables.contains(table) && !_allowOccupiedSelection && !_isMergedAnchor(table)) {
      return 'Table $table is occupied';
    }
    return null;
  }

  String? get _displayedTableError {
    if (_lockTableSelection) return null;
    if (_tableError != null) return _tableError;
    if (_takeoutSelected) return null;
    if (_selectedTableNumbers.isEmpty) return null;
    for (final t in _selectedTableNumbers) {
      if (t < 1 || t > _tableCount) {
        return 'Table number must be between 1 and $_tableCount';
      }
    }
    if (_isMergeSelection) {
      final conflict = _tableConflict;
      return conflict;
    }
    final table = _selectedTableNumber;
    if (table == null) return null;
    if (_effectiveOccupiedTables.contains(table) && !_allowOccupiedSelection) {
      return 'Table $table is occupied';
    }
    if (_effectiveOccupiedTables.contains(table) && _allowOccupiedSelection) {
      return null;
    }
    return null;
  }

  String? get _mergeInfoMessage {
    if (_takeoutSelected || !_isMergeSelection) return null;
    final tables = _selectedTableNumbers;
    if (tables.length < 2) return null;
    final anchor = tables.first;
    return 'Will merge on confirm: [${tables.join('+')}] (main: Table $anchor).';
  }

  bool get _canComplete {
    if (_clearingTable || _mergingTables) return false;
    if (_isCash && (_amountReceived ?? 0) < widget.totalAmount) return false;
    final conflict = _tableConflict;
    if (conflict == null) return true;
    final table = _selectedTableNumber;
    return !_isMergeSelection &&
        _onClearTable != null &&
        table != null &&
        _mergedMemberToAnchor[table] == null &&
        _effectiveOccupiedTables.contains(table) &&
        !_allowOccupiedSelection;
  }

  void _onTableInputChanged() {
    if (_syncingTable) return;
    final value = _tableController.text.trim();
    final tables = _parseTables(value);
    if (tables.length == 1) {
      final parsed = tables.first;
      final anchor = _mergedMemberToAnchor[parsed];
      if (anchor != null && anchor != parsed) {
        _syncingTable = true;
        _tableController.text = '$anchor';
        _tableController.selection = TextSelection.collapsed(offset: _tableController.text.length);
        _syncingTable = false;
        setState(() {
          _selectedTableNumber = anchor;
          _selectedTableNumbers = <int>[anchor];
          _takeoutSelected = false;
          _tableError = (_effectiveOccupiedTables.contains(anchor) && !_allowOccupiedSelection)
              ? 'Table $anchor is occupied'
              : null;
        });
        return;
      }
      setState(() {
        _selectedTableNumber = parsed;
        _selectedTableNumbers = <int>[parsed];
        _takeoutSelected = false;
        _tableError = (_effectiveOccupiedTables.contains(parsed) && !_allowOccupiedSelection)
            ? 'Table $parsed is occupied'
            : null;
      });
      return;
    }
    // multiple tables: treat as merge selection (first = anchor)
    setState(() {
      _selectedTableNumbers = tables;
      _selectedTableNumber = tables.isEmpty ? null : tables.first;
      _takeoutSelected = false;
      _tableError = null;
    });
  }

  void _setTable(int table) {
    final bounded = table.clamp(1, _tableCount < 1 ? 1 : _tableCount);
    _syncingTable = true;
    _tableController.text = '$bounded';
    _tableController.selection = TextSelection.collapsed(offset: _tableController.text.length);
    _syncingTable = false;
    setState(() {
      _selectedTableNumber = bounded;
      _selectedTableNumbers = <int>[bounded];
      _takeoutSelected = false;
      _tableError = (_effectiveOccupiedTables.contains(bounded) && !_allowOccupiedSelection)
          ? 'Table $bounded is occupied'
          : null;
    });
  }

  void _stepTable(int delta) {
    if (_isMergeSelection) {
      // stepping collapses merge selection to the anchor
      _setTable(_selectedTableNumber ?? 1);
      return;
    }
    var next =
        (_selectedTableNumber ?? (delta > 0 ? 0 : _tableCount + 1)) + delta;
    while (_onClearTable == null &&
        !_allowOccupiedSelection &&
        next >= 1 &&
        next <= _tableCount &&
        (_effectiveOccupiedTables.contains(next) || _mergedMemberToAnchor[next] != null)) {
      next += delta;
    }
    if (next < 1 || next > _tableCount) return;
    _setTable(next);
  }

  Future<bool> _promptClearTable(int table) async {
    final clearTable = _onClearTable;
    if (clearTable == null) return false;
    if (widget.tableSelection?.tablesWithActiveOrders.contains(table) == true) {
      setState(() {
        _tableError =
            'Table $table has incomplete orders. Complete them before clearing the table.';
      });
      return false;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Clear Table $table?'),
        content: Text(
          'Table $table is currently occupied. Clear it to place a new order here. '
          'Any active orders must be completed or voided first.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.icon(
            icon: const Icon(Icons.table_restaurant_outlined, size: 18),
            label: const Text('Clear table'),
            onPressed: () => Navigator.of(dialogContext).pop(true),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    setState(() {
      _clearingTable = true;
      _tableError = null;
    });
    try {
      await clearTable(table);
      if (!mounted) return false;
      setState(() {
        _clearedTables.add(table);
        _tableError = null;
      });
      return true;
    } catch (e) {
      debugPrint('Clear table $table failed: $e');
      if (!mounted) return false;
      final message = e.toString().toLowerCase();
      setState(() {
        _tableError = message.contains('incomplete orders') ||
                message.contains('still has an active order')
            ? 'Table $table has incomplete orders. Complete them before clearing the table.'
            : ErrorMessageHelper.getUserFriendlyMessage(e);
      });
      return false;
    } finally {
      if (mounted) {
        setState(() => _clearingTable = false);
      }
    }
  }

  void _selectTakeout(bool selected) {
    _syncingTable = true;
    _tableController.clear();
    _syncingTable = false;
    setState(() {
      _takeoutSelected = selected;
      _selectedTableNumber = null;
      _tableError = null;
    });
  }

  PaymentDetails _buildPaymentDetails() {
    if (_isCash) {
      final received = _amountReceived ?? 0;
      return PaymentDetails(
        method: _method,
        amountReceived: received,
        change: received - widget.totalAmount,
        paymentStatus: 'paid',
      );
    }
    return PaymentDetails(
      method: _method,
      paymentStatus: 'paid',
    );
  }

  Future<void> _submit() async {
    if (_isCash) {
      final received = _amountReceived;
      if (received == null) {
        setState(() => _error = 'Enter the amount received');
        return;
      }
      if (received < widget.totalAmount) {
        setState(() => _error = 'Insufficient amount received');
        return;
      }
    }
    final tableConflict = _tableConflict;
    if (tableConflict != null) {
      final table = _selectedTableNumber;
      final canClearOccupied = !_isMergeSelection &&
          !_allowOccupiedSelection &&
          _onClearTable != null &&
          table != null &&
          _effectiveOccupiedTables.contains(table);
      if (!canClearOccupied) {
        setState(() => _tableError = tableConflict);
        return;
      }
      final cleared = await _promptClearTable(table);
      if (!cleared || !mounted) return;
    }

    // Auto-merge when multiple tables entered (e.g. "6,7,8"). First = main/anchor.
    if (_isMergeSelection) {
      final merge = _onMergeTables;
      final tables = _selectedTableNumbers;
      if (merge == null || tables.length < 2) {
        setState(() => _tableError = 'Table merging is not available here');
        return;
      }
      final anchor = tables.first;
      final members = tables.skip(1).toList();
      setState(() {
        _mergingTables = true;
        _tableError = null;
      });
      try {
        await merge(anchor, members);
        if (!mounted) return;
        setState(() {
          _mergingTables = false;
          _selectedTableNumber = anchor;
          _selectedTableNumbers = <int>[anchor];
          _clearedTables.removeAll(tables);
        });
        _syncingTable = true;
        _tableController.text = '$anchor';
        _tableController.selection = TextSelection.collapsed(offset: _tableController.text.length);
        _syncingTable = false;
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _mergingTables = false;
          _tableError = ErrorMessageHelper.getUserFriendlyMessage(e);
        });
        return;
      }
    }

    final selected = _selectedTableNumber;
    final resolvedTable = selected == null ? null : (_mergedMemberToAnchor[selected] ?? selected);
    Navigator.of(context).pop(OrderFinalizationResult(
      payment: _buildPaymentDetails(),
      tableNumber: _lockTableSelection
          ? (widget.tableSelection?.initialTableNumber ?? resolvedTable)
          : (_tableSelectionRequired && !_takeoutSelected ? resolvedTable : null),
      takeoutSelected: !_lockTableSelection && _tableSelectionRequired && _takeoutSelected,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return AlertDialog(
      title: const Text('Finalize Order'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text(
                    'Order Total',
                    style: TextStyle(
                      color: scheme.onSurfaceVariant,
                      fontSize: 13,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '₱${widget.totalAmount.toStringAsFixed(2)}',
                    style: const TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                children: [
                  for (final method in _methods)
                    ChoiceChip(
                      label: Text(paymentMethodLabel(method)),
                      avatar: Icon(
                        switch (method) {
                          'cash' => Icons.payments_outlined,
                          _ => Icons.account_balance_wallet_outlined,
                        },
                        size: 18,
                      ),
                      selected: _method == method,
                      onSelected: (_) => setState(() => _method = method),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              if (_isCash)
                ..._buildCashFields(scheme)
              else
                ..._buildEWalletFields(scheme),
              if (_tableSelectionRequired) ...[
                if (_lockTableSelection)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Row(children: [
                      const Icon(Icons.table_restaurant_outlined, size: 18),
                      const SizedBox(width: 10),
                      Expanded(child: Text(
                        'Adding order to ${_mergedGroups[_selectedTableNumber] != null && _mergedGroups[_selectedTableNumber]!.length > 1 ? 'Tables ${_mergedGroups[_selectedTableNumber]!.join('+')} (main: $_selectedTableNumber)' : 'Table $_selectedTableNumber'}',
                        style: const TextStyle(fontWeight: FontWeight.w800),
                      )),
                    ]),
                  )
                else ...[

                const Divider(height: 24),
                Row(
                  children: [
                    Text(
                      'TABLE',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.5,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    const Spacer(),
                    if (_effectiveOccupiedTables.isNotEmpty)
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 260),
                        child: Text(
                          'Occupied: ${_formatOccupiedIndicator()}',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ChoiceChip(
                      label: const Text('Takeout'),
                      selected: _takeoutSelected,
                      onSelected: _selectTakeout,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: _tableController,
                        enabled: !_takeoutSelected,
                        keyboardType: TextInputType.text,
                        inputFormatters: [
                          FilteringTextInputFormatter.allow(RegExp(r'[0-9, +]')),
                          LengthLimitingTextInputFormatter(40),
                        ],
                        textAlign: TextAlign.center,
                        decoration: InputDecoration(
                          labelText: 'Table no.',
                          hintText: '1-$_tableCount  (or 6,7,8 to merge)',
                          prefixIcon:
                              const Icon(Icons.table_restaurant_outlined),
                          suffixIcon: SizedBox(
                            width: 80,
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 16),
                                  tooltip: 'Previous table',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 32,
                                    height: 32,
                                  ),
                                  onPressed: _takeoutSelected ||
                                          (_selectedTableNumber ?? 1) <= 1
                                      ? null
                                      : () => _stepTable(-1),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.arrow_forward_ios_rounded, size: 16),
                                  tooltip: 'Next table',
                                  visualDensity: VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints.tightFor(
                                    width: 32,
                                    height: 32,
                                  ),
                                  onPressed: _takeoutSelected ||
                                          (_selectedTableNumber ?? 0) >=
                                              _tableCount
                                      ? null
                                      : () => _stepTable(1),
                                ),
                              ],
                            ),
                          ),
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_displayedTableError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _displayedTableError!,
                        softWrap: true,
                        style: TextStyle(fontSize: 12, height: 1.25, color: scheme.error),
                      ),
                    ),
                  )
                else if (_mergeInfoMessage != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _mergeInfoMessage!,
                        softWrap: true,
                        style: TextStyle(fontSize: 12, height: 1.25, color: scheme.onSecondaryContainer),
                      ),
                    ),
                  )
                else if (_selectedTableNumber != null && _mergedInfo(_selectedTableNumber!) != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      decoration: BoxDecoration(
                        color: scheme.secondaryContainer.withValues(alpha: 0.5),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        _mergedInfo(_selectedTableNumber!)!,
                        softWrap: true,
                        style: TextStyle(fontSize: 12, height: 1.25, color: scheme.onSecondaryContainer),
                      ),
                    ),
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          onPressed: _canComplete ? _submit : null,
          icon: const Icon(Icons.check_circle, size: 18),
          label: const Text('Confirm Order'),
        ),
      ],
    );
  }

  List<Widget> _buildCashFields(ColorScheme scheme) {
    final change = _change;
    return [
      TextField(
        controller: _amountController,
        autofocus: true,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: [
          FilteringTextInputFormatter.allow(RegExp(r'^\d*\.?\d{0,2}')),
        ],
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
        decoration: InputDecoration(
          labelText: 'Amount Received',
          prefixIcon: const SizedBox(
            width: 56,
            child: Center(
              child: Text(
                '\u20b1',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
              ),
            ),
          ),
          suffixIcon: TextButton(
            onPressed: () =>
                _amountController.text = widget.totalAmount.toStringAsFixed(2),
            child: const Text('Exact amount'),
          ),
          errorText: _error,
        ),
      ),
      const SizedBox(height: 8),
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: change >= 0
              ? Colors.green.withValues(alpha: 0.08)
              : scheme.errorContainer.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Row(
          children: [
            Text(
              'CHANGE',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: change >= 0 ? Colors.green.shade700 : scheme.error,
              ),
            ),
            const Spacer(),
            Text(
              '₱${change.abs().toStringAsFixed(2)}',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: change >= 0 ? Colors.green.shade700 : scheme.error,
              ),
            ),
          ],
        ),
      ),
    ];
  }

  List<Widget> _buildEWalletFields(ColorScheme scheme) =>
      _buildGcashPanel(scheme);

  List<Widget> _buildGcashPanel(ColorScheme scheme) {
    final cfg = widget.gcashConfig;
    final amountText =
        '\u20b1${widget.totalAmount.toStringAsFixed(2)}';
    Uint8List? qrBytes;
    if (cfg.hasQr) {
      try {
        qrBytes = base64Decode(cfg.qrBase64.trim());
      } catch (_) {
        qrBytes = null;
      }
    }
    return [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: scheme.primaryContainer.withValues(alpha: 0.35),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: scheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.qr_code_2_rounded, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text('Scan GCash QR',
                      style: TextStyle(fontWeight: FontWeight.w800)),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: scheme.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    amountText,
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: scheme.primary,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Static QR: customer scans and enters $amountText. '
              'Verify the payment in your GCash app, then tap Confirm Order.',
              style: TextStyle(fontSize: 12, height: 1.35, color: scheme.onSurfaceVariant),
            ),
            if (!cfg.isConfigured)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'GCash QR/details not set up. Ask an admin to configure GCash in Settings.',
                    style: TextStyle(fontSize: 12, color: scheme.error),
                  ),
                ),
              ),
            if (cfg.accountName.trim().isNotEmpty ||
                cfg.accountNumber.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              if (cfg.accountName.trim().isNotEmpty)
                Row(
                  children: [
                    Icon(Icons.person_outline,
                        size: 15, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Text('Account: ${cfg.accountName.trim()}',
                        style: const TextStyle(fontSize: 12)),
                  ],
                ),
              if (cfg.accountNumber.trim().isNotEmpty) ...[
                const SizedBox(height: 4),
                Row(
                  children: [
                    Icon(Icons.numbers,
                        size: 15, color: scheme.onSurfaceVariant),
                    const SizedBox(width: 6),
                    Text('Number: ${cfg.accountNumber.trim()}',
                        style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ],
            ],
            const SizedBox(height: 12),
            Center(
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: qrBytes != null
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: Image.memory(
                          qrBytes,
                          width: 190,
                          height: 190,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => _qrPlaceholder(scheme),
                        ),
                      )
                    : _qrPlaceholder(scheme),
              ),
            ),
          ],
        ),
      ),
      const SizedBox(height: 12),
    ];
  }

  Widget _qrPlaceholder(ColorScheme scheme) {
    return Container(
      width: 190,
      height: 140,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        'No GCash QR image',
        style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
      ),
    );
  }
}
