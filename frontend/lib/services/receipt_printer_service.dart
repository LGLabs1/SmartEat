import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../utils/printer_access.dart';
import 'api_service.dart';
import 'bluetooth_printer_service.dart';
import 'firebase_service.dart';
import 'pos_settings_service.dart';
import 'printer_availability_service.dart';

class ReceiptPrintResult {
  const ReceiptPrintResult._(this.printed, [this.error]);

  final bool printed;
  final String? error;

  factory ReceiptPrintResult.success() => const ReceiptPrintResult._(true);

  factory ReceiptPrintResult.failure(String error) =>
      ReceiptPrintResult._(false, error);
}

/// Sends ESC/POS documents and receipts to configured thermal printers.
class ReceiptPrinterService {
  ReceiptPrinterService._();

  static const int defaultFeedLines = 14;
  static const int salesReceiptFeedLines = defaultFeedLines + 4;
  static const int _narrowPaperWidth = 32;
  static const int _widePaperWidth = 48;
  static Future<void> _printQueue = Future<void>.value();
  static Map<String, dynamic>? _usbStatusCache;
  static DateTime? _usbStatusCheckedAt;
  static String? _usbStatusCacheKey;

  static Future<T> _serialized<T>(Future<T> Function() action) {
    final previous = _printQueue;
    final completer = Completer<void>();
    _printQueue = completer.future;
    return previous.then((_) => action()).whenComplete(completer.complete);
  }

  static Future<Map<String, String>> _loadEateryHeader() async {
    var eateryName = '';
    var address = '';
    try {
      final eateryId = await FirebaseService.getCurrentEateryId();
      if (eateryId != null && eateryId.trim().isNotEmpty) {
        final eatery = await FirebaseService.getEatery(eateryId.trim());
        eateryName = (eatery?['name'] ?? '').toString().trim();
        address = (eatery?['address'] ?? '').toString().trim();
      }
    } catch (_) {}
    return <String, String>{'name': eateryName, 'address': address};
  }

  static int _paperWidthForMm(int paperWidthMm) =>
      paperWidthMm == 58 ? _narrowPaperWidth : _widePaperWidth;

  static bool useUsbCounterPrinter(PosSettings settings) =>
      settings.usbReceiptPrintingEnabled &&
      settings.usbPrinterApiBaseUrl.trim().isNotEmpty &&
      settings.usbCounterPrinterName.trim().isNotEmpty;

  static bool useUsbKitchenPrinter(PosSettings settings) =>
      settings.usbReceiptPrintingEnabled &&
      settings.usbPrinterApiBaseUrl.trim().isNotEmpty &&
      settings.usbKitchenPrinterName.trim().isNotEmpty;

  static String? usbPrinterNameForRole(
    PosSettings settings,
    PrinterRole role,
  ) {
    if (role == PrinterRole.counter && useUsbCounterPrinter(settings)) {
      return settings.usbCounterPrinterName;
    }
    if (role == PrinterRole.kitchen && useUsbKitchenPrinter(settings)) {
      return settings.usbKitchenPrinterName;
    }
    return null;
  }

  static Future<PrinterAvailabilityResult> counterAvailability({
    PosSettings? settings,
  }) async {
    final resolved = settings ??
        await PosSettingsService.load().catchError(
          (dynamic _) => const PosSettings(),
        );
    if (!useUsbCounterPrinter(resolved)) {
      return PrinterAvailabilityService.resolve(role: PrinterRole.counter);
    }

    return _usbPrinterAvailability(
      settings: resolved,
      printerName: resolved.usbCounterPrinterName,
      role: PrinterRole.counter,
    );
  }

  static Future<PrinterAvailabilityResult> kitchenAvailability({
    PosSettings? settings,
  }) async {
    final resolved = settings ??
        await PosSettingsService.load().catchError(
          (dynamic _) => const PosSettings(),
        );
    if (!useUsbKitchenPrinter(resolved)) {
      return PrinterAvailabilityService.resolve(role: PrinterRole.kitchen);
    }

    return _usbPrinterAvailability(
      settings: resolved,
      printerName: resolved.usbKitchenPrinterName,
      role: PrinterRole.kitchen,
    );
  }

  static Future<PrinterAvailabilityResult> _usbPrinterAvailability({
    required PosSettings settings,
    required String printerName,
    required PrinterRole role,
  }) async {
    final now = DateTime.now();
    final cacheKey = '${settings.usbPrinterApiBaseUrl}|$printerName';
    Map<String, dynamic>? status = _usbStatusCache;
    if (status == null ||
        _usbStatusCheckedAt == null ||
        _usbStatusCacheKey != cacheKey ||
        now.difference(_usbStatusCheckedAt!) > const Duration(seconds: 8)) {
      status = await ApiService.getPrinterStatus(
        baseUrl: settings.usbPrinterApiBaseUrl,
        printerName: printerName,
      );
      _usbStatusCache = status;
      _usbStatusCheckedAt = now;
      _usbStatusCacheKey = cacheKey;
    }

    final names = (status['printers'] as List?)
            ?.whereType<Map>()
            .where((entry) => entry['offline'] != true)
            .map((entry) => (entry['printer'] ?? '').toString().trim())
            .where((name) => name.isNotEmpty)
            .toSet()
            .toList() ??
        const <String>[];
    final statusPrinterName = names.isNotEmpty
        ? names.join(' + ')
        : (status['printer'] ?? '').toString().trim();

    if (status['available'] == true) {
      return PrinterAvailabilityResult(
        available: true,
        message: statusPrinterName.isEmpty
            ? 'USB ${role.label.toLowerCase()} printer is ready.'
            : '$statusPrinterName is connected via USB and ready.',
        printerName: statusPrinterName,
        role: role,
        isUsb: true,
      );
    }
    return PrinterAvailabilityResult(
      available: false,
      message: (status['reason'] ?? '').toString().trim().isEmpty
          ? 'USB ${role.label.toLowerCase()} printer is unavailable. Check the laptop backend and Wi-Fi.'
          : status['reason'].toString(),
      printerName: statusPrinterName,
      role: role,
      isUsb: true,
    );
  }

  static Future<BluetoothPrinterDevice?> _connectRole(
    PrinterRole role,
  ) async {
    final printer = await BluetoothPrinterService.loadSavedPrinter(role: role);
    if (printer == null) {
      return null;
    }
    var connected = await BluetoothPrinterService.isConnected(printer.address);
    if (!connected) {
      connected = await BluetoothPrinterService.connect(printer.address);
    }
    return connected ? printer : null;
  }

  static Future<ReceiptPrintResult> printOrder({
    required String orderId,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    required String paymentMethod,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String paymentStatus = 'paid',
    DateTime? createdAt,
    String footer = 'Powered by SmartEat',
    PrinterRole role = PrinterRole.counter,
    String? customerName,
    bool force = false,
    String? requestId,
  }) {
    return _serialized(() async {
      final settings = await PosSettingsService.load().catchError(
        (dynamic _) => const PosSettings(),
      );
      if (role == PrinterRole.counter && useUsbCounterPrinter(settings)) {
        final header = await _loadEateryHeader();
        final createdAtValue = createdAt ?? DateTime.now();
        final bytes = buildOrderReceipt(
          orderId: orderId,
          items: items,
          totalAmount: totalAmount,
          paymentMethod: paymentMethod,
          amountReceived: amountReceived,
          change: change,
          referenceNumber: referenceNumber,
          paymentStatus: paymentStatus,
          createdAt: createdAtValue,
          eateryName: header['name'] ?? '',
          address: header['address'] ?? '',
          footer: footer,
          customerName: customerName,
          paperWidthMm: settings.receiptPaperWidthMm,
          feedLines: salesReceiptFeedLines,
        );
        final receipt = <String, dynamic>{
          'orderId': orderId,
          'businessName': header['name'] ?? '',
          'address': header['address'] ?? '',
          'customerName': customerName ?? '',
          'items': items,
          'totalAmount': totalAmount,
          'paymentMethod': paymentMethod,
          'amountReceived': amountReceived,
          'change': change,
          'referenceNumber': referenceNumber ?? '',
          'paymentStatus': paymentStatus,
          'createdAt': createdAtValue.toIso8601String(),
          'footer': footer,
          'receiptType': 'receipt',
          'printerName': settings.usbCounterPrinterName,
          'paperWidthMm': settings.receiptPaperWidthMm,
          'feedLines': salesReceiptFeedLines,
          'autoCut': true,
          'data': base64Encode(bytes),
        };
        try {
          final response = await ApiService.printReceipt(
            receipt,
            baseUrl: settings.usbPrinterApiBaseUrl,
            force: force,
            requestId: requestId,
          );
          if (response['printed'] == true || response['duplicate'] == true) {
            return ReceiptPrintResult.success();
          }
          return ReceiptPrintResult.failure(
              'Receipt printer did not accept the job.');
        } catch (error) {
          return ReceiptPrintResult.failure(error.toString());
        }
      }

      final printer = await _connectRole(role);
      if (printer == null) {
        return ReceiptPrintResult.failure(
          'No ${role.label.toLowerCase()} Bluetooth printer selected. Open Settings > Receipt Printing.',
        );
      }

      final header = await _loadEateryHeader();
      final bytes = buildOrderReceipt(
        orderId: orderId,
        items: items,
        totalAmount: totalAmount,
        paymentMethod: paymentMethod,
        amountReceived: amountReceived,
        change: change,
        referenceNumber: referenceNumber,
        paymentStatus: paymentStatus,
        createdAt: createdAt ?? DateTime.now(),
        eateryName: header['name'] ?? '',
        address: header['address'] ?? '',
        footer: footer,
        paperWidthMm: settings.receiptPaperWidthMm,
        feedLines: salesReceiptFeedLines,
      );

      final printed =
          await BluetoothPrinterService.printBytes(printer.address, bytes);
      if (!printed) {
        return ReceiptPrintResult.failure(
          'Could not send the receipt to ${printer.displayName}.',
        );
      }
      return ReceiptPrintResult.success();
    });
  }

  static Future<ReceiptPrintResult> printDocument({
    required String title,
    required List<String> lines,
    String subtitle = '',
    String footer = 'Powered by SmartEat',
    DateTime? createdAt,
    PrinterRole role = PrinterRole.counter,
  }) {
    return _serialized(() async {
      final settings = await PosSettingsService.load().catchError(
        (dynamic _) => const PosSettings(),
      );
      final usbPrinterName = usbPrinterNameForRole(settings, role);
      if (usbPrinterName != null) {
        try {
          final availability = role == PrinterRole.counter
              ? await counterAvailability(settings: settings)
              : await kitchenAvailability(settings: settings);
          if (!availability.available) {
            return ReceiptPrintResult.failure(availability.message);
          }
        } catch (error) {
          return ReceiptPrintResult.failure(error.toString());
        }
      }

      final printer = usbPrinterName == null ? await _connectRole(role) : null;
      if (usbPrinterName == null && printer == null) {
        return ReceiptPrintResult.failure(
          'No ${role.label.toLowerCase()} Bluetooth printer selected. Open Settings > Receipt Printing.',
        );
      }

      final header = await _loadEateryHeader();
      final bytes = buildDocumentReceipt(
        title: title,
        lines: lines,
        subtitle: subtitle,
        footer: footer,
        createdAt: createdAt ?? DateTime.now(),
        eateryName: header['name'] ?? '',
        address: header['address'] ?? '',
        paperWidthMm: settings.receiptPaperWidthMm,
        feedLines: defaultFeedLines,
      );

      if (usbPrinterName != null) {
        try {
          final response = await ApiService.printReceipt(
            <String, dynamic>{
              'orderId': 'REPORT-${DateTime.now().microsecondsSinceEpoch}',
              'items': const <dynamic>[],
              'totalAmount': 0,
              'data': base64Encode(bytes),
              'printerName': usbPrinterName,
              'receiptType': 'report',
              'paperWidthMm': settings.receiptPaperWidthMm,
              'feedLines': defaultFeedLines,
              'autoCut': true,
            },
            baseUrl: settings.usbPrinterApiBaseUrl,
          );
          if (response['printed'] == true || response['duplicate'] == true) {
            return ReceiptPrintResult.success();
          }
          return ReceiptPrintResult.failure(
            'The ${role.label.toLowerCase()} printer did not accept the report.',
          );
        } catch (error) {
          return ReceiptPrintResult.failure(error.toString());
        }
      }

      if (printer == null) {
        return ReceiptPrintResult.failure(
            'No ${role.label.toLowerCase()} printer is connected.');
      }

      final printed =
          await BluetoothPrinterService.printBytes(printer.address, bytes);
      if (!printed) {
        return ReceiptPrintResult.failure(
          'Could not send the document to ${printer.displayName}.',
        );
      }
      return ReceiptPrintResult.success();
    });
  }

  static Future<ReceiptPrintResult> printKitchenTicket({
    required String orderId,
    required List<Map<String, dynamic>> items,
    String? tableLabel,
    bool takeout = false,
    String? notes,
    DateTime? createdAt,
  }) {
    return _serialized(() async {
      const role = PrinterRole.kitchen;
      final settings = await PosSettingsService.load().catchError(
        (dynamic _) => const PosSettings(),
      );
      if (useUsbKitchenPrinter(settings)) {
        final header = await _loadEateryHeader();
        final bytes = buildKitchenTicket(
          orderId: orderId,
          items: items,
          tableLabel: tableLabel,
          takeout: takeout,
          notes: notes,
          createdAt: createdAt ?? DateTime.now(),
          eateryName: header['name'] ?? '',
          address: header['address'] ?? '',
          paperWidthMm: settings.receiptPaperWidthMm,
          feedLines: defaultFeedLines,
        );
        try {
          final response = await ApiService.printReceipt(
            <String, dynamic>{
              'orderId': orderId,
              'items': const <dynamic>[],
              'totalAmount': 0,
              'data': base64Encode(bytes),
              'printerName': settings.usbKitchenPrinterName,
              'receiptType': 'kitchen_ticket',
              'paperWidthMm': settings.receiptPaperWidthMm,
              'feedLines': defaultFeedLines,
            },
            baseUrl: settings.usbPrinterApiBaseUrl,
          );
          if (response['printed'] == true || response['duplicate'] == true) {
            return ReceiptPrintResult.success();
          }
          return ReceiptPrintResult.failure(
            'Kitchen printer did not accept the ticket.',
          );
        } catch (error) {
          return ReceiptPrintResult.failure(error.toString());
        }
      }

      final printer = await _connectRole(role);
      if (printer == null) {
        return ReceiptPrintResult.failure(
          'No kitchen Bluetooth printer selected. Open Settings > Receipt Printing.',
        );
      }

      final header = await _loadEateryHeader();
      final bytes = buildKitchenTicket(
        orderId: orderId,
        items: items,
        tableLabel: tableLabel,
        takeout: takeout,
        notes: notes,
        createdAt: createdAt ?? DateTime.now(),
        eateryName: header['name'] ?? '',
        address: header['address'] ?? '',
        paperWidthMm: settings.receiptPaperWidthMm,
        feedLines: defaultFeedLines,
      );

      final printed =
          await BluetoothPrinterService.printBytes(printer.address, bytes);
      if (!printed) {
        return ReceiptPrintResult.failure(
          'Could not send the kitchen ticket to ${printer.displayName}.',
        );
      }
      return ReceiptPrintResult.success();
    });
  }

  static Future<ReceiptPrintResult?> autoPrintKitchenTicketIfEnabled({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> items,
    int? tableNumber,
    bool isAdmin = false,
  }) async {
    final orderId = (order['id'] ?? '').toString().trim();
    if (orderId.isEmpty) return null;

    final settings = await PosSettingsService.load().catchError(
      (dynamic _) => const PosSettings(),
    );
    if (!settings.kitchenPrintingEnabled ||
        !settings.autoPrintKitchenTicketEnabled ||
        !canManagePrinter(
            isAdmin: isAdmin, enabled: settings.kitchenPrintingEnabled)) {
      return null;
    }

    final ticketItems = items.isNotEmpty
        ? items
        : ((order['items'] as List?) ?? const <dynamic>[])
            .whereType<Map<String, dynamic>>()
            .toList();
    if (ticketItems.isEmpty) return null;

    return printKitchenTicket(
      orderId: orderId,
      items: ticketItems,
      tableLabel: tableNumber == null ? null : 'TABLE $tableNumber',
      takeout: tableNumber == null,
      notes: (order['notes'] ?? '').toString(),
    );
  }

  static Future<ReceiptPrintResult?> autoPrintCreatedOrderReceiptIfEnabled({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    String? paymentMethod,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String paymentStatus = 'paid',
    String footer = 'Powered by SmartEat',
    String? customerName,
    bool isAdmin = false,
    bool autoPrintEnabled = true,
  }) async {
    if (!autoPrintEnabled) return null;
    final orderId = (order['id'] ?? '').toString().trim();
    if (orderId.isEmpty) return null;

    final settings = await PosSettingsService.load().catchError(
      (dynamic _) => const PosSettings(),
    );
    if (!settings.receiptPrintingEnabled ||
        !settings.autoPrintReceiptEnabled ||
        !canConnectPrinter(
          isAdmin: isAdmin,
          receiptPrintingEnabled: settings.receiptPrintingEnabled,
        )) {
      return null;
    }

    final printer = await counterAvailability(settings: settings);
    if (!printer.available) {
      return ReceiptPrintResult.failure(printer.message);
    }

    return printOrder(
      orderId: orderId,
      items: items,
      totalAmount: totalAmount,
      paymentMethod:
          paymentMethod ?? (order['paymentMethod'] ?? 'cash').toString(),
      amountReceived:
          amountReceived ?? (order['amountReceived'] as num?)?.toDouble(),
      change: change ?? (order['change'] as num?)?.toDouble(),
      referenceNumber:
          referenceNumber ?? (order['referenceNumber'] ?? '').toString(),
      paymentStatus: paymentStatus,
      footer: settings.receiptFooter.trim().isEmpty
          ? footer
          : settings.receiptFooter,
      customerName:
          customerName ?? (order['customerName'] ?? '').toString().trim(),
    );
  }

  static Uint8List buildDocumentReceipt({
    required String title,
    required List<String> lines,
    DateTime? createdAt,
    String subtitle = '',
    String footer = 'Powered by SmartEat',
    String eateryName = '',
    String address = '',
    int paperWidthMm = PosSettings.defaultReceiptPaperWidthMm,
    int feedLines = defaultFeedLines,
  }) {
    final builder = BytesBuilder();
    final paperWidth = _paperWidthForMm(paperWidthMm);

    void add(List<int> bytes) => builder.add(bytes);
    void line(String value) => add(ascii.encode('${_ascii(value)}\n'));
    void divider() => line('-' * paperWidth);

    add([0x1B, 0x40]);
    add([0x1B, 0x74, 0x00]);

    add([0x1B, 0x61, 0x01]);
    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x11]);
    final header = eateryName.isEmpty ? 'SMARTEAT' : eateryName.toUpperCase();
    for (final part in _wrap(_ascii(header), paperWidth ~/ 2)) {
      line(part);
    }
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);

    if (address.trim().isNotEmpty) {
      for (final part in _wrap(_ascii(address.trim()), paperWidth)) {
        line(part);
      }
    }

    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x01]);
    for (final part in _wrap(_ascii(title.trim().toUpperCase()), paperWidth)) {
      line(part);
    }
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);

    if (subtitle.trim().isNotEmpty) {
      for (final part in _wrap(_ascii(subtitle.trim()), paperWidth)) {
        line(part);
      }
    }
    line('Date: ${_formatDateTime(createdAt ?? DateTime.now())}');
    line('');
    add([0x1B, 0x61, 0x00]);
    divider();

    for (final rawLine in lines) {
      if (rawLine == _documentDivider) {
        divider();
        continue;
      }
      final section = rawLine.startsWith(_documentSection)
          ? rawLine.substring(_documentSection.length)
          : null;
      if (section != null) {
        add([0x1B, 0x45, 0x01]);
        for (final part in _wrap(_ascii(section.trim()), paperWidth)) {
          line(part);
        }
        add([0x1B, 0x45, 0x00]);
        continue;
      }
      for (final part in _wrap(_ascii(rawLine), paperWidth)) {
        line(part);
      }
    }

    divider();
    add([0x1B, 0x61, 0x01]);
    if (footer.trim().isNotEmpty) {
      for (final part in _wrap(_ascii(footer.trim()), paperWidth)) {
        line(part);
      }
    }
    add([0x1B, 0x64, feedLines.clamp(0, 30).toInt()]);
    add([0x1D, 0x56, 0x42, 0x00]);
    return builder.toBytes();
  }

  static const String documentDivider = '---';
  static const String documentSection = '## ';
  static const String _documentDivider = documentDivider;
  static const String _documentSection = documentSection;

  static Uint8List buildOrderReceipt({
    required String orderId,
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    required String paymentMethod,
    required DateTime createdAt,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String paymentStatus = 'paid',
    String eateryName = '',
    String address = '',
    String footer = 'Powered by SmartEat',
    String? customerName,
    int paperWidthMm = PosSettings.defaultReceiptPaperWidthMm,
    int feedLines = salesReceiptFeedLines,
  }) {
    final builder = BytesBuilder();
    final paperWidth = _paperWidthForMm(paperWidthMm);

    void add(List<int> bytes) => builder.add(bytes);
    void line(String value) => add(ascii.encode('${_ascii(value)}\n'));

    void twoColumn(String left, String right) {
      final leftText = _ascii(left);
      final rightText = _ascii(right);
      if (rightText.length >= paperWidth) {
        line(rightText);
        return;
      }
      if (leftText.length + rightText.length + 1 <= paperWidth) {
        line('$leftText'
            '${' ' * (paperWidth - leftText.length - rightText.length)}'
            '$rightText');
      } else {
        line(leftText);
        line('${' ' * (paperWidth - rightText.length)}$rightText');
      }
    }

    void divider() => line('-' * paperWidth);

    // Initialize, select PC437, and reset any previous formatting.
    add([0x1B, 0x40]);
    add([0x1B, 0x74, 0x00]);

    add([0x1B, 0x61, 0x01]);
    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x11]);
    final header = eateryName.isEmpty ? 'SMARTEAT' : eateryName.toUpperCase();
    for (final part in _wrap(_ascii(header), paperWidth ~/ 2)) {
      line(part);
    }
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);

    if (address.isNotEmpty) {
      for (final part in _wrap(_ascii(address), paperWidth)) {
        line(part);
      }
    }
    line('SALES RECEIPT');
    line('');
    add([0x1B, 0x61, 0x00]);

    final shortId = orderId.trim();
    line('Order #${shortId.length <= 8 ? shortId : shortId.substring(0, 8)}');
    line('Date: ${_formatDateTime(createdAt)}');
    final customer = (customerName ?? '').trim();
    if (customer.isNotEmpty) {
      for (final part in _wrap(_ascii('Customer: $customer'), paperWidth)) {
        line(part);
      }
    }
    divider();

    for (final item in items) {
      final name = (item['name'] ?? 'Item').toString().trim();
      final qty = _asInt(item['quantity']);
      final price = _asDouble(item['price']);
      final subtotal =
          item['subtotal'] != null ? _asDouble(item['subtotal']) : price * qty;
      for (final part in _wrap(_ascii(name), paperWidth)) {
        line(part);
      }
      twoColumn(
        '  ${qty}x ${_money(price)}',
        _money(subtotal),
      );
    }

    divider();
    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x01]);
    twoColumn('TOTAL', _money(totalAmount));
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);

    line('Payment: ${_paymentLabel(paymentMethod)}');
    if (paymentStatus.toLowerCase() != 'paid') {
      line('Status: ${paymentStatus.toUpperCase()}');
    }
    if (amountReceived != null) {
      twoColumn('Amount Received', _money(amountReceived));
    }
    if (change != null) {
      twoColumn('Change', _money(change));
    }
    final reference = (referenceNumber ?? '').trim();
    if (reference.isNotEmpty) {
      for (final part in _wrap('Ref: $reference', paperWidth)) {
        line(part);
      }
    }

    line('');
    add([0x1B, 0x61, 0x01]);
    line('Thank you!');
    final footerText = footer.trim();
    if (footerText.isNotEmpty) {
      for (final part in _wrap(_ascii(footerText), paperWidth)) {
        line(part);
      }
    }

    // Feed enough paper for the cutter and cut.
    add([0x1B, 0x64, feedLines.clamp(0, 30).toInt()]);
    add([0x1D, 0x56, 0x42, 0x00]);

    return builder.toBytes();
  }

  static Uint8List buildKitchenTicket({
    required String orderId,
    required List<Map<String, dynamic>> items,
    required DateTime createdAt,
    String? tableLabel,
    bool takeout = false,
    String? notes,
    String eateryName = '',
    String address = '',
    int paperWidthMm = PosSettings.defaultReceiptPaperWidthMm,
    int feedLines = defaultFeedLines,
  }) {
    final builder = BytesBuilder();
    final paperWidth = _paperWidthForMm(paperWidthMm);

    void add(List<int> bytes) => builder.add(bytes);
    void line(String value) => add(ascii.encode('${_ascii(value)}\n'));
    void divider() => line('-' * paperWidth);

    add([0x1B, 0x40]);
    add([0x1B, 0x74, 0x00]);

    add([0x1B, 0x61, 0x01]);
    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x11]);
    final header = eateryName.isEmpty ? 'SMARTEAT' : eateryName.toUpperCase();
    for (final part in _wrap(_ascii(header), paperWidth ~/ 2)) {
      line(part);
    }
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);

    if (address.trim().isNotEmpty) {
      for (final part in _wrap(_ascii(address.trim()), paperWidth)) {
        line(part);
      }
    }

    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x01]);
    line('KITCHEN TICKET');
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);
    line('');
    add([0x1B, 0x61, 0x00]);

    final shortId = orderId.trim();
    line('Order #${shortId.length <= 8 ? shortId : shortId.substring(0, 8)}');
    line('Date: ${_formatDateTime(createdAt)}');
    divider();

    final destinationText = (tableLabel ?? '').trim();
    final destination = destinationText.toUpperCase();
    final prefix = takeout ||
            destinationText.isEmpty ||
            destination.startsWith('TABLE') ||
            destination.startsWith('TAKEOUT')
        ? ''
        : 'TABLE ';
    final destinationLine =
        takeout || destinationText.isEmpty ? 'TAKEOUT' : '$prefix$destination';
    add([0x1B, 0x45, 0x01]);
    add([0x1D, 0x21, 0x01]);
    for (final part in _wrap(_ascii(destinationLine), paperWidth)) {
      line(part);
    }
    add([0x1D, 0x21, 0x00]);
    add([0x1B, 0x45, 0x00]);
    divider();

    for (final item in items) {
      final name = (item['name'] ?? 'Item').toString().trim();
      final qty = _asInt(item['quantity']);
      final label = '[ ] ${qty}x ${name.isEmpty ? 'Item' : name}';
      final wrapped = _wrap(_ascii(label), paperWidth);
      for (var i = 0; i < wrapped.length; i++) {
        line(i == 0 ? wrapped[i] : '  ${wrapped[i]}');
      }
      final itemNote = _itemNote(item);
      if (itemNote.isNotEmpty) {
        for (final part in _wrap('  * ${_ascii(itemNote)}', paperWidth)) {
          line(part);
        }
      }
    }

    final orderNotes = (notes ?? '').trim();
    if (orderNotes.isNotEmpty) {
      divider();
      add([0x1B, 0x45, 0x01]);
      line('NOTES:');
      add([0x1B, 0x45, 0x00]);
      for (final part in _wrap(_ascii(orderNotes), paperWidth)) {
        line(part);
      }
    }

    divider();
    line('');
    add([0x1B, 0x64, feedLines.clamp(0, 30).toInt()]);
    add([0x1D, 0x56, 0x42, 0x00]);
    return builder.toBytes();
  }

  static String _itemNote(Map<String, dynamic> item) {
    for (final key in ['notes', 'note', 'modifiers', 'specialInstructions']) {
      final value = (item[key] ?? '').toString().trim();
      if (value.isNotEmpty) return value;
    }
    return '';
  }

  static int _asInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    return int.tryParse((value ?? '').toString()) ?? 0;
  }

  static double _asDouble(dynamic value) {
    if (value is num) return value.toDouble();
    return double.tryParse((value ?? '').toString()) ?? 0.0;
  }

  static String _money(double value) => 'PHP ${value.toStringAsFixed(2)}';

  static String _paymentLabel(String method) {
    switch (method.trim().toLowerCase()) {
      case 'gcash':
        return 'GCash';
      case 'other':
        return 'Other E-Wallet';
      default:
        return 'Cash';
    }
  }

  static String _formatDateTime(DateTime value) {
    final hour =
        value.hour > 12 ? value.hour - 12 : (value.hour == 0 ? 12 : value.hour);
    final minute = value.minute.toString().padLeft(2, '0');
    final period = value.hour >= 12 ? 'PM' : 'AM';
    final month = value.month.toString().padLeft(2, '0');
    final day = value.day.toString().padLeft(2, '0');
    return '$month/$day/${value.year} $hour:$minute $period';
  }

  static String _ascii(String value) {
    const replacements = <String, String>{
      '₱': 'PHP ',
      '–': '-',
      '—': '-',
      '•': '*',
      '“': '"',
      '”': '"',
      '‘': "'",
      '’': "'",
      '…': '...',
      'ñ': 'n',
      'Ñ': 'N',
      'á': 'a',
      'à': 'a',
      'ä': 'a',
      'â': 'a',
      'é': 'e',
      'è': 'e',
      'ë': 'e',
      'ê': 'e',
      'í': 'i',
      'ì': 'i',
      'ï': 'i',
      'î': 'i',
      'ó': 'o',
      'ò': 'o',
      'ö': 'o',
      'ô': 'o',
      'ú': 'u',
      'ù': 'u',
      'ü': 'u',
      'û': 'u',
      'Á': 'A',
      'À': 'A',
      'Ä': 'A',
      'Â': 'A',
      'É': 'E',
      'È': 'E',
      'Ë': 'E',
      'Ê': 'E',
      'Í': 'I',
      'Ì': 'I',
      'Ï': 'I',
      'Î': 'I',
      'Ó': 'O',
      'Ò': 'O',
      'Ö': 'O',
      'Ô': 'O',
      'Ú': 'U',
      'Ù': 'U',
      'Ü': 'U',
      'Û': 'U',
    };

    final buffer = StringBuffer();
    for (final rune in value.runes) {
      final char = String.fromCharCodes([rune]);
      final replacement = replacements[char];
      if (replacement != null) {
        buffer.write(replacement);
      } else if (rune >= 32 && rune <= 126) {
        buffer.write(char);
      } else if (rune == 10 || rune == 13 || rune == 9) {
        buffer.write(' ');
      } else {
        buffer.write('?');
      }
    }
    return buffer.toString();
  }

  static List<String> _wrap(String value, int width) {
    final words = value.split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final lines = <String>[];
    var current = '';

    for (final word in words) {
      if (word.length > width) {
        if (current.isNotEmpty) {
          lines.add(current);
          current = '';
        }
        for (var i = 0; i < word.length; i += width) {
          lines.add(word.substring(
              i, i + width > word.length ? word.length : i + width));
        }
        continue;
      }
      if (current.isEmpty) {
        current = word;
      } else if (current.length + 1 + word.length <= width) {
        current = '$current $word';
      } else {
        lines.add(current);
        current = word;
      }
    }

    if (current.isNotEmpty) lines.add(current);
    return lines.isEmpty ? const [''] : lines;
  }
}
