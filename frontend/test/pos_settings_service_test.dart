import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/pos_settings_service.dart';

void main() {
  test('defaults keep auto-print on and use the SmartEat footer', () {
    const settings = PosSettings();
    expect(settings.receiptPrintingEnabled, isFalse);
    expect(settings.autoPrintReceiptEnabled, isTrue);
    expect(settings.kitchenPrintingEnabled, isFalse);
    expect(settings.autoPrintKitchenTicketEnabled, isTrue);
    expect(settings.receiptFooter, 'Powered by SmartEat');
    expect(settings.gcashEnabled, isFalse);
    expect(settings.gcashAccountName, '');
    expect(settings.gcashAccountNumber, '');
    expect(settings.gcashQrBase64, '');
    expect(settings.defaultPosView, 'grid');
    expect(settings.isDefaultListView, isFalse);
    expect(settings.usbReceiptPrintingEnabled, isTrue);
    expect(settings.usbPrinterApiBaseUrl, isNotEmpty);
    expect(settings.usbCounterPrinterName, 'RP30A_1');
    expect(settings.usbKitchenPrinterName, 'RP30A_2');
    expect(settings.receiptPaperWidthMm, 80);
    expect(settings.orderAutoVoidAfterHours, 24);
    expect(settings.orderAutoVoidWarningMinutes, 60);
  });

  test('fromMap treats a missing or blank footer as the default', () {
    expect(PosSettings.fromMap(null).receiptFooter, 'Powered by SmartEat');
    expect(
      PosSettings.fromMap({'receiptFooter': '   '}).receiptFooter,
      'Powered by SmartEat',
    );
  });

  test('fromMap preserves explicit receipt settings', () {
    final settings = PosSettings.fromMap({
      'receiptPrintingEnabled': true,
      'autoPrintReceiptEnabled': false,
      'kitchenPrintingEnabled': true,
      'autoPrintKitchenTicketEnabled': false,
      'receiptFooter': '  Salamat!  ',
      'gcashEnabled': true,
      'gcashAccountName': '  Juan  ',
      'gcashAccountNumber': ' 09170000000 ',
      'gcashQrBase64': '  abc123  ',
      'defaultPosView': ' LIST ',
      'usbReceiptPrintingEnabled': false,
      'usbPrinterApiBaseUrl': '  http://192.168.1.42:3000/api  ',
      'usbCounterPrinterName': '  Counter USB  ',
      'usbKitchenPrinterName': ' Kitchen USB ',
      'receiptPaperWidthMm': 58,
      'orderAutoVoidAfterHours': 12,
      'orderAutoVoidWarningMinutes': 30,
    });

    expect(settings.receiptPrintingEnabled, isTrue);
    expect(settings.autoPrintReceiptEnabled, isFalse);
    expect(settings.kitchenPrintingEnabled, isTrue);
    expect(settings.autoPrintKitchenTicketEnabled, isFalse);
    expect(settings.receiptFooter, 'Salamat!');
    expect(settings.gcashEnabled, isTrue);
    expect(settings.gcashAccountName, 'Juan');
    expect(settings.gcashAccountNumber, '09170000000');
    expect(settings.gcashQrBase64, 'abc123');
    expect(settings.defaultPosView, 'list');
    expect(settings.isDefaultListView, isTrue);
    expect(settings.usbReceiptPrintingEnabled, isFalse);
    expect(settings.usbPrinterApiBaseUrl, 'http://192.168.1.42:3000/api');
    expect(settings.usbCounterPrinterName, 'Counter USB');
    expect(settings.usbKitchenPrinterName, 'Kitchen USB');
    expect(settings.receiptPaperWidthMm, 58);
    expect(settings.orderAutoVoidAfterHours, 12);
    expect(settings.orderAutoVoidWarningMinutes, 30);
    expect(PosSettings.fromMap({'defaultPosView': 'unknown'}).defaultPosView,
        'grid');
  });

  test('fromMap upgrades the previous default printer backend address', () {
    final settings = PosSettings.fromMap({
      'usbPrinterApiBaseUrl': 'http://192.168.1.28:3000/api/',
    });

    expect(
      settings.usbPrinterApiBaseUrl,
      'http://192.168.1.37:3000/api',
    );
  });

  test('copyWith updates only the supplied fields', () {
    const base = PosSettings(receiptPrintingEnabled: true);
    final updated = base.copyWith(
      receiptFooter: 'Visit again',
      kitchenPrintingEnabled: true,
      gcashEnabled: true,
      gcashAccountName: 'Juan',
      defaultPosView: 'list',
      usbCounterPrinterName: 'Counter USB',
      usbKitchenPrinterName: 'Kitchen USB',
      receiptPaperWidthMm: 58,
      orderAutoVoidAfterHours: 8,
      orderAutoVoidWarningMinutes: 15,
    );

    expect(updated.receiptPrintingEnabled, isTrue);
    expect(updated.autoPrintReceiptEnabled, isTrue);
    expect(updated.kitchenPrintingEnabled, isTrue);
    expect(updated.autoPrintKitchenTicketEnabled, isTrue);
    expect(updated.receiptFooter, 'Visit again');
    expect(updated.gcashEnabled, isTrue);
    expect(updated.gcashAccountName, 'Juan');
    expect(updated.gcashAccountNumber, '');
    expect(updated.defaultPosView, 'list');
    expect(updated.usbCounterPrinterName, 'Counter USB');
    expect(updated.usbKitchenPrinterName, 'Kitchen USB');
    expect(updated.receiptPaperWidthMm, 58);
    expect(updated.orderAutoVoidAfterHours, 8);
    expect(updated.orderAutoVoidWarningMinutes, 15);
    expect(updated.copyWith(defaultPosView: 'grid').defaultPosView, 'grid');
    expect(
      updated.copyWith(orderAutoVoidAfterHours: 1).orderAutoVoidWarningMinutes,
      15,
    );
  });

  test('unsupported paper widths fall back to 80 mm', () {
    expect(
      PosSettings.fromMap({'receiptPaperWidthMm': 18}).receiptPaperWidthMm,
      80,
    );
    expect(
      const PosSettings().copyWith(receiptPaperWidthMm: 18).receiptPaperWidthMm,
      80,
    );
  });

  test('normalizes invalid auto-void settings safely', () {
    final settings = PosSettings.fromMap({
      'orderAutoVoidAfterHours': 0,
      'orderAutoVoidWarningMinutes': 20000,
    });

    expect(settings.orderAutoVoidAfterHours, 1);
    expect(settings.orderAutoVoidWarningMinutes, 60);
  });
}
