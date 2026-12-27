import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/services/api_service.dart';
import 'package:smarteat/services/firebase_service.dart';
import 'package:smarteat/utils/order_auto_void.dart';

void main() {
  test('Firestore document id overrides a legacy order id field', () {
    final order = FirebaseService.orderMapFromData(
      'firestore-order-id',
      const {'id': 'legacy-order-id', 'status': 'preparing'},
    );

    expect(order['id'], 'firestore-order-id');
    expect(order['status'], 'preparing');
  });

  test('today order window keeps previous-day orders actionable all day', () {
    expect(
      FirebaseService.todayOrdersCutoff(DateTime(2026, 12, 27, 23, 55)),
      DateTime(2026, 12, 26),
    );
  });

  test('expired-order completion marks only unprepared items first', () {
    expect(
      FirebaseService.unpreparedOrderItemIndexes([
        {'quantity': 2, 'servedQty': 1},
        {'quantity': 1, 'servedQty': 1},
        {'quantity': 3},
      ]),
      [0, 2],
    );
  });

  test('auto-void policy warns during its configured final window', () {
    final createdAt = DateTime(2026, 12, 27, 0);
    final warningStart = DateTime(2026, 12, 27, 23);
    final deadline = DateTime(2026, 12, 28, 0);

    expect(
      OrderAutoVoidPolicy.isNearDeadline(
        createdAt: createdAt,
        afterHours: 24,
        warningMinutes: 60,
        now: warningStart.subtract(const Duration(seconds: 1)),
      ),
      isFalse,
    );
    expect(
      OrderAutoVoidPolicy.isNearDeadline(
        createdAt: createdAt,
        afterHours: 24,
        warningMinutes: 60,
        now: warningStart,
      ),
      isTrue,
    );
    expect(
      OrderAutoVoidPolicy.remainingText(
        deadline,
        now: deadline.subtract(const Duration(minutes: 2, seconds: 3)),
      ),
      '2m 3s',
    );
    expect(
      OrderAutoVoidPolicy.isExpired(
        createdAt: createdAt,
        afterHours: 24,
        now: deadline,
      ),
      isTrue,
    );
  });

  group('createOrder idempotency', () {
    test('duplicate document returns the existing order without deducting', () {
      final decision = planCreateOrderIdempotency(
        documentExists: true,
        documentId: 'order-7',
        existingData: const {
          'status': 'pending',
          'inventoryDeducted': false,
        },
        requestedCompleted: true,
        inventoryDeducted: false,
        hasDeductionSnapshot: false,
      );

      expect(decision.isDuplicate, isTrue);
      expect(decision.deductStock, isFalse);
      expect(decision.existingOrder?['id'], 'order-7');
      expect(decision.existingOrder?['status'], 'pending');
    });

    test('a new completed order deducts stock once', () {
      final decision = planCreateOrderIdempotency(
        documentExists: false,
        documentId: 'order-8',
        requestedCompleted: true,
        inventoryDeducted: false,
        hasDeductionSnapshot: false,
      );

      expect(decision.isDuplicate, isFalse);
      expect(decision.existingOrder, isNull);
      expect(decision.deductStock, isTrue);
    });

    test('a new pending order never deducts stock', () {
      final decision = planCreateOrderIdempotency(
        documentExists: false,
        documentId: 'order-9',
        requestedCompleted: false,
        inventoryDeducted: false,
        hasDeductionSnapshot: false,
      );

      expect(decision.deductStock, isFalse);
    });

    test('a prior deduction snapshot guards against deducting again', () {
      final decision = planCreateOrderIdempotency(
        documentExists: false,
        documentId: 'order-10',
        requestedCompleted: true,
        inventoryDeducted: false,
        hasDeductionSnapshot: true,
      );

      expect(decision.deductStock, isFalse);
    });
  });

  group('addRequestId idempotency', () {
    test('resolveAddRequestId preserves a caller supplied id', () {
      expect(resolveAddRequestId(' req-1 '), 'req-1');
    });

    test('resolveAddRequestId generates a reusable non-empty id', () {
      final generated = resolveAddRequestId(null);

      expect(generated, isNotEmpty);
      expect(resolveAddRequestId(generated), generated);
    });

    test('duplicate request ids short-circuit without changing the log', () {
      final recorded =
          appendAddRequestId(recordedAddRequestIds(const ['req-1']), 'req-1');

      expect(recorded, ['req-1']);
      expect(isDuplicateAddRequest(recorded, 'req-1'), isTrue);
      expect(isDuplicateAddRequest(recorded, 'req-2'), isFalse);
      expect(appendAddRequestId(recorded, 'req-2'), ['req-1', 'req-2']);
    });

    test('recorded request ids stay bounded', () {
      var ids = const <String>[];
      for (var i = 0; i < 25; i++) {
        ids = appendAddRequestId(ids, 'req-$i');
      }

      expect(ids, hasLength(20));
      expect(ids.last, 'req-24');
    });
  });

  group('preparing order helpers', () {
    test('active statuses normalize to preparing', () {
      expect(FirebaseService.normalizeOrderStatus('pending'), 'preparing');
      expect(FirebaseService.normalizeOrderStatus('cooking'), 'preparing');
      expect(FirebaseService.normalizeOrderStatus('preparing'), 'preparing');
      expect(FirebaseService.orderStatusLabel('cooking'), 'Preparing');
    });

    test('all prepared requires every item served quantity', () {
      expect(
        FirebaseService.areOrderItemsPrepared([
          {'quantity': 2, 'servedQty': 2},
          {'quantity': 1, 'servedQty': 1},
        ]),
        isTrue,
      );
      expect(
        FirebaseService.areOrderItemsPrepared([
          {'quantity': 2, 'servedQty': 2},
          {'quantity': 1, 'servedQty': 0},
        ]),
        isFalse,
      );
      expect(FirebaseService.areOrderItemsPrepared(const []), isFalse);
    });
  });
}
