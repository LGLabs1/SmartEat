import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/staff_shift_gate.dart';

File _source(String relativePath) {
  final file = File(relativePath);
  if (file.existsSync()) return file;
  return File('frontend/$relativePath');
}

String _readSource(String relativePath) =>
    _source(relativePath).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('only staff roles require an open shift', () {
    expect(StaffShiftGate.isStaffRole('staff'), isTrue);
    expect(StaffShiftGate.isStaffRole(' STAFF '), isTrue);
    expect(StaffShiftGate.isStaffRole('admin'), isFalse);
    expect(StaffShiftGate.isStaffRole('manager'), isFalse);
    expect(StaffShiftGate.isStaffRole('owner'), isFalse);
    expect(StaffShiftGate.isPrivilegedRole('admin'), isTrue);
    expect(StaffShiftGate.isPrivilegedRole('manager'), isTrue);
    expect(StaffShiftGate.isPrivilegedRole('owner'), isTrue);
    expect(StaffShiftGate.isPrivilegedRole('staff'), isFalse);
  });

  test('order create and complete call the staff shift gate', () {
    final source = _readSource('lib/services/firebase_service.dart');
    final createIndex =
        source.indexOf('static Future<Map<String, dynamic>> createOrder');
    final completeIndex =
        source.indexOf('static Future<Map<String, dynamic>> completeOrder');
    expect(createIndex, greaterThanOrEqualTo(0));
    expect(completeIndex, greaterThan(createIndex));

    final createBody = source.substring(createIndex, completeIndex);
    expect(createBody, contains('StaffShiftGate.requireOpenShiftForStaff'));
    expect(completeBody(source, completeIndex),
        contains('StaffShiftGate.requireOpenShiftForStaff'));
  });
}

String completeBody(String source, int start) {
  final end = source.indexOf(
    'static Future<void> restoreOrderToPending',
    start,
  );
  return end < 0 ? source.substring(start) : source.substring(start, end);
}
