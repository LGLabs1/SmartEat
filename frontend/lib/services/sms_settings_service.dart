import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/phone_utils.dart';
import 'sms_service.dart';

class SmsSettings {
  const SmsSettings({
    this.enabled = false,
    this.alertPhone,
    this.lowStockEnabled = true,
    this.billRemindersEnabled = true,
    this.billReminderDays = 3,
    this.dailySummaryEnabled = true,
  });

  final bool enabled;
  final String? alertPhone;
  final bool lowStockEnabled;
  final bool billRemindersEnabled;
  final int billReminderDays;
  final bool dailySummaryEnabled;

  bool get hasCustomPhone => PhoneUtils.isValidPhMobile(alertPhone);

  factory SmsSettings.fromMap(Map<String, dynamic>? data) {
    final rawDays = data?['billReminderDays'];
    final days = rawDays is num
        ? rawDays.round()
        : int.tryParse(rawDays?.toString() ?? '') ?? 3;

    return SmsSettings(
      enabled: data?['enabled'] == true,
      alertPhone: PhoneUtils.normalizePhMobile(data?['alertPhone']?.toString()),
      lowStockEnabled: data?['lowStockEnabled'] != false,
      billRemindersEnabled: data?['billRemindersEnabled'] != false,
      billReminderDays: days.clamp(1, 30).toInt(),
      dailySummaryEnabled: data?['dailySummaryEnabled'] != false,
    );
  }

  SmsSettings copyWith({
    bool? enabled,
    String? alertPhone,
    bool clearAlertPhone = false,
    bool? lowStockEnabled,
    bool? billRemindersEnabled,
    int? billReminderDays,
    bool? dailySummaryEnabled,
  }) {
    return SmsSettings(
      enabled: enabled ?? this.enabled,
      alertPhone: clearAlertPhone ? null : (alertPhone ?? this.alertPhone),
      lowStockEnabled: lowStockEnabled ?? this.lowStockEnabled,
      billRemindersEnabled: billRemindersEnabled ?? this.billRemindersEnabled,
      billReminderDays: billReminderDays ?? this.billReminderDays,
      dailySummaryEnabled: dailySummaryEnabled ?? this.dailySummaryEnabled,
    );
  }
}

class SmsAdminContact {
  const SmsAdminContact({
    required this.phone,
    required this.eateryName,
    this.profilePhone,
  });

  final String? phone;
  final String eateryName;
  final String? profilePhone;

  bool get hasPhone => PhoneUtils.isValidPhMobile(phone);
  bool get hasProfilePhone => PhoneUtils.isValidPhMobile(profilePhone);
  String get maskedPhone => PhoneUtils.maskPhMobile(phone);
  String get maskedProfilePhone => PhoneUtils.maskPhMobile(profilePhone);
}

class SmsLogEntry {
  const SmsLogEntry({
    required this.type,
    required this.status,
    required this.createdAt,
    this.recipient,
    this.messagePreview,
    this.error,
  });

  final String type;
  final String status;
  final DateTime? createdAt;
  final String? recipient;
  final String? messagePreview;
  final String? error;
}

class SmsSettingsService {
  SmsSettingsService._();

  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  static DocumentReference<Map<String, dynamic>> _settingsRef(
    String eateryId,
  ) {
    return _firestore
        .collection('eateries')
        .doc(eateryId)
        .collection('settings')
        .doc('sms');
  }

  static Future<SmsSettings> loadSettings(String eateryId) async {
    final snap = await _settingsRef(eateryId).get();
    return SmsSettings.fromMap(snap.data());
  }

  static Future<void> saveSettings({
    required String eateryId,
    required SmsSettings settings,
    required String uid,
  }) async {
    await _settingsRef(eateryId).set(
      {
        'eateryId': eateryId,
        'enabled': settings.enabled,
        'alertPhone': settings.alertPhone?.trim() ?? '',
        'lowStockEnabled': settings.lowStockEnabled,
        'billRemindersEnabled': settings.billRemindersEnabled,
        'billReminderDays': settings.billReminderDays,
        'dailySummaryEnabled': settings.dailySummaryEnabled,
        'updatedBy': uid,
        'updatedAt': FieldValue.serverTimestamp(),
      },
      SetOptions(merge: true),
    );
  }

  static Future<SmsAdminContact> loadAdminContact(String eateryId) async {
    final settingsSnap = await _settingsRef(eateryId).get();
    final overridePhone = PhoneUtils.normalizePhMobile(
      settingsSnap.data()?['alertPhone']?.toString(),
    );

    final eaterySnap =
        await _firestore.collection('eateries').doc(eateryId).get();
    final eatery = eaterySnap.data() ?? const <String, dynamic>{};
    final eateryName = (eatery['name'] ?? 'SmartEat').toString().trim();
    final ownerUid = (eatery['ownerUid'] ?? '').toString().trim();

    String? profilePhone;
    if (ownerUid.isNotEmpty) {
      final userSnap = await _firestore.collection('users').doc(ownerUid).get();
      final user = userSnap.data() ?? const <String, dynamic>{};
      profilePhone = PhoneUtils.normalizePhMobile(
        (user['phone'] ?? user['phoneNumber'])?.toString(),
      );

      if (profilePhone == null) {
        final adminSnap = await _firestore
            .collection('eateries')
            .doc(eateryId)
            .collection('admin_profiles')
            .doc(ownerUid)
            .get();
        final admin = adminSnap.data() ?? const <String, dynamic>{};
        profilePhone = PhoneUtils.normalizePhMobile(
          (admin['phone'] ?? admin['phoneNumber'])?.toString(),
        );
      }
    }

    return SmsAdminContact(
      phone: overridePhone ?? profilePhone,
      eateryName: eateryName.isEmpty ? 'SmartEat' : eateryName,
      profilePhone: profilePhone,
    );
  }

  static Future<List<SmsLogEntry>> loadRecentLogs(
    String eateryId, {
    int limit = 8,
  }) async {
    final snap = await _firestore
        .collection('eateries')
        .doc(eateryId)
        .collection('sms_logs')
        .orderBy('createdAt', descending: true)
        .limit(limit)
        .get();

    return snap.docs.map((doc) {
      final data = doc.data();
      final rawCreatedAt = data['createdAt'];
      final createdAt = rawCreatedAt is Timestamp
          ? rawCreatedAt.toDate()
          : DateTime.tryParse(rawCreatedAt?.toString() ?? '');
      return SmsLogEntry(
        type: (data['type'] ?? 'sms').toString(),
        status: (data['status'] ?? 'unknown').toString(),
        createdAt: createdAt,
        recipient: data['recipient']?.toString(),
        messagePreview: data['messagePreview']?.toString(),
        error: data['error']?.toString(),
      );
    }).toList(growable: false);
  }

  static Future<String?> sendTestSms(String? eateryId) async {
    if (eateryId == null || eateryId.isEmpty) {
      throw Exception('No eatery linked');
    }
    final result = await SmsService.sendTestSms(eateryId);
    if (result.status == 'sent') {
      return result.messageId;
    }
    throw Exception(result.error ?? 'Failed to send test SMS');
  }
}
