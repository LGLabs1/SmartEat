import 'package:flutter/material.dart';

import '../services/bluetooth_printer_service.dart';
import '../services/printer_availability_service.dart';
import '../services/receipt_printer_service.dart';

class ReportPrinterPicker {
  ReportPrinterPicker._();

  static Future<PrinterRole?> choose(BuildContext context) async {
    late final List<PrinterAvailabilityResult> printers;
    try {
      printers = await Future.wait<PrinterAvailabilityResult>([
        ReceiptPrinterService.counterAvailability(),
        ReceiptPrinterService.kitchenAvailability(),
      ]);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Could not check printer availability: $error')),
        );
      }
      return null;
    }

    if (!context.mounted) return null;
    final activePrinters =
        printers.where((printer) => printer.available).toList();
    if (activePrinters.isEmpty) {
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('No active thermal printers'),
          content: const Text(
            'Connect or enable a printer in Settings > Receipt Printing, then try again.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return null;
    }

    return showDialog<PrinterRole>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Choose report printer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: activePrinters.map((printer) {
            final transport = printer.isUsb ? 'USB' : 'Bluetooth';
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                printer.isUsb ? Icons.usb : Icons.bluetooth,
              ),
              title: Text('${printer.role.label} printer'),
              subtitle: Text('${printer.printerName} · $transport'),
              onTap: () => Navigator.of(dialogContext).pop(printer.role),
            );
          }).toList(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
  }
}
