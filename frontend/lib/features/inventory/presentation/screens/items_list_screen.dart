import 'package:flutter/material.dart';
import '../../../../../models/inventory_item.dart';
import '../../../../../theme.dart';
import '../widgets/inventory_table.dart';
import '../widgets/purchase_dialog.dart';
import '../widgets/category_cards.dart';
import '../widgets/add_item_dialog.dart';
import '../../data/models/purchase_receipt.dart';
import '../../data/models/stock_adjustment.dart';

class ItemsListScreen extends StatefulWidget {
  final List<InventoryItem> items;
  final ValueChanged<InventoryItem> onItemTap;
  final ValueChanged<PurchaseReceipt>? onPurchase;
  final ValueChanged<StockAdjustment>? onAdjustment;
  final ValueChanged<InventoryItem>? onAddItem;
  final Future<void> Function()? onRefresh;
  final bool showAppBar;

  const ItemsListScreen({
    Key? key,
    required this.items,
    required this.onItemTap,
    this.onPurchase,
    this.onAdjustment,
    this.onAddItem,
    this.onRefresh,
    this.showAppBar = true,
  }) : super(key: key);

  @override
  State<ItemsListScreen> createState() => _ItemsListScreenState();
}

class _CategoryEmptyState extends StatelessWidget {
  final String category;
  final List<String> examples;
  final VoidCallback onAdd;
  final bool showExamples;
  const _CategoryEmptyState({required this.category, required this.examples, required this.onAdd, this.showExamples = true});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: theme.colorScheme.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.inventory_2_outlined, size: 40, color: theme.colorScheme.primary),
                const SizedBox(height: 12),
                Text('No ${category.toLowerCase()} items yet',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 8),
                Text(
                    showExamples
                        ? 'Examples: ${examples.join(', ')}.'
                        : 'Items in this view will appear here once available.',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
                const SizedBox(height: 16),
                FilledButton.icon(onPressed: onAdd, icon: const Icon(Icons.add), label: Text('Add $category item')),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ItemsListScreenState extends State<ItemsListScreen> {
  bool _showGrid = true;
  String _selectedCategory = 'All';
  String? _selectedStockStatus;

  String _normalizeCategory(String value) {
    final v = value.trim().toLowerCase();
    if (v == 'vegetables' || v == 'fruits' || v == 'vegetables & fruits' || v == 'produce') {
      return 'vegetables & fruits';
    }
    if (v == 'aromatic' || v == 'aromatics') return 'aromatics';
    return v;
  }

  String _displayCategory(String value) {
    switch (_normalizeCategory(value)) {
      case 'vegetables & fruits':
        return 'Vegetables & Fruits';
      case 'aromatics':
        return 'Aromatics';
      case 'noodles & pasta':
        return 'Noodles & Pasta';
      case 'cooking essentials':
        return 'Cooking Essentials';
      default:
        final t = value.trim();
        if (t.isEmpty) return 'Other';
        return t.split(' ').where((p) => p.isNotEmpty).map((p) => '${p[0].toUpperCase()}${p.substring(1)}').join(' ');
    }
  }

  List<String> get _defaultCategories => const [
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

  List<String> _examplesForCategory(String category) {
    switch (_normalizeCategory(category)) {
      case 'vegetables & fruits':
        return const ['Tomato', 'Onion', 'Cabbage', 'Banana', 'Calamansi'];
      case 'aromatics':
        return const ['Garlic', 'Ginger', 'Lemongrass', 'Scallion', 'Bay leaf'];
      case 'meat':
        return const ['Chicken', 'Pork', 'Beef', 'Fish', 'Shrimp'];
      case 'dairy':
        return const ['Milk', 'Butter', 'Cheese', 'Cream', 'Eggs'];
      case 'grains':
        return const ['Rice', 'Flour', 'Bread crumbs', 'Oats', 'Cornstarch'];
      case 'spices':
        return const ['Pepper', 'Paprika', 'Cumin', 'Chili flakes', 'Cinnamon'];
      case 'beverages':
        return const ['Bottled water', 'Soda', 'Juice', 'Coffee', 'Tea'];
      case 'condiments':
        return const ['Soy sauce', 'Vinegar', 'Ketchup', 'Mayonnaise', 'Fish sauce'];
      case 'seasonings':
        return const ['Salt', 'Sugar', 'MSG', 'Seasoning mix', 'Bouillon'];
      case 'noodles & pasta':
        return const ['Egg noodles', 'Rice noodles', 'Spaghetti', 'Pancit canton', 'Macaroni'];
      case 'cooking essentials':
        return const ['Cooking oil', 'Palm oil', 'Olive oil', 'Lard', 'Sesame oil'];
      default:
        return const ['Packaging', 'Disposable utensils', 'Napkins', 'Other supplies'];
    }
  }

  List<String> _getCategories() {
    final seen = <String>{};
    final result = <String>[];
    final derived = widget.items
        .map((item) => item.category.trim())
        .where((category) => category.isNotEmpty)
        .map(_displayCategory);
    for (final category in [..._defaultCategories, ...derived]) {
      final norm = _normalizeCategory(category);
      if (norm.isEmpty) continue;
      if (seen.add(norm)) result.add(_displayCategory(category));
    }
    return result;
  }

  @override
  void didUpdateWidget(covariant ItemsListScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selectedCategory != 'All' &&
        !_getCategories().any(
          (category) =>
              _normalizeCategory(category) ==
              _normalizeCategory(_selectedCategory),
        )) {
      setState(() {
        _selectedCategory = 'All';
        _selectedStockStatus = null;
      });
    }
  }

  List<InventoryItem> _filtered() {
    if (_selectedStockStatus == 'low') {
      return widget.items
          .where((i) => i.isLowStock && i.currentStock > 0)
          .toList();
    } else if (_selectedStockStatus == 'out') {
      return widget.items.where((i) => i.currentStock <= 0).toList();
    } else if (_selectedCategory == 'All') {
      return widget.items;
    }
    return widget.items
        .where(
          (i) =>
              _normalizeCategory(i.category) ==
              _normalizeCategory(_selectedCategory),
        )
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final categories = _getCategories();
    final filtered = _filtered();
    return Scaffold(
      appBar: widget.showAppBar
          ? AppBar(
              title: Text(_showGrid ? 'Inventory' : 'Inventory (List)'),
              actions: [
                IconButton(
                  icon: Icon(_showGrid ? Icons.view_list : Icons.grid_view),
                  tooltip:
                      _showGrid ? 'Switch to List View' : 'Switch to Grid View',
                  onPressed: () => setState(() => _showGrid = !_showGrid),
                ),
                if (widget.onPurchase != null)
                  IconButton(
                    icon: const Icon(Icons.add_shopping_cart),
                    tooltip: 'New Purchase',
                    onPressed: () async {
                      final r = await showDialog<PurchaseReceipt>(
                        context: context,
                        builder: (c) => const PurchaseDialog(),
                      );
                      if (r != null) widget.onPurchase!(r);
                    },
                  ),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: 'Add Item',
                  onPressed: () async {
                    final result = await showDialog<InventoryItem>(
                      context: context,
                      builder: (_) => AddItemDialog(
                        initialCategory: _selectedCategory != 'All'
                            ? _selectedCategory
                            : null,
                      ),
                    );
                    if (result != null && widget.onAddItem != null) {
                      widget.onAddItem!(result);
                    }
                  },
                ),
              ],
            )
          : null,
      body: RefreshIndicator(
        onRefresh: widget.onRefresh ?? () async {},
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: _showGrid
              ? _buildGrid(context, categories)
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Row(
                        children: [
                          TextButton.icon(
                            icon: const Icon(Icons.arrow_back),
                            label: const Text('Back to Categories'),
                            onPressed: () {
                              setState(() {
                                _showGrid = true;
                                _selectedCategory = 'All';
                                _selectedStockStatus = null;
                              });
                            },
                          ),
                          const Spacer(),
                        ],
                      ),
                    ),
                    Expanded(
                        child: filtered.isEmpty
                            ? _CategoryEmptyState(
                                category: _selectedStockStatus == 'low'
                                    ? 'Low Stock'
                                    : _selectedStockStatus == 'out'
                                        ? 'Out of Stock'
                                        : _displayCategory(_selectedCategory),
                                examples: (_selectedStockStatus != null || _selectedCategory == 'All')
                                    ? const ['Add inventory items to track stock levels']
                                    : _examplesForCategory(_selectedCategory),
                                showExamples: _selectedStockStatus == null && _selectedCategory != 'All',
                                onAdd: () async {
                                  final result = await showDialog<InventoryItem>(
                                    context: context,
                                    builder: (_) => AddItemDialog(
                                      initialCategory: (_selectedCategory != 'All' && _selectedStockStatus == null)
                                          ? _displayCategory(_selectedCategory)
                                          : null,
                                    ),
                                  );
                                  if (result != null && widget.onAddItem != null) {
                                    widget.onAddItem!(result);
                                  }
                                },
                              )
                            : InventoryTable(
                                items: filtered, onRowTap: widget.onItemTap)),
                  ],
                ),
        ),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () async {
          final result = await showDialog<InventoryItem>(
            context: context,
            builder: (_) => AddItemDialog(
              initialCategory:
                  _selectedCategory != 'All' ? _selectedCategory : null,
            ),
          );
          if (result != null && widget.onAddItem != null) {
            widget.onAddItem!(result);
          }
        },
        icon: const Icon(Icons.add),
        label: const Text('Add Item'),
      ),
    );
  }

  Widget _buildGrid(BuildContext context, List<String> categories) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final crossAxisCount = width >= 1100
            ? 4
            : width >= 800
                ? 3
                : 2;
        final cats = categories.toList();
        final lowStockItems = widget.items
            .where((i) => i.isLowStock && i.currentStock > 0)
            .toList();
        final outOfStockItems =
            widget.items.where((i) => i.currentStock <= 0).toList();
        final damagedCount = 0;
        return ListView(
          children: [
            GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: crossAxisCount == 2
                    ? 1.9
                    : crossAxisCount == 3
                        ? 2.3
                        : 2.7,
              ),
              children: [
                StockStatusCard(
                  title: 'All Inventory',
                  itemCount: widget.items.length,
                  icon: Icons.inventory_2_outlined,
                  accent: Theme.of(context).colorScheme.primary,
                  onTap: () {
                    setState(() {
                      _selectedStockStatus = 'all';
                      _selectedCategory = 'All';
                      _showGrid = false;
                    });
                  },
                ),
                StockStatusCard(
                  title: 'Low Stock',
                  itemCount: lowStockItems.length,
                  icon: Icons.warning_amber_rounded,
                  accent: Theme.of(context).colorScheme.secondary,
                  onTap: () {
                    setState(() {
                      _selectedStockStatus = 'low';
                      _selectedCategory = 'All';
                      _showGrid = false;
                    });
                  },
                ),
                StockStatusCard(
                  title: 'Out of Stock',
                  itemCount: outOfStockItems.length,
                  icon: Icons.error_outline,
                  accent: Theme.of(context).colorScheme.error,
                  onTap: () {
                    setState(() {
                      _selectedStockStatus = 'out';
                      _selectedCategory = 'All';
                      _showGrid = false;
                    });
                  },
                ),
                StockStatusCard(
                  title: 'Damaged Items',
                  itemCount: damagedCount,
                  icon: Icons.report_problem_outlined,
                  accent: AppTheme.warning,
                  onTap: () {},
                ),
              ],
            ),
            const SizedBox(height: 16),
            Divider(color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 16),
            GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
                childAspectRatio: crossAxisCount == 2
                    ? 1.9
                    : crossAxisCount == 3
                        ? 2.3
                        : 2.7,
              ),
              itemCount: cats.length,
              itemBuilder: (context, index) {
                final category = cats[index];
                final itemsInCategory = widget.items
                    .where(
                      (i) =>
                          _normalizeCategory(i.category) ==
                          _normalizeCategory(category),
                    )
                    .toList();
                final lowStockCount =
                    itemsInCategory.where((i) => i.isLowStock).length;
                return CategoryCard(
                  category: category,
                  itemCount: itemsInCategory.length,
                  lowStockCount: lowStockCount,
                  onTap: () {
                    setState(() {
                      _selectedStockStatus = null;
                      _selectedCategory = category;
                      _showGrid = false;
                    });
                  },
                );
              },
            ),
          ],
        );
      },
    );
  }
}
