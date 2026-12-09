import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/utils/notification_visibility.dart';

void main() {
  group('notification visibility', () {
    test('targeted staff attendance notices are visible to the target only',
        () {
      final data = <String, dynamic>{
        'type': 'attendance',
        'audience': 'staff',
        'allowedRoles': <String>['staff', 'admin', 'manager'],
        'targetUids': <String>['u1'],
      };

      expect(
        notificationVisibleToUser(data: data, uid: 'u1', isAdmin: false),
        isTrue,
      );
      expect(
        notificationVisibleToUser(data: data, uid: 'u2', isAdmin: false),
        isFalse,
      );
    });

    test('untargeted staff notices stay hidden from staff', () {
      final data = <String, dynamic>{
        'type': 'attendance',
        'audience': 'staff',
        'allowedRoles': <String>['staff', 'admin', 'manager'],
      };

      expect(
        notificationVisibleToUser(data: data, uid: 'u2', isAdmin: false),
        isFalse,
      );
      expect(
        notificationVisibleToUser(data: data, uid: 'u2', isAdmin: true),
        isTrue,
      );
    });

    test('order_created notices reach every staff member', () {
      final data = <String, dynamic>{
        'type': 'order_created',
        'audience': 'all',
        'allowedRoles': <String>['all', 'staff', 'admin', 'manager'],
      };

      expect(
        notificationVisibleToUser(data: data, uid: 'u1', isAdmin: false),
        isTrue,
      );
    });

    test('sensitive admin notices are hidden from staff', () {
      final data = <String, dynamic>{
        'type': 'low_stock',
        'audience': 'admin',
        'allowedRoles': <String>['admin', 'manager'],
      };

      expect(
        notificationVisibleToUser(data: data, uid: 'u1', isAdmin: false),
        isFalse,
      );
    });
  });
}
