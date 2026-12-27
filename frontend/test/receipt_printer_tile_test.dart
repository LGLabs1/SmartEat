import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/widgets/pos/receipt_printer_tile.dart';

void main() {
  testWidgets('shows the connected printer name and Change action',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReceiptPrinterTile(
            printerName: 'BT-58 Printer',
            connected: true,
            onSetup: () {},
          ),
        ),
      ),
    );

    expect(find.text('BT-58 Printer'), findsOneWidget);
    expect(find.text('Connected via Bluetooth'), findsOneWidget);
    expect(find.text('Change'), findsOneWidget);
  });

  testWidgets('shows Connect when no printer is saved', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReceiptPrinterTile(
            printerName: '',
            connected: false,
            onSetup: () {},
          ),
        ),
      ),
    );

    expect(find.text('Receipt printer'), findsOneWidget);
    expect(find.text('No Bluetooth printer connected'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('shows a USB printer as its own role without Bluetooth setup',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReceiptPrinterTile(
            roleLabel: 'Kitchen printer',
            printerName: 'RP30A_2',
            connected: true,
            connectionType: 'USB',
          ),
        ),
      ),
    );

    expect(find.text('Kitchen printer: RP30A_2'), findsOneWidget);
    expect(find.text('Connected via USB'), findsOneWidget);
    expect(find.text('Connect'), findsNothing);
    expect(find.text('Change'), findsNothing);
  });

  testWidgets('fires the setup callback', (tester) async {
    var tapped = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReceiptPrinterTile(
            printerName: 'BT-58 Printer',
            connected: true,
            onSetup: () => tapped = true,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Change'));
    expect(tapped, isTrue);
  });
}
