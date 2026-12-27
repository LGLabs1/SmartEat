import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/bluetooth_printer_service.dart';
import 'package:smarteat/services/pos_settings_service.dart';
import 'package:smarteat/services/receipt_printer_service.dart';

void main() {
  String textOf(List<int> bytes) => latin1.decode(bytes);

  test('builds an ESC/POS receipt with header, items, total, and cut', () {
    final bytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'A1B2C3D4E5',
      items: [
        {
          'name': 'Chicken Rice',
          'quantity': 2,
          'price': 50.0,
          'subtotal': 100.0
        },
      ],
      totalAmount: 100,
      paymentMethod: 'cash',
      amountReceived: 200,
      change: 100,
      paymentStatus: 'paid',
      createdAt: DateTime(2026, 11, 16, 14, 5),
      eateryName: 'SmartEat Kitchen',
      address: '123 Main St',
      customerName: 'Juan Dela Cruz',
    );

    final text = textOf(bytes);

    expect(bytes.sublist(0, 2), [0x1B, 0x40]);
    expect(bytes.sublist(bytes.length - 7),
        [0x1B, 0x64, 0x12, 0x1D, 0x56, 0x42, 0x00]);
    expect(text, contains('SMARTEAT KITCHEN'));
    expect(text, contains('123 Main St'));
    expect(text, contains('Order #A1B2C3D4'));
    expect(text, contains('Customer: Juan Dela Cruz'));
    expect(text, contains('Chicken Rice'));
    expect(text, contains('2x PHP 50.00'));
    expect(text, contains('PHP 100.00'));
    expect(text, isNot(contains('Cashier:')));
    expect(text, contains('Payment: Cash'));
    expect(text, contains('Amount Received'));
    expect(text, contains('Change'));
    expect(text, contains('Thank you!'));
    expect(text, contains('Powered by SmartEat'));
  });

  test('uses a custom receipt footer when provided', () {
    final bytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'X3',
      items: [
        {'name': 'Water', 'quantity': 1, 'price': 20, 'subtotal': 20},
      ],
      totalAmount: 20,
      paymentMethod: 'cash',
      createdAt: DateTime(2026, 1, 2, 3, 4),
      footer: 'Salamat! Visit us again.',
    );

    final text = textOf(bytes);
    expect(text, contains('Salamat! Visit us again.'));
    expect(text, isNot(contains('Powered by SmartEat')));
  });

  test('omits the footer line when it is blank', () {
    final bytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'X4',
      items: [
        {'name': 'Water', 'quantity': 1, 'price': 20, 'subtotal': 20},
      ],
      totalAmount: 20,
      paymentMethod: 'cash',
      createdAt: DateTime(2026, 1, 2, 3, 4),
      footer: '   ',
    );

    final text = textOf(bytes);
    expect(text, contains('Thank you!'));
    expect(text, isNot(contains('Powered by SmartEat')));
  });

  test('sanitizes non-ASCII characters for the printer code page', () {
    final bytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'X1',
      items: [
        {'name': 'Café ñ', 'quantity': 1, 'price': 10, 'subtotal': 10},
      ],
      totalAmount: 10,
      paymentMethod: 'gcash',
      referenceNumber: '₱12345',
      paymentStatus: 'pending',
      createdAt: DateTime(2026, 1, 2, 3, 4),
      eateryName: 'Café Ñ',
    );

    final text = textOf(bytes);

    expect(text, contains('CAFE N'));
    expect(text, contains('Cafe n'));
    expect(text, contains('PHP 12345'));
    expect(text, contains('Status: PENDING'));
    expect(text, isNot(contains('₱')));
  });

  test('does not include a cashier line', () {
    final bytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'X2',
      items: [
        {'name': 'Water', 'quantity': 1, 'price': 20, 'subtotal': 20},
      ],
      totalAmount: 20,
      paymentMethod: 'cash',
      createdAt: DateTime(2026, 1, 2, 3, 4),
    );

    expect(textOf(bytes), isNot(contains('Cashier:')));
  });

  test('formats receipts for the selected paper width and feeds after footer',
      () {
    final wideBytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'WIDTH-1',
      items: const [],
      totalAmount: 0,
      paymentMethod: 'cash',
      createdAt: DateTime(2026, 1, 2),
    );
    final narrowBytes = ReceiptPrinterService.buildOrderReceipt(
      orderId: 'WIDTH-1',
      items: const [],
      totalAmount: 0,
      paymentMethod: 'cash',
      createdAt: DateTime(2026, 1, 2),
      paperWidthMm: 58,
    );

    expect(textOf(wideBytes).split('\n'), contains('-' * 48));
    expect(textOf(narrowBytes).split('\n'), contains('-' * 32));
    expect(wideBytes.sublist(wideBytes.length - 7),
        [0x1B, 0x64, 0x12, 0x1D, 0x56, 0x42, 0x00]);
  });

  test('builds printable documents with sections and dividers', () {
    final bytes = ReceiptPrinterService.buildDocumentReceipt(
      title: 'Inventory Report',
      subtitle: 'Summary',
      lines: [
        'Generated: Nov 23, 2026',
        '${ReceiptPrinterService.documentSection}KEY METRICS',
        'Health score: 92/100',
        ReceiptPrinterService.documentDivider,
        'Low stock: 2',
      ],
      footer: 'SmartEat Inventory',
      createdAt: DateTime(2026, 11, 23, 9, 5),
      eateryName: 'Café Ñ',
      address: '123 Main St',
    );

    final text = textOf(bytes);
    final dividerCount = text.split('\n').where((l) => l == '-' * 48).length;

    expect(bytes.sublist(0, 2), [0x1B, 0x40]);
    expect(bytes.sublist(bytes.length - 7),
        [0x1B, 0x64, 0x0E, 0x1D, 0x56, 0x42, 0x00]);
    expect(text, contains('CAFE N'));
    expect(text, contains('123 Main St'));
    expect(text, contains('INVENTORY REPORT'));
    expect(text, contains('Summary'));
    expect(text, contains('KEY METRICS'));
    expect(text, isNot(contains('##')));
    expect(text, contains('Health score: 92/100'));
    expect(text, contains('Low stock: 2'));
    expect(text, contains('SmartEat Inventory'));
    expect(dividerCount, greaterThanOrEqualTo(2));
  });

  test('report documents follow the configured thermal paper width', () {
    final wideBytes = ReceiptPrinterService.buildDocumentReceipt(
      title: 'Financial Report',
      lines: const ['Revenue: PHP 100.00'],
      paperWidthMm: 80,
    );
    final narrowBytes = ReceiptPrinterService.buildDocumentReceipt(
      title: 'Financial Report',
      lines: const ['Revenue: PHP 100.00'],
      paperWidthMm: 58,
    );

    expect(textOf(wideBytes).split('\n'), contains('-' * 48));
    expect(textOf(narrowBytes).split('\n'), contains('-' * 32));
    expect(wideBytes.sublist(wideBytes.length - 7),
        [0x1B, 0x64, 0x0E, 0x1D, 0x56, 0x42, 0x00]);
    expect(narrowBytes.sublist(narrowBytes.length - 7),
        [0x1B, 0x64, 0x0E, 0x1D, 0x56, 0x42, 0x00]);
  });

  test('selects the role-assigned USB printer for report printing', () {
    const settings = PosSettings(
      usbReceiptPrintingEnabled: true,
      usbCounterPrinterName: 'Counter USB',
      usbKitchenPrinterName: 'Kitchen USB',
    );

    expect(
      ReceiptPrinterService.usbPrinterNameForRole(
        settings,
        PrinterRole.counter,
      ),
      'Counter USB',
    );
    expect(
      ReceiptPrinterService.usbPrinterNameForRole(
        settings,
        PrinterRole.kitchen,
      ),
      'Kitchen USB',
    );
    expect(
      ReceiptPrinterService.usbPrinterNameForRole(
        settings.copyWith(usbReceiptPrintingEnabled: false),
        PrinterRole.counter,
      ),
      isNull,
    );
  });

  test('builds a kitchen ticket with destination and items but no prices', () {
    final bytes = ReceiptPrinterService.buildKitchenTicket(
      orderId: 'A1B2C3D4E5',
      items: [
        {
          'name': 'Chicken Rice',
          'quantity': 2,
          'price': 50.0,
          'notes': 'No onions',
        },
      ],
      tableLabel: 'TABLE 5',
      takeout: false,
      notes: 'Extra sauce',
      createdAt: DateTime(2026, 11, 16, 14, 5),
      eateryName: 'SmartEat Kitchen',
    );

    final text = textOf(bytes);

    expect(bytes.sublist(0, 2), [0x1B, 0x40]);
    expect(bytes.sublist(bytes.length - 7),
        [0x1B, 0x64, 0x0E, 0x1D, 0x56, 0x42, 0x00]);
    expect(text, contains('SMARTEAT KITCHEN'));
    expect(text, contains('KITCHEN TICKET'));
    expect(text, contains('Order #A1B2C3D4'));
    expect(text, contains('TABLE 5'));
    expect(text, contains('[ ] 2x Chicken Rice'));
    expect(text, contains('* No onions'));
    expect(text, contains('NOTES:'));
    expect(text, contains('Extra sauce'));
    expect(text, isNot(contains('PHP')));
    expect(text, isNot(contains('Payment:')));
    expect(text, isNot(contains('TOTAL')));
    expect(text, isNot(contains('Thank you!')));
  });

  test('kitchen ticket marks takeout and sanitizes merged table labels', () {
    final bytes = ReceiptPrinterService.buildKitchenTicket(
      orderId: 'ORD99',
      items: [
        {'name': 'Cafe au lait', 'quantity': 1},
      ],
      tableLabel: '2+3+4 (main: 2)',
      createdAt: DateTime(2026, 11, 16, 9, 5),
    );

    final text = textOf(bytes);
    expect(text, contains('TABLE 2+3+4 (MAIN: 2)'));
    expect(text, isNot(contains('TAKEOUT')));

    final takeoutBytes = ReceiptPrinterService.buildKitchenTicket(
      orderId: 'ORD100',
      items: [
        {'name': 'Water', 'quantity': 1},
      ],
      takeout: true,
      createdAt: DateTime(2026, 11, 16, 9, 5),
    );
    expect(textOf(takeoutBytes), contains('TAKEOUT'));
  });

  test('skips created-order auto receipt printing when disabled', () async {
    expect(
      await ReceiptPrinterService.autoPrintCreatedOrderReceiptIfEnabled(
        order: {'id': 'ORD-1'},
        items: const [],
        totalAmount: 100,
        autoPrintEnabled: false,
      ),
      isNull,
    );
    expect(
      await ReceiptPrinterService.autoPrintCreatedOrderReceiptIfEnabled(
        order: const <String, dynamic>{},
        items: const [],
        totalAmount: 100,
      ),
      isNull,
    );
  });
}
