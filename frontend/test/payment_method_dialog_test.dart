import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/widgets/payment_method_dialog.dart';

void main() {
  Finder _field(String label) => find.byWidgetPredicate(
        (widget) =>
            widget is TextField && widget.decoration?.labelText == label,
      );

  // The dialog with every section shown is taller than the default 800x600
  // test surface — give the tests room so nothing is clipped off-screen.
  Future<void> _open(
    WidgetTester tester, {
    double totalAmount = 450,
    void Function(PaymentDetails? result)? onResult,
  }) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              final result = await showPaymentDetailsDialog(
                context,
                totalAmount: totalAmount,
              );
              onResult?.call(result);
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('cash: computes change and completes with tendered amount',
      (tester) async {
    PaymentDetails? result;
    await _open(tester, onResult: (r) => result = r);

    await tester.enterText(find.byType(TextField), '500');
    await tester.pump();
    expect(find.text('₱50.00'), findsOneWidget);

    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.method, 'cash');
    expect(result!.amountReceived, 500);
    expect(result!.change, 50);
    expect(result!.paymentStatus, 'paid');
    expect(result!.referenceNumber, isNull);
  });

  testWidgets('cash: insufficient amount blocks completion', (tester) async {
    PaymentDetails? result;
    await _open(tester, onResult: (r) => result = r);

    await tester.enterText(find.byType(TextField), '400');
    await tester.pump();

    // Completing stays blocked while the amount is below the order total.
    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();
    expect(result, isNull);
    expect(find.text('Finalize Order'), findsOneWidget);
  });

  testWidgets('cash: exact amount quick-fill', (tester) async {
    PaymentDetails? result;
    await _open(tester, onResult: (r) => result = r);

    await tester.tap(find.text('Exact amount'));
    await tester.pump();
    expect(find.text('₱0.00'), findsOneWidget);

    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.amountReceived, 450);
    expect(result!.change, 0);
  });

  testWidgets('gcash: records paid without reference or status inputs',
      (tester) async {
    PaymentDetails? result;
    await _open(tester, onResult: (r) => result = r);

    await tester.tap(find.text('GCash'));
    await tester.pump();

    expect(find.text('Reference Number'), findsNothing);
    expect(find.text('PAYMENT STATUS'), findsNothing);
    expect(find.byType(TextField), findsNothing);

    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.method, 'gcash');
    expect(result!.referenceNumber, isNull);
    expect(result!.paymentStatus, 'paid');
    expect(result!.amountReceived, isNull);
    expect(result!.change, isNull);
  });

  testWidgets('gcash: shows static QR panel and amount', (tester) async {
    tester.view.physicalSize = const Size(1200, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              await showPaymentDetailsDialog(
                context,
                totalAmount: 450,
                gcashConfig: const GcashPaymentConfig(
                  enabled: true,
                  accountName: 'Juan Dela Cruz',
                  accountNumber: '09170000000',
                  qrBase64: 'aGVsbG8=',
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('GCash'));
    await tester.pumpAndSettle();

    expect(find.text('Scan GCash QR'), findsOneWidget);
    expect(find.textContaining('Juan Dela Cruz'), findsOneWidget);
    expect(find.textContaining('09170000000'), findsOneWidget);
    expect(find.textContaining('Static QR'), findsOneWidget);
    expect(find.textContaining('Verify the payment in your GCash app'), findsOneWidget);
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('Reference Number'), findsNothing);
    expect(find.text('PAYMENT STATUS'), findsNothing);
  });

  testWidgets('finalize order offers only Cash and GCash', (tester) async {
    await _open(tester);

    expect(find.text('Cash'), findsOneWidget);
    expect(find.text('GCash'), findsOneWidget);
    expect(find.text('Other E-Wallet'), findsNothing);
  });

  testWidgets('cancel returns null', (tester) async {
    PaymentDetails? result;
    await _open(tester, onResult: (r) => result = r);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(result, isNull);
  });

  testWidgets(
      'finalization returns the selected table and blocks occupied tables',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    OrderFinalizationResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showOrderFinalizationDialog(
                context,
                totalAmount: 100,
                tableSelection: const OrderTableSelection(
                  enabled: true,
                  tableCount: 3,
                  occupiedTables: {2},
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    expect(find.text('Finalize Order'), findsOneWidget);
    await tester.enterText(_field('Amount Received'), '100');
    await tester.enterText(_field('Table no.'), '2');
    await tester.pump();
    expect(find.text('Table 2 is occupied'), findsOneWidget);
    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();
    expect(result, isNull);

    await tester.enterText(_field('Table no.'), '3');
    await tester.pump();
    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(result, isA<OrderFinalizationResult>());
    final finalized = result!;
    expect(finalized.tableNumber, 3);
    expect(finalized.takeoutSelected, isFalse);
    expect(finalized.payment.amountReceived, 100);
  });

  testWidgets(
      'clearable table: confirmation clears occupied table and allows order',
      (tester) async {
    final cleared = <int>[];
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    OrderFinalizationResult? finalized;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              finalized = await showOrderFinalizationDialog(
                context,
                totalAmount: 100,
                tableSelection: OrderTableSelection(
                  enabled: true,
                  tableCount: 3,
                  occupiedTables: const {2},
                  onClearTable: (table) async {
                    cleared.add(table);
                  },
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(_field('Amount Received'), '100');
    await tester.enterText(_field('Table no.'), '2');
    await tester.pumpAndSettle();

    expect(find.text('Table 2 is occupied'), findsOneWidget);
    expect(find.text('Clear Table 2?'), findsNothing);
    expect(find.text('Clear Table 2'), findsNothing);

    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(find.text('Clear Table 2?'), findsOneWidget);
    await tester.tap(find.text('Clear table'));
    await tester.pumpAndSettle();

    expect(cleared, [2]);
    expect(finalized, isNotNull);
    expect(finalized!.tableNumber, 2);
  });

  testWidgets('clearable table: cancelling confirmation keeps table blocked',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    OrderFinalizationResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showOrderFinalizationDialog(
                context,
                totalAmount: 100,
                tableSelection: OrderTableSelection(
                  enabled: true,
                  tableCount: 3,
                  occupiedTables: const {2},
                  onClearTable: (table) async {},
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(_field('Amount Received'), '100');
    await tester.enterText(_field('Table no.'), '2');
    await tester.pumpAndSettle();

    expect(find.text('Table 2 is occupied'), findsOneWidget);
    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(find.text('Clear Table 2?'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();

    expect(find.text('Table 2 is occupied'), findsOneWidget);
    expect(result, isNull);
  });

  testWidgets('clearable table: clear failure surfaces an error',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    OrderFinalizationResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showOrderFinalizationDialog(
                context,
                totalAmount: 100,
                tableSelection: OrderTableSelection(
                  enabled: true,
                  tableCount: 3,
                  occupiedTables: const {2},
                  onClearTable: (table) async {
                    throw Exception('still has an active order');
                  },
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(_field('Amount Received'), '100');
    await tester.enterText(_field('Table no.'), '2');
    await tester.pumpAndSettle();

    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear table'));
    await tester.pumpAndSettle();

    expect(
      find.text('Table 2 has incomplete orders. Complete them before clearing the table.'),
      findsOneWidget,
    );
    expect(result, isNull);
  });

  testWidgets('clearable table: incomplete orders block clear confirmation',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var clearCalled = false;
    OrderFinalizationResult? result;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () async {
              result = await showOrderFinalizationDialog(
                context,
                totalAmount: 100,
                tableSelection: OrderTableSelection(
                  enabled: true,
                  tableCount: 3,
                  occupiedTables: const {2},
                  tablesWithActiveOrders: const {2},
                  onClearTable: (table) async {
                    clearCalled = true;
                  },
                ),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(_field('Amount Received'), '100');
    await tester.enterText(_field('Table no.'), '2');
    await tester.pump();
    await tester.tap(find.text('Confirm Order'));
    await tester.pumpAndSettle();

    expect(
      find.text(
          'Table 2 has incomplete orders. Complete them before clearing the table.'),
      findsOneWidget,
    );
    expect(find.text('Clear Table 2?'), findsNothing);
    expect(clearCalled, isFalse);
    expect(result, isNull);
  });

  test('paymentMethodLabel maps stored values to display labels', () {
    expect(paymentMethodLabel('cash'), 'Cash');
    expect(paymentMethodLabel('gcash'), 'GCash');
    expect(paymentMethodLabel('other'), 'Other E-Wallet');
    // Unknown / legacy values fall back to Cash.
    expect(paymentMethodLabel(''), 'Cash');
  });
}
