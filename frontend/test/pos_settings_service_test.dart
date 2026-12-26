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
    expect(PosSettings.fromMap({'defaultPosView': 'unknown'}).defaultPosView, 'grid');
  });

  test('copyWith updates only the supplied fields', () {
    const base = PosSettings(receiptPrintingEnabled: true);
    final updated = base.copyWith(
      receiptFooter: 'Visit again',
      kitchenPrintingEnabled: true,
      gcashEnabled: true,
      gcashAccountName: 'Juan',
      defaultPosView: 'list',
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
    expect(updated.copyWith(defaultPosView: 'grid').defaultPosView, 'grid');
  });
}
