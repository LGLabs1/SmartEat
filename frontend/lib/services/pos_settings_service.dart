import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'firebase_service.dart';

/// Eatery-level POS preferences, shared by all staff.
///
/// Stored on `eateries/{eateryId}/settings/pos`. Controls receipt, kitchen
/// ticket, and POS display behavior shared by staff.
class PosSettings {
  const PosSettings({
    this.receiptPrintingEnabled = false,
    this.autoPrintReceiptEnabled = true,
    this.kitchenPrintingEnabled = false,
    this.autoPrintKitchenTicketEnabled = true,
    this.receiptFooter = defaultReceiptFooter,
    this.tableSelectionEnabled = false,
    this.tableCount = 0,
    this.gcashEnabled = false,
    this.gcashAccountName = '',
    this.gcashAccountNumber = '',
    this.gcashQrBase64 = '',
    this.defaultPosView = defaultGridView,
    this.usbReceiptPrintingEnabled = defaultUsbReceiptPrintingEnabled,
    this.usbPrinterApiBaseUrl = defaultUsbPrinterApiBaseUrl,
    this.usbCounterPrinterName = defaultUsbCounterPrinterName,
    this.usbKitchenPrinterName = defaultUsbKitchenPrinterName,
    this.receiptPaperWidthMm = defaultReceiptPaperWidthMm,
    this.orderAutoVoidAfterHours = defaultOrderAutoVoidAfterHours,
    this.orderAutoVoidWarningMinutes = defaultOrderAutoVoidWarningMinutes,
  });

  static const String defaultReceiptFooter = 'Powered by SmartEat';
  static const int maxTableCount = 100;
  static const String defaultGridView = 'grid';
  static const String defaultListView = 'list';
  static const bool defaultUsbReceiptPrintingEnabled = true;
  static const String defaultUsbPrinterApiBaseUrl = String.fromEnvironment(
    'SMARTEAT_PRINTER_API_BASE_URL',
    defaultValue: 'http://192.168.1.37:3000/api',
  );
  static const String _previousDefaultUsbPrinterApiBaseUrl =
      'http://192.168.1.28:3000/api';
  static const String defaultUsbCounterPrinterName = 'RP30A_1';
  static const String defaultUsbKitchenPrinterName = 'RP30A_2';
  static const int defaultReceiptPaperWidthMm = 80;
  static const List<int> supportedReceiptPaperWidthsMm = <int>[58, 80];
  static const int defaultOrderAutoVoidAfterHours = 24;
  static const int defaultOrderAutoVoidWarningMinutes = 60;
  static const int maxOrderAutoVoidAfterHours = 168;
  static const int maxOrderAutoVoidWarningMinutes = 10080;

  /// Master switch that allows customer receipt printing from the POS.
  final bool receiptPrintingEnabled;

  /// Whether receipts print automatically on order creation or completion.
  final bool autoPrintReceiptEnabled;

  /// Master switch for the kitchen printer. When enabled, staff can connect a
  /// kitchen printer and orders print tickets as they are created.
  final bool kitchenPrintingEnabled;

  /// Whether kitchen tickets should print automatically on order creation.
  final bool autoPrintKitchenTicketEnabled;

  /// Optional line printed at the bottom of every receipt.
  final String receiptFooter;

  /// Enables dine-in table selection in POS before order creation.
  final bool tableSelectionEnabled;

  /// Number of physical tables available for selection (1..N).
  final int tableCount;

  /// Shows the eatery's static GCash QR/details at checkout (manual confirmation).
  final bool gcashEnabled;
  final String gcashAccountName;
  final String gcashAccountNumber;

  /// Base64-encoded QR image (compressed). Stored in Firestore (no Storage).
  final String gcashQrBase64;

  /// Eatery-wide default POS catalog view (`'grid'` or `'list'`).
  final String defaultPosView;

  /// Sends counter receipts and kitchen tickets to USB printers connected to
  /// the backend laptop instead of the device's Bluetooth printers.
  final bool usbReceiptPrintingEnabled;

  /// Base URL of the backend on the laptop with the USB printer.
  final String usbPrinterApiBaseUrl;

  /// Installed USB printer assigned to customer receipts.
  final String usbCounterPrinterName;

  /// Installed USB printer assigned to kitchen tickets.
  final String usbKitchenPrinterName;

  /// Paper roll width used to format receipts, reports, and kitchen tickets.
  final int receiptPaperWidthMm;

  /// Maximum age of an active order before it is automatically voided.
  final int orderAutoVoidAfterHours;

  /// How long before automatic voiding to warn staff.
  final int orderAutoVoidWarningMinutes;

  bool get isDefaultListView => defaultPosView == defaultListView;

  static String normalizeDefaultPosView(dynamic value) =>
      value?.toString().trim().toLowerCase() == defaultListView
          ? defaultListView
          : defaultGridView;

  static int normalizeTableCount(dynamic value) {
    final count =
        value is num ? value.toInt() : int.tryParse((value ?? '').toString());
    if (count == null || count <= 0) return 0;
    if (count > maxTableCount) return maxTableCount;
    return count;
  }

  factory PosSettings.fromMap(Map<String, dynamic>? data) {
    final footer = (data?['receiptFooter'] ?? '').toString().trim();
    final orderAutoVoidAfterHours = normalizeOrderAutoVoidAfterHours(
      data?['orderAutoVoidAfterHours'],
    );
    return PosSettings(
      receiptPrintingEnabled: data?['receiptPrintingEnabled'] == true,
      autoPrintReceiptEnabled: data?['autoPrintReceiptEnabled'] != false,
      kitchenPrintingEnabled: data?['kitchenPrintingEnabled'] == true,
      autoPrintKitchenTicketEnabled:
          data?['autoPrintKitchenTicketEnabled'] != false,
      receiptFooter: footer.isEmpty ? defaultReceiptFooter : footer,
      tableSelectionEnabled: data?['tableSelectionEnabled'] == true,
      tableCount: normalizeTableCount(data?['tableCount']),
      gcashEnabled: data?['gcashEnabled'] == true,
      gcashAccountName: (data?['gcashAccountName'] ?? '').toString().trim(),
      gcashAccountNumber: (data?['gcashAccountNumber'] ?? '').toString().trim(),
      gcashQrBase64: (data?['gcashQrBase64'] ?? '').toString().trim(),
      defaultPosView: normalizeDefaultPosView(data?['defaultPosView']),
      usbReceiptPrintingEnabled: data?['usbReceiptPrintingEnabled'] != false,
      usbPrinterApiBaseUrl: normalizeUsbPrinterApiBaseUrl(
        data?['usbPrinterApiBaseUrl'],
      ),
      usbCounterPrinterName: normalizeUsbPrinterName(
        data?['usbCounterPrinterName'],
        defaultUsbCounterPrinterName,
      ),
      usbKitchenPrinterName: normalizeUsbPrinterName(
        data?['usbKitchenPrinterName'],
        defaultUsbKitchenPrinterName,
      ),
      receiptPaperWidthMm:
          normalizeReceiptPaperWidthMm(data?['receiptPaperWidthMm']),
      orderAutoVoidAfterHours: orderAutoVoidAfterHours,
      orderAutoVoidWarningMinutes: normalizeOrderAutoVoidWarningMinutes(
        data?['orderAutoVoidWarningMinutes'],
        maxMinutes: orderAutoVoidAfterHours * 60,
      ),
    );
  }

  static int _normalizeBoundedInt(
    dynamic value, {
    required int fallback,
    required int maximum,
  }) {
    final parsed =
        value is num ? value.toInt() : int.tryParse((value ?? '').toString());
    if (parsed == null) return fallback;
    return parsed.clamp(1, maximum).toInt();
  }

  static int normalizeOrderAutoVoidAfterHours(dynamic value) =>
      _normalizeBoundedInt(
        value,
        fallback: defaultOrderAutoVoidAfterHours,
        maximum: maxOrderAutoVoidAfterHours,
      );

  static int normalizeOrderAutoVoidWarningMinutes(
    dynamic value, {
    int maxMinutes = maxOrderAutoVoidWarningMinutes,
  }) {
    final normalized = _normalizeBoundedInt(
      value,
      fallback: defaultOrderAutoVoidWarningMinutes,
      maximum: maxOrderAutoVoidWarningMinutes,
    );
    return normalized.clamp(1, maxMinutes).toInt();
  }

  static int normalizeReceiptPaperWidthMm(dynamic value) {
    final width =
        value is num ? value.toInt() : int.tryParse((value ?? '').toString());
    return supportedReceiptPaperWidthsMm.contains(width)
        ? width!
        : defaultReceiptPaperWidthMm;
  }

  static String normalizeUsbPrinterName(dynamic value, String fallback) {
    final name = (value ?? '').toString().trim();
    return name.isEmpty ? fallback : name;
  }

  static String normalizeUsbPrinterApiBaseUrl(dynamic value) {
    final raw = (value ?? '').toString().trim();
    final withoutTrailingSlash = raw.replaceFirst(RegExp(r'/+$'), '');
    if (withoutTrailingSlash.isEmpty ||
        withoutTrailingSlash == _previousDefaultUsbPrinterApiBaseUrl) {
      return defaultUsbPrinterApiBaseUrl;
    }
    return raw;
  }

  PosSettings copyWith({
    bool? receiptPrintingEnabled,
    bool? autoPrintReceiptEnabled,
    bool? kitchenPrintingEnabled,
    bool? autoPrintKitchenTicketEnabled,
    String? receiptFooter,
    bool? tableSelectionEnabled,
    int? tableCount,
    bool? gcashEnabled,
    String? gcashAccountName,
    String? gcashAccountNumber,
    String? gcashQrBase64,
    String? defaultPosView,
    bool? usbReceiptPrintingEnabled,
    String? usbPrinterApiBaseUrl,
    String? usbCounterPrinterName,
    String? usbKitchenPrinterName,
    int? receiptPaperWidthMm,
    int? orderAutoVoidAfterHours,
    int? orderAutoVoidWarningMinutes,
  }) {
    final nextAutoVoidAfterHours = orderAutoVoidAfterHours == null
        ? this.orderAutoVoidAfterHours
        : normalizeOrderAutoVoidAfterHours(orderAutoVoidAfterHours);
    return PosSettings(
      receiptPrintingEnabled:
          receiptPrintingEnabled ?? this.receiptPrintingEnabled,
      autoPrintReceiptEnabled:
          autoPrintReceiptEnabled ?? this.autoPrintReceiptEnabled,
      kitchenPrintingEnabled:
          kitchenPrintingEnabled ?? this.kitchenPrintingEnabled,
      autoPrintKitchenTicketEnabled:
          autoPrintKitchenTicketEnabled ?? this.autoPrintKitchenTicketEnabled,
      receiptFooter: receiptFooter ?? this.receiptFooter,
      tableSelectionEnabled:
          tableSelectionEnabled ?? this.tableSelectionEnabled,
      tableCount: tableCount == null
          ? this.tableCount
          : normalizeTableCount(tableCount),
      gcashEnabled: gcashEnabled ?? this.gcashEnabled,
      gcashAccountName: gcashAccountName ?? this.gcashAccountName,
      gcashAccountNumber: gcashAccountNumber ?? this.gcashAccountNumber,
      gcashQrBase64: gcashQrBase64 ?? this.gcashQrBase64,
      defaultPosView: defaultPosView == null
          ? this.defaultPosView
          : normalizeDefaultPosView(defaultPosView),
      usbReceiptPrintingEnabled:
          usbReceiptPrintingEnabled ?? this.usbReceiptPrintingEnabled,
      usbPrinterApiBaseUrl: usbPrinterApiBaseUrl == null
          ? this.usbPrinterApiBaseUrl
          : normalizeUsbPrinterApiBaseUrl(usbPrinterApiBaseUrl),
      usbCounterPrinterName: usbCounterPrinterName == null
          ? this.usbCounterPrinterName
          : normalizeUsbPrinterName(
              usbCounterPrinterName,
              defaultUsbCounterPrinterName,
            ),
      usbKitchenPrinterName: usbKitchenPrinterName == null
          ? this.usbKitchenPrinterName
          : normalizeUsbPrinterName(
              usbKitchenPrinterName,
              defaultUsbKitchenPrinterName,
            ),
      receiptPaperWidthMm: receiptPaperWidthMm == null
          ? this.receiptPaperWidthMm
          : normalizeReceiptPaperWidthMm(receiptPaperWidthMm),
      orderAutoVoidAfterHours: nextAutoVoidAfterHours,
      orderAutoVoidWarningMinutes: orderAutoVoidWarningMinutes == null
          ? normalizeOrderAutoVoidWarningMinutes(
              this.orderAutoVoidWarningMinutes,
              maxMinutes: nextAutoVoidAfterHours * 60,
            )
          : normalizeOrderAutoVoidWarningMinutes(
              orderAutoVoidWarningMinutes,
              maxMinutes: nextAutoVoidAfterHours * 60,
            ),
    );
  }
}

class PosSettingsService {
  PosSettingsService._();

  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  static DocumentReference<Map<String, dynamic>> _settingsRef(String eateryId) {
    return _firestore
        .collection('eateries')
        .doc(eateryId)
        .collection('settings')
        .doc('pos');
  }

  /// Loads the eatery's POS settings, falling back to defaults when the
  /// document (or eatery) is missing.
  static Future<PosSettings> load() async {
    final eateryId = await FirebaseService.getCurrentEateryId();
    if (eateryId == null || eateryId.trim().isEmpty) {
      return const PosSettings();
    }
    final snap = await _settingsRef(eateryId.trim()).get();
    return PosSettings.fromMap(snap.data());
  }

  static Stream<PosSettings> watch() async* {
    final eateryId = await FirebaseService.getCurrentEateryId();
    if (eateryId == null || eateryId.trim().isEmpty) {
      yield const PosSettings();
      return;
    }

    yield* _settingsRef(eateryId.trim())
        .snapshots()
        .map((snapshot) => PosSettings.fromMap(snapshot.data()));
  }

  static Future<void> save(PosSettings settings) async {
    final eateryId = await FirebaseService.getCurrentEateryId();
    if (eateryId == null || eateryId.trim().isEmpty) {
      throw Exception('No eatery linked');
    }
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final normalizedTableCount =
        PosSettings.normalizeTableCount(settings.tableCount);
    await _settingsRef(eateryId.trim()).set(
      {
        'eateryId': eateryId.trim(),
        'receiptPrintingEnabled': settings.receiptPrintingEnabled,
        'autoPrintReceiptEnabled': settings.autoPrintReceiptEnabled,
        'kitchenPrintingEnabled': settings.kitchenPrintingEnabled,
        'autoPrintKitchenTicketEnabled': settings.autoPrintKitchenTicketEnabled,
        'receiptFooter': settings.receiptFooter.trim(),
        'tableSelectionEnabled': settings.tableSelectionEnabled,
        'tableCount': settings.tableSelectionEnabled ? normalizedTableCount : 0,
        'gcashEnabled': settings.gcashEnabled,
        'gcashAccountName': settings.gcashAccountName.trim(),
        'gcashAccountNumber': settings.gcashAccountNumber.trim(),
        'gcashQrBase64': settings.gcashQrBase64.trim(),
        'defaultPosView': PosSettings.normalizeDefaultPosView(
          settings.defaultPosView,
        ),
        'usbReceiptPrintingEnabled': settings.usbReceiptPrintingEnabled,
        'usbPrinterApiBaseUrl': PosSettings.normalizeUsbPrinterApiBaseUrl(
            settings.usbPrinterApiBaseUrl),
        'usbCounterPrinterName': PosSettings.normalizeUsbPrinterName(
          settings.usbCounterPrinterName,
          PosSettings.defaultUsbCounterPrinterName,
        ),
        'usbKitchenPrinterName': PosSettings.normalizeUsbPrinterName(
          settings.usbKitchenPrinterName,
          PosSettings.defaultUsbKitchenPrinterName,
        ),
        'receiptPaperWidthMm': PosSettings.normalizeReceiptPaperWidthMm(
          settings.receiptPaperWidthMm,
        ),
        'orderAutoVoidAfterHours': PosSettings.normalizeOrderAutoVoidAfterHours(
          settings.orderAutoVoidAfterHours,
        ),
        'orderAutoVoidWarningMinutes':
            PosSettings.normalizeOrderAutoVoidWarningMinutes(
          settings.orderAutoVoidWarningMinutes,
          maxMinutes: settings.orderAutoVoidAfterHours * 60,
        ),
        'updatedBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }
}
