import 'bluetooth_printer_service.dart';

class PrinterAvailabilityResult {
  const PrinterAvailabilityResult({
    required this.available,
    required this.message,
    this.printerName = '',
  });

  final bool available;
  final String message;
  final String printerName;

  Map<String, dynamic> toMap() => <String, dynamic>{
        'available': available,
        'message': message,
        'printerName': printerName,
      };
}

class PrinterAvailabilityService {
  PrinterAvailabilityService._();

  static Future<PrinterAvailabilityResult> resolve() async {
    BluetoothPrinterDevice? printer;
    try {
      printer = await BluetoothPrinterService.loadSavedPrinter();
    } catch (_) {
      return const PrinterAvailabilityResult(
        available: false,
        message: 'Could not read the saved printer. Check app storage access.',
      );
    }

    if (printer == null || printer.address.trim().isEmpty) {
      return const PrinterAvailabilityResult(
        available: false,
        message: 'No printer selected. Connect one from the cart.',
      );
    }

    final printerName = printer.displayName;
    final availability = await BluetoothPrinterService.getAvailability();
    switch (availability) {
      case BluetoothPrinterAvailability.disabled:
        return PrinterAvailabilityResult(
          available: false,
          message: 'Bluetooth is off. Turn it on and reconnect from the cart.',
          printerName: printerName,
        );
      case BluetoothPrinterAvailability.permissionDenied:
        return PrinterAvailabilityResult(
          available: false,
          message:
              'Bluetooth permission denied. Allow nearby devices access in Settings.',
          printerName: printerName,
        );
      case BluetoothPrinterAvailability.unsupported:
        return PrinterAvailabilityResult(
          available: false,
          message: 'Bluetooth printing is not supported on this device.',
          printerName: printerName,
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
            '$printerName is disconnected. Turn it on and reconnect it from the cart.',
        printerName: printerName,
      );
    }

    return PrinterAvailabilityResult(
      available: true,
      message: 'Printer is connected and ready.',
      printerName: printerName,
    );
  }
}
