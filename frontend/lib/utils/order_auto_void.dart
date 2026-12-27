class OrderAutoVoidPolicy {
  OrderAutoVoidPolicy._();

  static DateTime? deadline(DateTime? createdAt, int afterHours) {
    if (createdAt == null || afterHours <= 0) return null;
    return createdAt.add(Duration(hours: afterHours));
  }

  static DateTime? warningStartsAt({
    required DateTime? createdAt,
    required int afterHours,
    required int warningMinutes,
  }) {
    final autoVoidAt = deadline(createdAt, afterHours);
    if (autoVoidAt == null) return null;
    final effectiveWarningMinutes =
        warningMinutes.clamp(0, afterHours * 60).toInt();
    return autoVoidAt.subtract(Duration(minutes: effectiveWarningMinutes));
  }

  static bool isNearDeadline({
    required DateTime? createdAt,
    required int afterHours,
    required int warningMinutes,
    DateTime? now,
  }) {
    final warningStart = warningStartsAt(
      createdAt: createdAt,
      afterHours: afterHours,
      warningMinutes: warningMinutes,
    );
    return warningStart != null &&
        !(now ?? DateTime.now()).isBefore(warningStart);
  }

  static bool isExpired({
    required DateTime? createdAt,
    required int afterHours,
    DateTime? now,
  }) {
    final autoVoidAt = deadline(createdAt, afterHours);
    return autoVoidAt != null && !(now ?? DateTime.now()).isBefore(autoVoidAt);
  }

  static String remainingText(DateTime deadline, {DateTime? now}) {
    final remaining = deadline.difference(now ?? DateTime.now());
    final totalSeconds = remaining.inSeconds < 0 ? 0 : remaining.inSeconds;
    final hours = totalSeconds ~/ 3600;
    final minutes = totalSeconds ~/ 60 % 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) return '${hours}h ${minutes}m ${seconds}s';
    return '${minutes}m ${seconds}s';
  }
}
