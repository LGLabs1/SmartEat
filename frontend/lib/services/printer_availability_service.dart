import 'bluetooth_printer_service.dart';

class PrinterAvailabilityResult {
  const PrinterAvailabilityResult({
    required this.available,
    required this.message,
    this.printerName = '',
    this.role = PrinterRole.counter,
    this.isUsb = false,
  });

  final bool available;
  final String message;
  final String printerName;
  final PrinterRole role;
  final bool isUsb;

  Map<String, dynamic> toMap() => <String, dynamic>{
        'available': available,
        'message': message,
        'printerName': printerName,
        'role': role.name,
        'isUsb': isUsb,
      };
}

class PrinterAvailabilityService {
  PrinterAvailabilityService._();

  static Future<PrinterAvailabilityResult> resolve({
    PrinterRole role = PrinterRole.counter,
  }) async {
    final roleName = role.label.toLowerCase();
    BluetoothPrinterDevice? printer;
    try {
      printer = await BluetoothPrinterService.loadSavedPrinter(role: role);
    } catch (_) {
      return PrinterAvailabilityResult(
        available: false,
        message: 'Could not read the saved printer. Check app storage access.',
        role: role,
      );
    }

    if (printer == null || printer.address.trim().isEmpty) {
      return PrinterAvailabilityResult(
        available: false,
        message: 'No $roleName printer selected. Connect one from the cart.',
        role: role,
      );
    }

    final printerName = printer.displayName;
    final availability = await BluetoothPrinterService.getAvailability();
    switch (availability) {
      case BluetoothPrinterAvailability.disabled:
        return PrinterAvailabilityResult(
          available: false,
          message:
              'Bluetooth is off. Turn it on and reconnect the $roleName printer.',
          printerName: printerName,
          role: role,
        );
      case BluetoothPrinterAvailability.permissionDenied:
        return PrinterAvailabilityResult(
          available: false,
          message:
              'Bluetooth permission denied. Allow nearby devices access in Settings.',
          printerName: printerName,
          role: role,
        );
      case BluetoothPrinterAvailability.unsupported:
        return PrinterAvailabilityResult(
          available: false,
          message: 'Bluetooth printing is not supported on this device.',
          printerName: printerName,
          role: role,
        );
      case BluetoothPrinterAvailability.enabled:
        break;
    }

    final connected =
        await BluetoothPrinterService.isConnected(printer.address);
    if (!connected) {
      return PrinterAvailabilityResult(
        available: false,
        message:
            '$printerName is disconnected. Turn it on and reconnect the $roleName printer from the cart.',
        printerName: printerName,
        role: role,
      );
    }

    return PrinterAvailabilityResult(
      available: true,
      message: '$printerName is connected and ready.',
      printerName: printerName,
      role: role,
    );
  }
}
