import 'package:cloud_firestore/cloud_firestore.dart';

import '../utils/attendance_utils.dart';

class StaffShiftGate {
  static const String staffNeedsTimeInMessage =
      'Time in required before creating or completing orders.';

  static const String notOnDutyOrderMessage =
      'You are not on duty. Time in from your Profile before creating or completing orders.';

  static bool isStaffRole(String? role) =>
      (role ?? '').trim().toLowerCase() == 'staff';

  static bool isPrivilegedRole(String? role) {
    final normalized = (role ?? '').trim().toLowerCase();
    return normalized == 'admin' ||
        normalized == 'manager' ||
        normalized == 'owner';
  }

  static bool isTimeInRequiredError(Object error) {
    final text = error.toString().toLowerCase();
    return text.contains('time in required') ||
        text.contains(staffNeedsTimeInMessage.toLowerCase());
  }

  static Future<Map<String, dynamic>?> findOpenShift({
    required FirebaseFirestore db,
    required String eateryId,
    required String uid,
    DateTime? now,
  }) async {
    final normalizedEateryId = eateryId.trim();
    final normalizedUid = uid.trim();
    if (normalizedEateryId.isEmpty || normalizedUid.isEmpty) return null;

    final current = now ?? DateTime.now();
    final dayKeys = List.generate(
      3,
      (offset) => attendanceYmd(
        attendanceDateOnly(current).subtract(Duration(days: offset)),
      ),
    );
    final snapshots = await Future.wait(
      dayKeys.map(
        (dateKey) => db
            .collection('eateries')
            .doc(normalizedEateryId)
            .collection('staff_attendance')
            .where('date', isEqualTo: dateKey)
            .get(),
      ),
    );

    Map<String, dynamic>? latest;
    DateTime? latestIn;
    for (final snap in snapshots) {
      for (final doc in snap.docs) {
        final data = doc.data();
        if ((data['uid'] ?? '').toString().trim() != normalizedUid) continue;
        if (!attendanceIsOpen(data)) continue;
        final timeIn = attendanceAsDateTime(data['timeIn']);
        if (timeIn == null) continue;
        if (latestIn == null || timeIn.isAfter(latestIn)) {
          latestIn = timeIn;
          latest = {'id': doc.id, ...data};
        }
      }
    }
    return latest;
  }

  static Future<bool> hasOpenShiftForStaff({
    required FirebaseFirestore db,
    required String eateryId,
    required String uid,
    required String? role,
    DateTime? now,
  }) async {
    if (!isStaffRole(role) || isPrivilegedRole(role)) return true;
    final openShift = await findOpenShift(
      db: db,
      eateryId: eateryId,
      uid: uid,
      now: now,
    );
    return openShift != null;
  }

  static Future<void> requireOpenShiftForStaff({
    required FirebaseFirestore db,
    required String eateryId,
    required String uid,
    required String? role,
    DateTime? now,
  }) async {
    final allowed = await hasOpenShiftForStaff(
      db: db,
      eateryId: eateryId,
      uid: uid,
      role: role,
      now: now,
    );
    if (!allowed) {
      throw Exception(staffNeedsTimeInMessage);
    }
  }
}
