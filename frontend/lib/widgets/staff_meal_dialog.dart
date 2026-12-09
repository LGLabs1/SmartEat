import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/api_service.dart';
import '../services/auth_provider.dart';
import '../theme.dart';
import '../utils/staff_utils.dart';

/// Staff meal ordering, which writes to its own `staff_meals` subcollection via
/// [ApiService.createStaffMealOrder] rather than to `orders`.
class StaffMealDialog extends StatefulWidget {
  const StaffMealDialog({Key? key}) : super(key: key);

  @override
  State<StaffMealDialog> createState() => _StaffMealDialogState();
}

class _StaffMealDialogState extends State<StaffMealDialog> {
  bool _isLoading = false;
  List<Map<String, dynamic>> _menuItems = [];
  Map<String, Map<String, dynamic>> _recipeById = {};
  Map<String, Map<String, dynamic>> _inventoryById = {};
  final Map<String, int> _selectedItems = {};
  final TextEditingController _notesController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadMenuItems();
  }

  @override
  void dispose() {
    _notesController.dispose();
    super.dispose();
  }

  List<Map<String, dynamic>> _mapList(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  Future<void> _loadMenuItems() async {
    setState(() => _isLoading = true);
    try {
      final responses = await Future.wait([
        ApiService.getMenuItems(),
        ApiService.getRecipes(),
        ApiService.getInventoryItems(),
      ]);
      final menuItems = _mapList(responses[0]['data'])
          .where((item) => item['isAvailable'] == true)
          .toList();
      final recipes = _mapList(responses[1]['data']);
      final inventory = _mapList(responses[2]['data']);
      if (!mounted) return;
      setState(() {
        _recipeById = {
          for (final recipe in recipes)
            if ((recipe['id'] ?? '').toString().trim().isNotEmpty)
              (recipe['id'] ?? '').toString().trim(): recipe,
        };
        _inventoryById = {
          for (final item in inventory)
            if ((item['id'] ?? '').toString().trim().isNotEmpty)
              (item['id'] ?? '').toString().trim(): item,
        };
        _menuItems = menuItems;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to load menu: $e')),
      );
    }
  }

  double _menuCost(Map<String, dynamic> menuItem) => staffMealUnitCost(
        menuItem,
        recipeById: _recipeById,
        inventoryById: _inventoryById,
      );

  void _updateQuantity(String itemId, int delta) {
    setState(() {
      final current = _selectedItems[itemId] ?? 0;
      final newQty = current + delta;
      if (newQty <= 0) {
        _selectedItems.remove(itemId);
      } else {
        _selectedItems[itemId] = newQty;
      }
    });
  }

  Future<void> _submitMealOrder() async {
    if (_selectedItems.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select at least one item')),
      );
      return;
    }

    setState(() => _isLoading = true);
    try {
      final user = context.read<AuthProvider>().user;
      final profile =
          await context.read<AuthProvider>().getCurrentUserProfile();

      final menuById = <String, Map<String, dynamic>>{
        for (final item in _menuItems)
          if ((item['id'] ?? '').toString().trim().isNotEmpty)
            (item['id'] ?? '').toString().trim(): item,
      };
      final items = normalizeStaffMealItems(
        _selectedItems.entries.map((entry) {
          final menuItem = _menuItems.firstWhere((i) => i['id'] == entry.key);
          return {
            'menuId': entry.key,
            'name': menuItem['name'],
            'quantity': entry.value,
            'price': menuItem['price'] ?? 0,
          };
        }),
        menuById: menuById,
        recipeById: _recipeById,
        inventoryById: _inventoryById,
      );

      await ApiService.createStaffMealOrder({
        'staffId': user?.uid,
        'staffName': profile?['firstName'] != null
            ? '${profile!['firstName']} ${profile['lastName'] ?? ''}'.trim()
            : user?.email ?? 'Unknown',
        'eateryId': profile?['eateryId'] ?? '',
        'eateryName': profile?['eateryName'] ?? '',
        'items': items,
        'notes': _notesController.text.trim(),
        'status': 'pending',
        'createdAt': DateTime.now().toIso8601String(),
      });

      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Meal order submitted successfully')),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoading = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Failed to submit order: $e')),
      );
    }
  }

  double get _totalCost {
    double total = 0;
    for (final entry in _selectedItems.entries) {
      final menuItem = _menuItems.firstWhere((i) => i['id'] == entry.key);
      total += _menuCost(menuItem) * entry.value;
    }
    return total;
  }

  @override
  Widget build(BuildContext context) {
    final categories = <String, List<Map<String, dynamic>>>{};
    for (final item in _menuItems) {
      final category = item['category'] as String? ?? 'Other';
      categories.putIfAbsent(category, () => []).add(item);
    }
    final sortedCategories = categories.keys.toList()..sort();

    return AlertDialog(
      title: const Text('Staff Meal Order'),
      content: SizedBox(
        width: 400,
        height: 500,
        child: _isLoading && _menuItems.isEmpty
            ? const Center(child: CircularProgressIndicator())
            : Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Expanded(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: sortedCategories.length,
                      itemBuilder: (context, categoryIndex) {
                        final category = sortedCategories[categoryIndex];
                        final items = categories[category]!;
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(8, 16, 8, 8),
                              child: Text(
                                category,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.sageCyan,
                                ),
                              ),
                            ),
                            ...items.map((item) {
                              final itemId = item['id'] ?? '';
                              final quantity = _selectedItems[itemId] ?? 0;
                              return ListTile(
                                dense: true,
                                title: Text(item['name'] ?? 'Unknown'),
                                subtitle: Text(
                                  'Cost: ₱${_menuCost(item).toStringAsFixed(2)}',
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      onPressed: () =>
                                          _updateQuantity(itemId, -1),
                                      icon: const Icon(
                                        Icons.remove_circle_outline,
                                        size: 20,
                                      ),
                                    ),
                                    Text('$quantity'),
                                    IconButton(
                                      onPressed: () =>
                                          _updateQuantity(itemId, 1),
                                      icon: const Icon(
                                        Icons.add_circle_outline,
                                        size: 20,
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                          ],
                        );
                      },
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    decoration: BoxDecoration(
                      border: Border(
                        top: BorderSide(
                          color: Colors.white.withValues(alpha: 0.14),
                        ),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text(
                          'Total cost:',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          '₱${_totalCost.toStringAsFixed(2)}',
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                            color: AppTheme.sageCyan,
                          ),
                        ),
                      ],
                    ),
                  ),
                  TextField(
                    controller: _notesController,
                    decoration: const InputDecoration(
                      labelText: 'Notes (optional)',
                      hintText: 'Any special requests?',
                    ),
                    maxLines: 2,
                  ),
                ],
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        ElevatedButton(
          onPressed: _isLoading ? null : _submitMealOrder,
          child: _isLoading
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Submit Order'),
        ),
      ],
    );
  }
}
