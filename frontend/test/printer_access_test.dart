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
}
