import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'firebase_service.dart';

/// Eatery-level POS preferences, shared by all staff.
///
/// Stored on `eateries/{eateryId}/settings/pos`. Controls whether completed
/// orders print to the Bluetooth receipt printer.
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
  });

  static const String defaultReceiptFooter = 'Powered by SmartEat';
  static const int maxTableCount = 100;
  static const String defaultGridView = 'grid';
  static const String defaultListView = 'list';

  /// Master switch for the receipt printer. When enabled, the cart shows a
  /// "Print receipt" toggle and completed orders print by default.
  final bool receiptPrintingEnabled;

  /// Whether completed orders should print automatically when printing is
  /// enabled and a printer is available.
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
    );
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
  }) {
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
        'updatedBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }
}
