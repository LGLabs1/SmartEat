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

  test('time-in errors are detected for friendlier order messages', () {
    expect(
      StaffShiftGate.isTimeInRequiredError(
        Exception(StaffShiftGate.staffNeedsTimeInMessage),
      ),
      isTrue,
    );
    expect(
      StaffShiftGate.isTimeInRequiredError(
        'Failed to create order: Time in required before creating or completing orders.',
      ),
      isTrue,
    );
    expect(
      StaffShiftGate.isTimeInRequiredError('permission-denied'),
      isFalse,
    );
    expect(
      StaffShiftGate.notOnDutyOrderMessage.toLowerCase(),
      contains('time in'),
    );
  });

  test('POS blocks off-duty staff before payment or order creation', () {
    final source = _readSource('lib/screens/pos_screen.dart');
    expect(source, contains('_staffShiftRequired'));
    expect(source, contains('_ensureOnDutyForOrder'));
    expect(source, contains('_orderActionsShiftBlocked'));
    expect(source, contains('_shiftChecked = true'));
    expect(source, contains('shiftBlocked: _orderActionsShiftBlocked'));
    expect(source, contains('pos-cart-shift-warning'));
    expect(source, isNot(contains('pos-shift-warning')));
    expect(
        source, contains('showShiftWarning: _shiftRequired && !_shiftOnDuty'));
    expect(source, contains('_withShiftBlockedTap'));
    expect(source, contains('orderDisabled ? null : onCreateOrder'));
    expect(source, contains('orderDisabled ? null : onCompleteOrder'));
    expect(source, contains('onSecondaryAction: onGoToProfile'));
    expect(source, contains("secondaryActionLabel: 'Time In'"));
    expect(source, contains("pushNamed('/profile')"));

    final warningIndex = source.indexOf('void _showShiftWarningInCart()');
    final warningEnd = source.indexOf('void _dismissShiftWarningInCart()');
    expect(warningIndex, greaterThanOrEqualTo(0));
    expect(warningEnd, greaterThan(warningIndex));
    expect(
      source.substring(warningIndex, warningEnd),
      contains('_isLoading = false;'),
    );
  });

  test('orders screen checks shift before opening payment', () {
    final source = _readSource('lib/screens/orders_screen.dart');
    final checkIndex = source.indexOf(
      'final onDuty = await _ensureOnDutyForCompletion();',
    );
    final paymentIndex = source.indexOf(
      'final details = await showPaymentDetailsDialog(',
    );
    expect(checkIndex, greaterThanOrEqualTo(0));
    expect(paymentIndex, greaterThan(checkIndex));
    expect(source, contains('_showNotOnDutyDialog'));
  });

  test('time-in errors are mapped to a clear message', () {
    final source = _readSource('lib/utils/error_messages.dart');
    expect(source, contains("keywords: ['time in required']"));
    expect(source, contains('Time in from your Profile'));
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
