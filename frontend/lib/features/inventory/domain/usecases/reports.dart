import '../../../../../models/inventory_item.dart';
import '../../data/models/purchase_receipt.dart';
import '../../data/models/stock_movement.dart';
import '../../domain/services/fifo_queue.dart';

class RestockSuggestion {
  final InventoryItem item;
  final double suggestedQtyBase;

  RestockSuggestion({required this.item, required this.suggestedQtyBase});
}

double suggestedRestockQty(InventoryItem item) {
  if (item.maxStock > item.currentStock) {
    return item.maxStock - item.currentStock;
  }

  final reorderLevel =
      item.reorderPoint > 0 ? item.reorderPoint : item.minStock;
  if (reorderLevel > item.currentStock) {
    return reorderLevel - item.currentStock;
  }

  if (item.currentStock <= 0) return 1;
  return 0;
}

class RestockSuggestionsUseCase {
  List<RestockSuggestion> compute(List<InventoryItem> items) {
    final list = <RestockSuggestion>[];
    for (final i in items.where((e) => e.isActive)) {
      final qty = suggestedRestockQty(i);
      if (qty > 0) {
        list.add(RestockSuggestion(item: i, suggestedQtyBase: qty));
      }
    }
    return list;
  }
}

class LowStockEntry {
  final InventoryItem item;
  final bool isOutOfStock;

  LowStockEntry({required this.item, required this.isOutOfStock});
}

class LowStockReportUseCase {
  List<LowStockEntry> compute(List<InventoryItem> items) {
    final list = <LowStockEntry>[];
    for (final i in items.where((e) => e.isActive)) {
      final out = i.currentStock <= 0;
      final low = i.isLowStock;
      if (out || low) {
        list.add(LowStockEntry(item: i, isOutOfStock: out));
      }
    }
    return list;
  }
}

class WasteSummary {
  final double qty;
  final double cost;

  const WasteSummary({required this.qty, required this.cost});
}

class WasteReportUseCase {
  WasteSummary compute(
    Iterable<StockMovement> movements, {
    DateTime? start,
    DateTime? end,
  }) {
    double qty = 0;
    double cost = 0;
    for (final movement in movements) {
      if (movement.type != StockMovementType.damaged &&
          movement.type != StockMovementType.writeOff) {
        continue;
      }
      if (start != null && movement.timestamp.isBefore(start)) continue;
      if (end != null && movement.timestamp.isAfter(end)) continue;
      final movementQty = movement.changeBase.abs();
      qty += movementQty;
      final impact = movement.totalCostImpact.abs();
      cost +=
          impact > 0 ? impact : movementQty * movement.unitCostAtEvent.abs();
    }
    return WasteSummary(qty: qty, cost: cost);
  }
}

class ExpiringBatch {
  final InventoryItem item;
  final DateTime expiryDate;
  final double qtyBase;
  final double unitCost;
  final bool fromFifoLot;

  const ExpiringBatch({
    required this.item,
    required this.expiryDate,
    required this.qtyBase,
    required this.unitCost,
    required this.fromFifoLot,
  });

  int daysUntil(DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final expiry = DateTime(expiryDate.year, expiryDate.month, expiryDate.day);
    return expiry.difference(today).inDays;
  }

  double get estimatedValue => qtyBase * unitCost;
}

class ExpiringSoonReportUseCase {
  List<ExpiringBatch> compute({
    required List<InventoryItem> items,
    required Map<String, List<FifoLot>> fifoLotsByItem,
    required List<PurchaseReceipt> purchases,
    required int thresholdDays,
    DateTime? now,
  }) {
    final today = now ?? DateTime.now();
    final start = DateTime(today.year, today.month, today.day)
        .subtract(Duration(days: thresholdDays));
    final end = DateTime(today.year, today.month, today.day)
        .add(Duration(days: thresholdDays));
    final entries = <ExpiringBatch>[];

    for (final item in items.where((e) => e.isActive)) {
      final lots = fifoLotsByItem[item.id] ?? const <FifoLot>[];
      final lotsWithExpiry =
          lots.where((lot) => lot.expiryDate != null).toList();
      if (lotsWithExpiry.isNotEmpty) {
        for (final lot in lotsWithExpiry) {
          final expiry = _dateOnly(lot.expiryDate!);
          if (!_within(expiry, start, end)) continue;
          if (lot.qtyRemainingBase <= 0) continue;
          entries.add(ExpiringBatch(
            item: item,
            expiryDate: expiry,
            qtyBase: lot.qtyRemainingBase,
            unitCost: lot.unitCostPerBase,
            fromFifoLot: true,
          ));
        }
        continue;
      }

      for (final receipt in purchases) {
        for (final line in receipt.items) {
          if (line.itemId != item.id || line.expiryDate == null) continue;
          final expiry = _dateOnly(line.expiryDate!);
          if (!_within(expiry, start, end)) continue;
          entries.add(ExpiringBatch(
            item: item,
            expiryDate: expiry,
            qtyBase: line.qtyBase,
            unitCost: line.unitCostPerBase,
            fromFifoLot: false,
          ));
        }
      }
    }

    entries.sort((a, b) => a.expiryDate.compareTo(b.expiryDate));
    return entries;
  }

  static DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static bool _within(DateTime value, DateTime start, DateTime end) =>
      !value.isBefore(start) && !value.isAfter(end);
}
