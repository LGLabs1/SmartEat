import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/pos_settings_service.dart';

void main() {
  test('defaults keep auto-print on and use the SmartEat footer', () {
    const settings = PosSettings();
    expect(settings.receiptPrintingEnabled, isFalse);
    expect(settings.autoPrintReceiptEnabled, isTrue);
    expect(settings.receiptFooter, 'Powered by SmartEat');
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
      'receiptFooter': '  Salamat!  ',
    });

    expect(settings.receiptPrintingEnabled, isTrue);
    expect(settings.autoPrintReceiptEnabled, isFalse);
    expect(settings.receiptFooter, 'Salamat!');
  });

  test('copyWith updates only the supplied fields', () {
    const base = PosSettings(receiptPrintingEnabled: true);
    final updated = base.copyWith(receiptFooter: 'Visit again');

    expect(updated.receiptPrintingEnabled, isTrue);
    expect(updated.autoPrintReceiptEnabled, isTrue);
    expect(updated.receiptFooter, 'Visit again');
  });
}
