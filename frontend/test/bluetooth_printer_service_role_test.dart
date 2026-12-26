import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smarteat/services/bluetooth_printer_service.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  test('saves counter and kitchen printers independently', () async {
    await BluetoothPrinterService.savePrinter(
      const BluetoothPrinterDevice(address: 'AA:BB', name: 'Counter'),
      role: PrinterRole.counter,
    );
    await BluetoothPrinterService.savePrinter(
      const BluetoothPrinterDevice(address: 'CC:DD', name: 'Kitchen'),
      role: PrinterRole.kitchen,
    );

    final saved = await BluetoothPrinterService.loadAllSavedPrinters();
    expect(saved[PrinterRole.counter]?.address, 'AA:BB');
    expect(saved[PrinterRole.counter]?.displayName, 'Counter');
    expect(saved[PrinterRole.kitchen]?.address, 'CC:DD');
    expect(saved[PrinterRole.kitchen]?.displayName, 'Kitchen');
  });

  test('migrates the legacy single printer to the counter role', () async {
    SharedPreferences.setMockInitialValues({
      BluetoothPrinterService.counterAddressKey: '',
      'bluetooth_printer_address': '11:22',
      'bluetooth_printer_name': 'Legacy Printer',
    });

    final counter =
        await BluetoothPrinterService.loadSavedPrinter(role: PrinterRole.counter);
    final kitchen =
        await BluetoothPrinterService.loadSavedPrinter(role: PrinterRole.kitchen);

    expect(counter?.address, '11:22');
    expect(counter?.displayName, 'Legacy Printer');
    expect(kitchen, isNull);
  });

  test('clearing one role keeps the other printer saved', () async {
    await BluetoothPrinterService.savePrinter(
      const BluetoothPrinterDevice(address: 'AA:BB', name: 'Counter'),
      role: PrinterRole.counter,
    );
    await BluetoothPrinterService.savePrinter(
      const BluetoothPrinterDevice(address: 'CC:DD', name: 'Kitchen'),
      role: PrinterRole.kitchen,
    );

    await BluetoothPrinterService.clearSavedPrinter(role: PrinterRole.kitchen);

    expect(
        (await BluetoothPrinterService.loadSavedPrinter(role: PrinterRole.counter))
            ?.address,
        'AA:BB');
    expect(
        await BluetoothPrinterService.loadSavedPrinter(role: PrinterRole.kitchen),
        isNull);
  });
}
