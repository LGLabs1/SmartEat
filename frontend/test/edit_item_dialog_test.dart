import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/features/inventory/presentation/widgets/add_item_dialog.dart';
import 'package:smarteat/models/inventory_item.dart';

void main() {
  testWidgets('edit mode prefills item details and locks stock quantity',
      (tester) async {
    final item = InventoryItem(
      id: 'item-7',
      name: 'Tomato',
      category: 'Vegetables',
      currentStock: 12.5,
      unit: 'kg',
      minStock: 4,
      unitCost: 25,
      sellingPrice: 40,
      supplier: 'Farm Co',
      shelfLifeDays: 5,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AddItemDialog(initialItem: item),
        ),
      ),
    );

    expect(find.text('Edit Inventory Item'), findsOneWidget);
    expect(find.text('Save Changes'), findsOneWidget);
    expect(find.text('Delete Item'), findsOneWidget);
    final stockValue = find.byWidgetPredicate(
      (widget) => widget is EditableText && widget.controller.text == '12.50',
    );
    final stockField = tester.widget<TextField>(
      find.ancestor(of: stockValue, matching: find.byType(TextField)),
    );
    expect(stockField.enabled, isFalse);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is EditableText && widget.controller.text == '5',
      ),
      findsOneWidget,
    );
  });

  testWidgets('inventory form omits menu and replenishment settings',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AddItemDialog(),
        ),
      ),
    );

    expect(find.text('Delete Item'), findsNothing);
    expect(find.text('SKU / Barcode'), findsNothing);
    expect(find.text('Reorder Point'), findsNothing);
    expect(find.text('Lead Time (days)'), findsNothing);
    expect(find.text('Selling Price'), findsNothing);
    expect(find.text('Consumption Mode *'), findsNothing);
    expect(find.text('Supplier'), findsNothing);

    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();

    expect(find.text('Condiments'), findsOneWidget);
    expect(find.text('Seasonings'), findsOneWidget);
    expect(find.text('Noodles & Pasta'), findsOneWidget);
    expect(find.text('Cooking Essentials'), findsOneWidget);
    expect(find.text('Fruits'), findsOneWidget);
  });

  testWidgets('deleting an item requires confirmation and notifies caller',
      (tester) async {
    final item = InventoryItem(
      id: 'item-7',
      name: 'Tomato',
      category: 'Vegetables',
      currentStock: 12.5,
      unit: 'kg',
      minStock: 4,
      unitCost: 25,
    );
    var deleteCalls = 0;
    var deleted = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<InventoryItem>(
                context: context,
                builder: (_) => AddItemDialog(
                  initialItem: item,
                  onDeleteItem: (_) async {
                    deleteCalls++;
                  },
                  onItemDeleted: () => deleted = true,
                ),
              ),
              child: const Text('Open edit'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Item'));
    await tester.pumpAndSettle();

    expect(find.text('Delete inventory item?'), findsOneWidget);
    expect(deleteCalls, 0);
    expect(deleted, isFalse);

    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(deleteCalls, 1);
    expect(deleted, isTrue);
    expect(find.text('Edit Inventory Item'), findsNothing);
  });

  testWidgets('delete failures are shown and keep the edit dialog open',
      (tester) async {
    final item = InventoryItem(
      id: 'item-7',
      name: 'Tomato',
      category: 'Vegetables',
      currentStock: 12.5,
      unit: 'kg',
      minStock: 4,
      unitCost: 25,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog<InventoryItem>(
                context: context,
                builder: (_) => AddItemDialog(
                  initialItem: item,
                  onDeleteItem: (_) async {
                    throw StateError('permission denied');
                  },
                ),
              ),
              child: const Text('Open edit'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete Item'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();

    expect(find.text('Failed to delete item: Bad state: permission denied'),
        findsOneWidget);
    expect(find.text('Edit Inventory Item'), findsOneWidget);
  });
}
