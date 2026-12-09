import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/features/inventory/data/models/purchase_receipt.dart';
import 'package:smarteat/features/inventory/data/models/stock_movement.dart';
import 'package:smarteat/features/inventory/domain/services/fifo_queue.dart';
import 'package:smarteat/features/inventory/domain/usecases/reports.dart';
import 'package:smarteat/models/inventory_item.dart';

StockMovement _movement({
  required StockMovementType type,
  required double changeBase,
  required DateTime timestamp,
  double totalCostImpact = 0,
  double unitCostAtEvent = 0,
}) {
  return StockMovement(
    id: '${type.name}-${timestamp.microsecondsSinceEpoch}',
    itemId: 'inv-1',
    type: type,
    referenceType: StockMovementRefType.adjustment,
    qtyBeforeBase: 10,
    qtyAfterBase: 10 + changeBase,
    changeBase: changeBase,
    totalCostImpact: totalCostImpact,
    unitCostAtEvent: unitCostAtEvent,
    timestamp: timestamp,
  );
}

InventoryItem _item(String id, {int? shelfLifeDays}) {
  return InventoryItem(
    id: id,
    name: 'Item $id',
    category: 'Pantry',
    currentStock: 10,
    unit: 'kg',
    minStock: 1,
    shelfLifeDays: shelfLifeDays,
    unitCost: 10,
  );
}

void main() {
  group('WasteReportUseCase', () {
    test('counts only damaged and write-off movements in period', () {
      final summary = WasteReportUseCase().compute(
        [
          _movement(
            type: StockMovementType.damaged,
            changeBase: -2,
            totalCostImpact: -100,
            timestamp: DateTime(2026, 10, 5),
          ),
          _movement(
            type: StockMovementType.writeOff,
            changeBase: -1,
            unitCostAtEvent: 25,
            timestamp: DateTime(2026, 10, 6),
          ),
          _movement(
            type: StockMovementType.adjustDecrease,
            changeBase: -9,
            totalCostImpact: -999,
            timestamp: DateTime(2026, 10, 7),
          ),
          _movement(
            type: StockMovementType.damaged,
            changeBase: -3,
            totalCostImpact: -30,
            timestamp: DateTime(2026, 11, 2),
          ),
        ],
        start: DateTime(2026, 10, 1),
        end: DateTime(2026, 10, 31, 23, 59, 59),
      );

      expect(summary.qty, 3);
      expect(summary.cost, 125);
    });
  });

  group('ExpiringSoonReportUseCase', () {
    final now = DateTime(2026, 10, 15, 12);

    test('uses active FIFO lots with expiry dates', () {
      final entries = ExpiringSoonReportUseCase().compute(
        items: [_item('a', shelfLifeDays: 5)],
        fifoLotsByItem: {
          'a': [
            FifoLot(
              qtyRemainingBase: 2,
              unitCostPerBase: 10,
              expiryDate: DateTime(2026, 10, 18),
            ),
            FifoLot(
              qtyRemainingBase: 0,
              unitCostPerBase: 10,
              expiryDate: DateTime(2026, 10, 17),
            ),
            FifoLot(
              qtyRemainingBase: 5,
              unitCostPerBase: 10,
              expiryDate: DateTime(2026, 12, 1),
            ),
          ],
        },
        purchases: const [],
        thresholdDays: 7,
        now: now,
      );

      expect(entries, hasLength(1));
      expect(entries.first.qtyBase, 2);
      expect(entries.first.fromFifoLot, isTrue);
      expect(entries.first.expiryDate, DateTime(2026, 10, 18));
    });

    test('falls back to receipt lines when no FIFO lots carry expiry', () {
      final receipt = PurchaseReceipt(
        id: 'r1',
        receiptNumber: 'R-1',
        receivedAt: DateTime(2026, 10, 1),
        items: [
          PurchaseReceiptItem(
            itemId: 'b',
            qtyBase: 4,
            qtyPurchased: 4,
            unitCostPerBase: 7,
            expiryDate: DateTime(2026, 10, 20),
          ),
          PurchaseReceiptItem(
            itemId: 'b',
            qtyBase: 9,
            qtyPurchased: 9,
            unitCostPerBase: 7,
            expiryDate: DateTime(2026, 12, 5),
          ),
        ],
      );

      final entries = ExpiringSoonReportUseCase().compute(
        items: [_item('b')],
        fifoLotsByItem: const {},
        purchases: [receipt],
        thresholdDays: 7,
        now: now,
      );

      expect(entries, hasLength(1));
      expect(entries.first.qtyBase, 4);
      expect(entries.first.fromFifoLot, isFalse);
      expect(entries.first.expiryDate, DateTime(2026, 10, 20));
    });

    test('includes recently expired batches sorted by expiry', () {
      final receipt = PurchaseReceipt(
        id: 'r1',
        receiptNumber: 'R-1',
        receivedAt: DateTime(2026, 10, 1),
        items: [
          PurchaseReceiptItem(
            itemId: 'b',
            qtyBase: 4,
            qtyPurchased: 4,
            unitCostPerBase: 7,
            expiryDate: DateTime(2026, 10, 12),
          ),
          PurchaseReceiptItem(
            itemId: 'b',
            qtyBase: 3,
            qtyPurchased: 3,
            unitCostPerBase: 7,
            expiryDate: DateTime(2026, 10, 9),
          ),
        ],
      );

      final entries = ExpiringSoonReportUseCase().compute(
        items: [_item('b')],
        fifoLotsByItem: const {},
        purchases: [receipt],
        thresholdDays: 7,
        now: now,
      );

      expect(entries.map((e) => e.expiryDate).toList(), [
        DateTime(2026, 10, 9),
        DateTime(2026, 10, 12),
      ]);
      expect(entries.first.daysUntil(now), -6);
    });
  });

  group('FifoQueueService expiry tracking', () {
    test('addPurchase keeps the supplied batch expiry', () {
      final expiry = DateTime(2026, 10, 20);
      final lots = FifoQueueService.addPurchase(
        const [],
        5,
        12,
        expiryDate: expiry,
      );

      expect(lots.single.expiryDate, expiry);
      expect(lots.single.qtyRemainingBase, 5);
    });
  });

  group('expiry and shelf life serialization', () {
    test('purchase receipt line round-trips expiry date', () {
      final line = PurchaseReceiptItem.fromJson({
        'itemId': 'inv-1',
        'qtyBase': 2,
        'qtyPurchased': 2,
        'unitCostPerBase': 8,
        'expiryDate': '2026-10-20T00:00:00.000',
      });

      expect(line.expiryDate, DateTime(2026, 10, 20));
      expect(line.toJson()['expiryDate'], '2026-10-20T00:00:00.000');
    });

    test('inventory item parses optional shelf life safely', () {
      final empty = InventoryItem.fromJson({
        'id': 'inv-1',
        'name': 'Sugar',
        'category': 'Pantry',
        'currentStock': 5,
        'unit': 'kg',
        'minStock': 1,
        'unitCost': 10,
        'shelfLifeDays': '',
      });
      final value = InventoryItem.fromJson({
        'id': 'inv-2',
        'name': 'Milk',
        'category': 'Dairy',
        'currentStock': 5,
        'unit': 'l',
        'minStock': 1,
        'unitCost': 10,
        'shelfLifeDays': '7',
      });

      expect(empty.shelfLifeDays, isNull);
      expect(value.shelfLifeDays, 7);
      expect(value.toJson()['shelfLifeDays'], 7);
    });
  });
}
