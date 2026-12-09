import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/quiet_hours.dart';

void main() {
  test('parses and normalizes valid times', () {
    expect(QuietHours.parseMinutes('22:00'), 22 * 60);
    expect(QuietHours.parseMinutes('7:05'), 7 * 60 + 5);
    expect(QuietHours.normalize('7:05'), '07:05');
    expect(QuietHours.normalize('99:99', fallback: '22:00'), '22:00');
  });

  test('handles same-day quiet ranges', () {
    final now = DateTime(2026, 1, 2, 13, 30);
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '13:00',
        end: '14:00',
        now: now,
      ),
      isTrue,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '13:45',
        end: '14:00',
        now: now,
      ),
      isFalse,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '13:00',
        end: '13:30',
        now: now,
      ),
      isFalse,
    );
  });

  test('handles overnight quiet ranges', () {
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '22:00',
        end: '07:00',
        now: DateTime(2026, 1, 2, 23, 30),
      ),
      isTrue,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '22:00',
        end: '07:00',
        now: DateTime(2026, 1, 3, 6, 59),
      ),
      isTrue,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '22:00',
        end: '07:00',
        now: DateTime(2026, 1, 3, 7, 0),
      ),
      isFalse,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '22:00',
        end: '07:00',
        now: DateTime(2026, 1, 2, 21, 59),
      ),
      isFalse,
    );
  });

  test('disabled, equal, or invalid ranges never suppress alerts', () {
    final now = DateTime(2026, 1, 2, 23, 30);
    expect(
      QuietHours.isQuiet(
        enabled: false,
        start: '22:00',
        end: '07:00',
        now: now,
      ),
      isFalse,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: '22:00',
        end: '22:00',
        now: now,
      ),
      isFalse,
    );
    expect(
      QuietHours.isQuiet(
        enabled: true,
        start: 'bad',
        end: '07:00',
        now: now,
      ),
      isFalse,
    );
  });
}
