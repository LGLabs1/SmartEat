import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/printer_access.dart';

void main() {
  test('admins may connect printers even when receipt printing is off', () {
    expect(
      canConnectPrinter(isAdmin: true, receiptPrintingEnabled: false),
      isTrue,
    );
  });

  test('staff may connect printers only when receipt printing is on', () {
    expect(
      canConnectPrinter(isAdmin: false, receiptPrintingEnabled: true),
      isTrue,
    );
    expect(
      canConnectPrinter(isAdmin: false, receiptPrintingEnabled: false),
      isFalse,
    );
  });

  test('admins may connect kitchen printers even when kitchen printing is off',
      () {
    expect(
      canConnectKitchenPrinter(
          isAdmin: true, kitchenPrintingEnabled: false),
      isTrue,
    );
  });

  test('staff may connect kitchen printers only when kitchen printing is on',
      () {
    expect(
      canConnectKitchenPrinter(
          isAdmin: false, kitchenPrintingEnabled: true),
      isTrue,
    );
    expect(
      canConnectKitchenPrinter(
          isAdmin: false, kitchenPrintingEnabled: false),
      isFalse,
    );
  });
}
