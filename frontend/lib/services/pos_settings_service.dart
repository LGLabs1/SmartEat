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
    this.receiptFooter = defaultReceiptFooter,
  });

  static const String defaultReceiptFooter = 'Powered by SmartEat';

  /// Master switch for the receipt printer. When enabled, the cart shows a
  /// "Print receipt" toggle and completed orders print by default.
  final bool receiptPrintingEnabled;

  /// Whether completed orders should print automatically when printing is
  /// enabled and a printer is available.
  final bool autoPrintReceiptEnabled;

  /// Optional line printed at the bottom of every receipt.
  final String receiptFooter;

  factory PosSettings.fromMap(Map<String, dynamic>? data) {
    final footer = (data?['receiptFooter'] ?? '').toString().trim();
    return PosSettings(
      receiptPrintingEnabled: data?['receiptPrintingEnabled'] == true,
      autoPrintReceiptEnabled: data?['autoPrintReceiptEnabled'] != false,
      receiptFooter: footer.isEmpty ? defaultReceiptFooter : footer,
    );
  }

  PosSettings copyWith({
    bool? receiptPrintingEnabled,
    bool? autoPrintReceiptEnabled,
    String? receiptFooter,
  }) {
    return PosSettings(
      receiptPrintingEnabled:
          receiptPrintingEnabled ?? this.receiptPrintingEnabled,
      autoPrintReceiptEnabled:
          autoPrintReceiptEnabled ?? this.autoPrintReceiptEnabled,
      receiptFooter: receiptFooter ?? this.receiptFooter,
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
    await _settingsRef(eateryId.trim()).set(
      {
        'eateryId': eateryId.trim(),
        'receiptPrintingEnabled': settings.receiptPrintingEnabled,
        'autoPrintReceiptEnabled': settings.autoPrintReceiptEnabled,
        'receiptFooter': settings.receiptFooter.trim(),
        'updatedBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }
}
