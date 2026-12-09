class QuietHours {
  QuietHours._();

  static const String defaultStart = '22:00';
  static const String defaultEnd = '07:00';

  static int? parseMinutes(String? value) {
    final match =
        RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch((value ?? '').trim());
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    if (hour == null || minute == null) return null;
    if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
    return hour * 60 + minute;
  }

  static String normalize(String? value, {String fallback = defaultStart}) {
    final minutes = parseMinutes(value);
    if (minutes == null) return fallback;
    final hour = (minutes ~/ 60).toString().padLeft(2, '0');
    final minute = (minutes % 60).toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  static bool isQuiet({
    required bool enabled,
    required String start,
    required String end,
    DateTime? now,
  }) {
    if (!enabled) return false;
    final startMinutes = parseMinutes(start);
    final endMinutes = parseMinutes(end);
    if (startMinutes == null || endMinutes == null) return false;
    if (startMinutes == endMinutes) return false;

    final current = now ?? DateTime.now();
    final currentMinutes = current.hour * 60 + current.minute;
    if (startMinutes < endMinutes) {
      return currentMinutes >= startMinutes && currentMinutes < endMinutes;
    }
    return currentMinutes >= startMinutes || currentMinutes < endMinutes;
  }
}
