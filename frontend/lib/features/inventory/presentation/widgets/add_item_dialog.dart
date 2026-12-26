import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../../../../services/api_service.dart';
import '../../../../../models/inventory_item.dart';
import '../../../../../theme.dart';
import '../../data/models/stock_adjustment.dart';
import '../../domain/services/unit_conversion.dart';
import 'adjustment_dialog.dart';

class AddItemDialog extends StatefulWidget {
  final String? initialCategory;
  final InventoryItem? initialItem;
  final Future<InventoryItem?> Function(StockAdjustment adjustment)?
      onAdjustStock;
  final Future<void> Function(InventoryItem item)? onDeleteItem;
  final VoidCallback? onItemDeleted;
  final String? performedBy;

  const AddItemDialog({
    Key? key,
    this.initialCategory,
    this.initialItem,
    this.onAdjustStock,
    this.onDeleteItem,
    this.onItemDeleted,
    this.performedBy,
  }) : super(key: key);

  @override
  State<AddItemDialog> createState() => _AddItemDialogState();
}

class _AddItemDialogState extends State<AddItemDialog> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  final _descriptionController = TextEditingController();
  final _categoryController = TextEditingController();
  final _currentStockController = TextEditingController();
  final _minStockController = TextEditingController();
  final _maxStockController = TextEditingController();
  final _safetyStockController = TextEditingController();
  final _shelfLifeController = TextEditingController();
  final _unitController = TextEditingController();
  final _purchaseUnitController = TextEditingController();
  final _conversionFactorController = TextEditingController(text: '1');
  final _unitCostController = TextEditingController();
  final _notesController = TextEditingController();
  bool _isLoading = false;

  String? _selectedCategory;
  String? _selectedUnit;
  String? _selectedPurchaseUnit;

  final List<String> _categories = const [
    'Vegetables & Fruits',
    'Aromatics',
    'Meat',
    'Dairy',
    'Grains',
    'Spices',
    'Beverages',
    'Condiments',
    'Seasonings',
    'Noodles & Pasta',
    'Cooking Essentials',
    'Other',
  ];

  List<String> get _units => UnitConversion.catalogCodes;

  bool get isEdit => widget.initialItem != null;

  String _normalizeCategory(String value) {
    final v = value.trim().toLowerCase();
    if (v == 'vegetables' || v == 'fruits' || v == 'vegetables & fruits' || v == 'produce') {
      return 'Vegetables & Fruits';
    }
    if (v == 'aromatic' || v == 'aromatics') return 'Aromatics';
    return value.trim();
  }

  List<String> get _categoryOptions {
    final values = <String>{..._categories};
    final initial = widget.initialItem?.category ?? widget.initialCategory;
    if (initial != null && initial.isNotEmpty) values.add(_normalizeCategory(initial));
    return values.toList()..sort();
  }

  List<String> get _unitOptions {
    final values = <String>{..._units};
    final initial = UnitConversion.normalizeUnit(widget.initialItem?.unit ?? '');
    if (initial.isNotEmpty) values.add(initial);
    return values.toList()..sort();
  }

  List<String> get _purchaseUnitOptions {
    final values = <String>{'', ..._units};
    final initial =
        UnitConversion.normalizeUnit(widget.initialItem?.purchaseUnit ?? '');
    if (initial.isNotEmpty) values.add(initial);
    return values.toList()..sort();
  }

  String? get _baseUnitHint =>
      UnitConversion.conversionHint(_unitController.text);

  String? get _purchaseHint {
    final purchaseUnit = _purchaseUnitController.text.trim();
    final baseUnit = _unitController.text.trim();
    final factor = double.tryParse(_conversionFactorController.text.trim());
    if (purchaseUnit.isEmpty ||
        baseUnit.isEmpty ||
        factor == null ||
        factor <= 0) {
      return null;
    }
    return '1 $purchaseUnit = ${UnitConversion.formatNumber(factor)} $baseUnit';
  }

  @override
  void initState() {
    super.initState();
    final item = widget.initialItem;
    final initialCategory = item?.category ?? widget.initialCategory;
    if (initialCategory != null && initialCategory.isNotEmpty) {
      final normalized = _normalizeCategory(initialCategory);
      _selectedCategory = normalized;
      _categoryController.text = normalized;
    }
    final defaultUnit = _units.contains('pcs') ? 'pcs' : _units.first;
    final initialUnit =
        UnitConversion.normalizeUnit((item?.unit ?? defaultUnit).trim());
    _selectedUnit = initialUnit.isNotEmpty ? initialUnit : defaultUnit;
    _unitController.text = _selectedUnit!;
    final initialPurchaseUnit =
        UnitConversion.normalizeUnit((item?.purchaseUnit ?? '').trim());
    _selectedPurchaseUnit = initialPurchaseUnit;
    _purchaseUnitController.text = initialPurchaseUnit;
    _conversionFactorController.text = UnitConversion.formatNumber(
      UnitConversion.normalizeFactor(item?.conversionFactor),
    );
    _currentStockController.text = '0';
    _minStockController.text = '0';
    _maxStockController.text = '0';
    _safetyStockController.text = '0';

    if (item != null) {
      _nameController.text = item.name;
      _descriptionController.text = item.description ?? '';
      _currentStockController.text = UnitConversion.formatNumber(item.currentStock);
      _minStockController.text = UnitConversion.formatNumber(item.minStock);
      _maxStockController.text = UnitConversion.formatNumber(item.maxStock);
      _safetyStockController.text = UnitConversion.formatNumber(item.safetyStock);
      _shelfLifeController.text = item.shelfLifeDays?.toString() ?? '';
      _unitController.text = item.unit;
      _unitCostController.text = item.unitCost.toStringAsFixed(2);
      _notesController.text = item.notes ?? '';
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descriptionController.dispose();
    _categoryController.dispose();
    _currentStockController.dispose();
    _minStockController.dispose();
    _maxStockController.dispose();
    _safetyStockController.dispose();
    _shelfLifeController.dispose();
    _unitController.dispose();
    _purchaseUnitController.dispose();
    _conversionFactorController.dispose();
    _unitCostController.dispose();
    _notesController.dispose();
    super.dispose();
  }

  Future<void> _saveItem() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _isLoading = true);

    try {
      final extra = <String, dynamic>{
        'maxStock': _maxStockController.text.isEmpty
            ? 0.0
            : _round2(double.parse(_maxStockController.text)),
        'safetyStock': _safetyStockController.text.isEmpty
            ? 0.0
            : _round2(double.parse(_safetyStockController.text)),
      };
      if (_descriptionController.text.trim().isNotEmpty) {
        extra['description'] = _descriptionController.text.trim();
      }
      if (_notesController.text.trim().isNotEmpty) {
        extra['notes'] = _notesController.text.trim();
      }
      final shelfLifeText = _shelfLifeController.text.trim();
      final shelfLifeDays = int.tryParse(shelfLifeText);
      if (shelfLifeDays != null) {
        extra['shelfLifeDays'] = shelfLifeDays;
      } else if (isEdit) {
        extra['shelfLifeDays'] = null;
      }

      final purchaseUnit = _purchaseUnitController.text.trim();
      final conversionFactor = purchaseUnit.isEmpty
          ? 1.0
          : _round2(
              double.tryParse(_conversionFactorController.text.trim()) ?? 1.0);
      extra['purchaseUnit'] = purchaseUnit;
      extra['conversionFactor'] = conversionFactor;

      final name = _nameController.text.trim();
      final category = _categoryController.text.trim().isEmpty
          ? (_selectedCategory ?? 'Other')
          : _categoryController.text.trim();
      final unit = _unitController.text.trim().isEmpty
          ? (_selectedUnit ?? 'pcs')
          : _unitController.text.trim();
      final minStock = _round2(double.parse(_minStockController.text));
      final unitCost = _round2(double.parse(_unitCostController.text));

      late final Map<String, dynamic> response;
      if (isEdit) {
        extra['unit'] = unit;
        extra['description'] = _descriptionController.text.trim();
        extra['notes'] = _notesController.text.trim();
        if (widget.initialItem?.saleUnit != null) {
          extra['saleUnit'] = widget.initialItem!.saleUnit;
        }
        response = await ApiService.updateInventoryItem(
          widget.initialItem!.id,
          name: name,
          category: category,
          minStock: minStock,
          unitCost: unitCost,
          extra: extra,
        );
      } else {
        response = await ApiService.createInventoryItem(
          name: name,
          category: category,
          currentStock: _round2(double.parse(_currentStockController.text)),
          minStock: minStock,
          unit: unit,
          unitCost: unitCost,
          extra: extra,
        );
      }

      if (!mounted) return;
      setState(() => _isLoading = false);

      final data = response['data'] as Map<String, dynamic>?;
      if (data != null) {
        final item = InventoryItem.fromJson(data);
        Navigator.of(context).pop(item);
      } else {
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Failed to ${isEdit ? 'update' : 'add'} item: ${e.toString()}',
          ),
        ),
      );
    }
  }

  Future<void> _deleteItem() async {
    final item = widget.initialItem;
    if (item == null) return;

    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete inventory item?'),
        content: Text(
          'Delete "${item.name}"? This cannot be undone. Recipes using this '
          'item may need to be updated.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (shouldDelete != true || !mounted) return;

    setState(() => _isLoading = true);
    try {
      if (widget.onDeleteItem != null) {
        await widget.onDeleteItem!(item);
      } else {
        await ApiService.deleteInventoryItem(item.id);
      }
      if (!mounted) return;
      widget.onItemDeleted?.call();
      Navigator.of(context).pop();
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to delete item: $e')),
      );
    }
  }

  InputDecoration _dec(String label,
      {String? helper, String? prefix, Widget? suffixIcon}) {
    return InputDecoration(
      labelText: label,
      helperText: helper,
      prefixText: prefix,
      suffixIcon: suffixIcon,
      border: const OutlineInputBorder(),
      isDense: true,
    );
  }

  double _round2(double value) => (value * 100).roundToDouble() / 100;

  String _formatQty(double value) => UnitConversion.formatNumber(value);

  Future<void> _openAdjustStock() async {
    final item = widget.initialItem;
    if (item == null || widget.onAdjustStock == null) return;
    final adjustment = await showDialog<StockAdjustment>(
      context: context,
      builder: (_) => AdjustmentDialog(
        items: [item],
        initialItem: item,
        performedBy: widget.performedBy,
      ),
    );
    if (adjustment == null) return;
    final updated = await widget.onAdjustStock!(adjustment);
    if (updated != null && mounted) {
      setState(() =>
          _currentStockController.text = _formatQty(updated.currentStock));
    }
  }

  Widget _sectionTitle(BuildContext context, IconData icon, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, top: 4),
      child: Row(
        children: [
          Icon(icon, size: 18, color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 8),
          Text(
            title,
            style: Theme.of(context).textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.primary,
                ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.dashboardTheme,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        clipBehavior: Clip.antiAlias,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760, maxHeight: 640),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 16),
                decoration:
                    const BoxDecoration(gradient: AppTheme.sageGradient),
                child: Row(
                  children: [
                    Icon(
                      isEdit ? Icons.edit_outlined : Icons.add_box_outlined,
                      color: Colors.white,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            isEdit
                                ? 'Edit Inventory Item'
                                : 'Add Inventory Item',
                            style: Theme.of(context)
                                .textTheme
                                .titleLarge
                                ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                          ),
                          Text(
                            'Fields marked * are required',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed:
                          _isLoading ? null : () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: Form(
                  key: _formKey,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(20),
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final twoCol = constraints.maxWidth >= 560;
                        final half = twoCol
                            ? (constraints.maxWidth - 16) / 2
                            : constraints.maxWidth;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            _sectionTitle(context, Icons.info_outline,
                                'Basic Information'),
                            TextFormField(
                              controller: _nameController,
                              decoration: _dec('Item Name *'),
                              textInputAction: TextInputAction.next,
                              validator: (value) =>
                                  value == null || value.trim().isEmpty
                                      ? 'Item name is required'
                                      : null,
                            ),
                            const SizedBox(height: 16),
                            Wrap(
                              spacing: 16,
                              runSpacing: 16,
                              children: [
                                SizedBox(
                                  width: half,
                                  child: DropdownButtonFormField<String>(
                                    value: _selectedCategory,
                                    decoration: _dec('Category *'),
                                    isExpanded: true,
                                    items: _categoryOptions
                                        .map((cat) => DropdownMenuItem(
                                            value: cat, child: Text(cat)))
                                        .toList(),
                                    onChanged: (value) {
                                      setState(() {
                                        _selectedCategory = value;
                                        _categoryController.text = value ?? '';
                                      });
                                    },
                                    validator: (value) =>
                                        value == null || value.isEmpty
                                            ? 'Category is required'
                                            : null,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _descriptionController,
                              decoration: _dec('Description',
                                  helper: 'Optional short description'),
                              textInputAction: TextInputAction.next,
                            ),
                            const SizedBox(height: 24),
                            _sectionTitle(context, Icons.straighten,
                                'Units & Stock Levels'),
                            Wrap(
                              spacing: 16,
                              runSpacing: 16,
                              children: [
                                SizedBox(
                                  width: half,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      DropdownButtonFormField<String>(
                                        value: _selectedUnit,
                                        decoration: _dec('Unit of Measure *'),
                                        isExpanded: true,
                                        items: _unitOptions
                                            .map((unit) => DropdownMenuItem(
                                                  value: unit,
                                                  child: Text(
                                                    UnitConversion
                                                            .definitionFor(unit)
                                                            ?.label ??
                                                        unit,
                                                  ),
                                                ))
                                            .toList(),
                                        onChanged: (value) {
                                          setState(() {
                                            _selectedUnit = value;
                                            _unitController.text = value ?? '';
                                          });
                                        },
                                        validator: (value) =>
                                            value == null || value.isEmpty
                                                ? 'Unit is required'
                                                : null,
                                      ),
                                      if (_baseUnitHint != null)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Text(
                                            _baseUnitHint!,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _currentStockController,
                                    enabled: !isEdit,
                                    decoration: _dec(
                                      'Current Stock *',
                                      helper: isEdit
                                          ? 'Quantity is changed through Adjust Stock'
                                          : null,
                                      suffixIcon:
                                          isEdit && widget.onAdjustStock != null
                                              ? IconButton(
                                                  tooltip: 'Adjust stock',
                                                  icon: const Icon(Icons.tune),
                                                  onPressed: _openAdjustStock,
                                                )
                                              : null,
                                    ),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r"^\d*\.?\d{0,2}$"))
                                    ],
                                    validator: (value) {
                                      if (value == null ||
                                          value.trim().isEmpty) {
                                        return 'Current stock is required';
                                      }
                                      final d = double.tryParse(value);
                                      if (d == null || d < 0)
                                        return 'Enter valid stock';
                                      return null;
                                    },
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      DropdownButtonFormField<String>(
                                        value: _selectedPurchaseUnit ?? '',
                                        decoration: _dec(
                                          'Purchase Unit',
                                          helper:
                                              'How you buy this item (optional)',
                                        ),
                                        isExpanded: true,
                                        items: _purchaseUnitOptions
                                            .map((unit) => DropdownMenuItem(
                                                  value: unit,
                                                  child: Text(unit.isEmpty
                                                      ? 'None (use base unit)'
                                                      : (UnitConversion
                                                              .definitionFor(
                                                                  unit)
                                                              ?.label ??
                                                          unit)),
                                                ))
                                            .toList(),
                                        onChanged: (value) {
                                          setState(() {
                                            _selectedPurchaseUnit = value ?? '';
                                            _purchaseUnitController.text =
                                                value ?? '';
                                            final factor = double.tryParse(
                                                    _conversionFactorController
                                                        .text
                                                        .trim()) ??
                                                0;
                                            if ((value ?? '').isNotEmpty &&
                                                factor <= 0) {
                                              _conversionFactorController.text =
                                                  '1';
                                            }
                                          });
                                        },
                                      ),
                                      if (_purchaseHint != null)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 6),
                                          child: Text(
                                            _purchaseHint!,
                                            style: TextStyle(
                                              fontSize: 11,
                                              color: Theme.of(context)
                                                  .colorScheme
                                                  .onSurfaceVariant,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _conversionFactorController,
                                    enabled: (_selectedPurchaseUnit ?? '')
                                        .isNotEmpty,
                                    decoration: _dec(
                                      'Conversion Factor',
                                      helper: 'Base units per purchase unit',
                                    ),
                                    onChanged: (_) => setState(() {}),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'^\d*\.?\d*'))
                                    ],
                                    validator: (value) {
                                      final purchaseUnit =
                                          _purchaseUnitController.text.trim();
                                      if (purchaseUnit.isEmpty) return null;
                                      final parsed =
                                          double.tryParse(value?.trim() ?? '');
                                      if (parsed == null || parsed <= 0) {
                                        return 'Enter a factor greater than 0';
                                      }
                                      return null;
                                    },
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _minStockController,
                                    decoration: _dec('Min Stock *',
                                        helper: 'Low-stock alert threshold'),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'^\d*\.?\d*'))
                                    ],
                                    validator: (value) {
                                      if (value == null ||
                                          value.trim().isEmpty) {
                                        return 'Min stock is required';
                                      }
                                      final d = double.tryParse(value);
                                      if (d == null || d < 0)
                                        return 'Enter valid stock';
                                      return null;
                                    },
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _maxStockController,
                                    decoration: _dec('Max Stock',
                                        helper: 'Used for restock suggestions'),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'^\d*\.?\d*'))
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _safetyStockController,
                                    decoration: _dec('Safety Stock',
                                        helper: 'Buffer above min stock'),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'^\d*\.?\d*'))
                                    ],
                                  ),
                                ),
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _shelfLifeController,
                                    decoration: _dec(
                                      'Average Shelf Life (days)',
                                      helper:
                                          'Optional. Prefills batch expiry on purchases.',
                                    ),
                                    keyboardType: TextInputType.number,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.digitsOnly
                                    ],
                                    validator: (value) {
                                      final text = value?.trim() ?? '';
                                      if (text.isEmpty) return null;
                                      final days = int.tryParse(text);
                                      if (days == null || days <= 0) {
                                        return 'Enter days greater than 0';
                                      }
                                      return null;
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            _sectionTitle(
                                context, Icons.payments_outlined, 'Unit Cost'),
                            Wrap(
                              spacing: 16,
                              runSpacing: 16,
                              children: [
                                SizedBox(
                                  width: half,
                                  child: TextFormField(
                                    controller: _unitCostController,
                                    decoration:
                                        _dec('Unit Cost *', prefix: '₱ '),
                                    keyboardType:
                                        const TextInputType.numberWithOptions(
                                            decimal: true),
                                    inputFormatters: [
                                      FilteringTextInputFormatter.allow(
                                          RegExp(r'^\d*\.?\d*'))
                                    ],
                                    validator: (value) {
                                      if (value == null ||
                                          value.trim().isEmpty) {
                                        return 'Unit cost is required';
                                      }
                                      final d = double.tryParse(value);
                                      if (d == null || d < 0)
                                        return 'Enter valid cost';
                                      return null;
                                    },
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            TextFormField(
                              controller: _notesController,
                              decoration: _dec('Notes',
                                  helper: 'Optional internal notes'),
                              maxLines: 3,
                              minLines: 2,
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    if (isEdit)
                      TextButton.icon(
                        onPressed: _isLoading ? null : _deleteItem,
                        style: TextButton.styleFrom(
                          foregroundColor: Theme.of(context).colorScheme.error,
                        ),
                        icon: const Icon(Icons.delete_outline),
                        label: const Text('Delete Item'),
                      ),
                    const Spacer(),
                    OutlinedButton.icon(
                      onPressed:
                          _isLoading ? null : () => Navigator.of(context).pop(),
                      icon: const Icon(Icons.close),
                      label: const Text('Cancel'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _isLoading ? null : _saveItem,
                      icon: _isLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.check),
                      label: Text(isEdit ? 'Save Changes' : 'Add Item'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
