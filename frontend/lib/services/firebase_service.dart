import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:math';
import '../features/finance/data/finance_metrics.dart';
import '../features/inventory/domain/services/order_stock_movement.dart';
import '../features/inventory/domain/services/recipe_consumption.dart';
import '../utils/order_query_key.dart';
import '../utils/staff_utils.dart';
import 'business_context_builder.dart';
import 'notification_service.dart';
import 'sms_service.dart';
import 'staff_shift_gate.dart';

class _OrderDeductionResult {
  const _OrderDeductionResult({
    required this.plan,
    required this.nextStockById,
    required this.lowStockItems,
  });

  final RecipeConsumptionPlan plan;
  final Map<String, double> nextStockById;
  final List<Map<String, dynamic>> lowStockItems;
}

const Set<String> allowedInventoryStockOperations = {
  'add',
  'subtract',
  'set',
};

/// Pure stock math shared by the Firestore transaction and its unit tests.
double computeStockAfterOperation({
  required double currentStock,
  required double quantity,
  required String operation,
}) {
  if (!allowedInventoryStockOperations.contains(operation)) {
    throw ArgumentError.value(
      operation,
      'operation',
      'Unsupported inventory stock operation',
    );
  }
  if (quantity < 0) {
    throw ArgumentError.value(
        quantity, 'quantity', 'Quantity cannot be negative');
  }
  final nextStock = switch (operation) {
    'add' => currentStock + quantity,
    'subtract' => currentStock - quantity,
    _ => quantity,
  };
  if (nextStock < 0) {
    throw ArgumentError.value(
      quantity,
      'quantity',
      'Resulting stock cannot be negative',
    );
  }
  return nextStock;
}

class CreateOrderIdempotency {
  const CreateOrderIdempotency({
    required this.existingOrder,
    required this.deductStock,
  });

  final Map<String, dynamic>? existingOrder;
  final bool deductStock;

  bool get isDuplicate => existingOrder != null;
}

/// Decides whether a create request is a replay. An existing document is
/// returned as-is and never deducts stock; the deduction guard mirrors
/// [FirebaseService.completeOrder].
CreateOrderIdempotency planCreateOrderIdempotency({
  required bool documentExists,
  required String documentId,
  Map<String, dynamic>? existingData,
  required bool requestedCompleted,
  required bool inventoryDeducted,
  required bool hasDeductionSnapshot,
}) {
  if (documentExists) {
    return CreateOrderIdempotency(
      existingOrder: <String, dynamic>{...?existingData, 'id': documentId},
      deductStock: false,
    );
  }
  final alreadyDeducted = inventoryDeducted || hasDeductionSnapshot;
  return CreateOrderIdempotency(
    existingOrder: null,
    deductStock: requestedCompleted && !alreadyDeducted,
  );
}

List<String> recordedAddRequestIds(List<dynamic>? raw) => raw == null
    ? const <String>[]
    : raw.whereType<String>().toList(growable: false);

bool isDuplicateAddRequest(List<String> requestIds, String requestId) =>
    requestId.isNotEmpty && requestIds.contains(requestId);

/// Keeps the idempotency log bounded while preserving insertion order.
List<String> appendAddRequestId(List<String> requestIds, String requestId) {
  if (requestId.isEmpty || requestIds.contains(requestId)) return requestIds;
  final next = [...requestIds, requestId];
  const maxEntries = 20;
  return next.length > maxEntries
      ? next.sublist(next.length - maxEntries)
      : next;
}

class FirebaseService {
  static final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  static final FirebaseAuth _auth = FirebaseAuth.instance;

  static void debugFirestoreRequest({
    required String collection,
    String? document,
    required String operation,
    String? eateryId,
  }) {
    final uid = _auth.currentUser?.uid;
    print('===== FIRESTORE REQUEST =====');
    print('Collection: $collection');
    print('Document: ${document ?? 'N/A'}');
    print('Operation: $operation');
    print('Current UID: $uid');
    print('Current eateryId: ${eateryId ?? 'N/A'}');
    print('============================');
  }

  static void debugFirestoreError(
    Object error,
    StackTrace stackTrace, {
    String? collection,
    String? document,
    String? operation,
    String? eateryId,
  }) {
    final firebaseCode = error is FirebaseException ? error.code : 'N/A';
    final firebaseMessage =
        error is FirebaseException ? error.message ?? 'N/A' : error.toString();
    print('===== FIRESTORE ERROR =====');
    print('Collection: ${collection ?? 'N/A'}');
    print('Document: ${document ?? 'N/A'}');
    print('Operation: ${operation ?? 'N/A'}');
    print('Current UID: ${_auth.currentUser?.uid ?? 'N/A'}');
    print('Current eateryId: ${eateryId ?? 'N/A'}');
    print('Code: $firebaseCode');
    print('Message: $firebaseMessage');
    print('Stack: $stackTrace');
    print('==========================');
  }

  static bool _looksLikeTransientFirestoreError(Object e) {
    dynamic current = e;
    for (int i = 0; i < 3; i++) {
      try {
        final next = current.error;
        if (next == null || next == current) break;
        current = next;
      } catch (_) {
        break;
      }
    }

    if (current is FirebaseException) {
      final code = (current.code).toString().toLowerCase().trim();
      if (code == 'unavailable' || code == 'deadline-exceeded') return true;
      final msg = (current.message ?? '').toLowerCase();
      if (msg.contains('unable to resolve host') ||
          msg.contains('firestore.googleapis.com')) {
        return true;
      }
    }

    final s = current.toString().toLowerCase();
    return s.contains('unavailable') &&
            (s.contains('unable to resolve host') ||
                s.contains('firestore.googleapis.com')) ||
        s.contains('deadline-exceeded');
  }

  static Future<T> _withRetry<T>(Future<T> Function() op) async {
    const maxAttempts = 3;
    int attempt = 0;
    while (true) {
      attempt++;
      try {
        return await op();
      } catch (e) {
        final transient = _looksLikeTransientFirestoreError(e);
        if (!transient || attempt >= maxAttempts) rethrow;
        final backoffMs = 350 * (1 << (attempt - 1));
        await Future<void>.delayed(Duration(milliseconds: backoffMs));
      }
    }
  }

  static Future<T> _runTrackedTransaction<T>(
    String operation,
    Future<T> Function(Transaction tx) handler, {
    String? eateryId,
  }) {
    return _withRetry(
      () => _firestore.runTransaction<T>((tx) async {
        try {
          return await handler(tx);
        } catch (error, stackTrace) {
          debugFirestoreError(
            error,
            stackTrace,
            operation: operation,
            eateryId: eateryId,
          );
          rethrow;
        }
      }),
    );
  }

  // Collections
  static const String usersCollection = 'users';
  static const String eateriesCollection = 'eateries';
  static const String menuCollection = 'menu';
  static const String ordersCollection = 'orders';
  static const String inventoryCollection = 'inventory';
  static const String inventoryUsageCollection = 'inventory_usage';
  static const String damagedItemsCollection = 'damaged_items';
  static const String analyticsCollection = 'analytics';
  static const String recipesCollection = 'recipes';
  static const String expensesCollection = 'expenses';
  static const String payablesCollection = 'payables';
  static const String staffMealsCollection = 'staff_meals';
  static const String stockMovementsCollection = 'stock_movements';
  static const String purchaseReceiptsCollection = 'purchase_receipts';
  static const String stockAdjustmentsCollection = 'stock_adjustments';

  static CollectionReference<Map<String, dynamic>> _eaterySubcollection(
    String eateryId,
    String name,
  ) {
    return _firestore
        .collection(eateriesCollection)
        .doc(eateryId)
        .collection(name);
  }

  static const String _eateryIdAlphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  static String _randomEateryId(int length) {
    final rnd = Random.secure();
    return List.generate(
      length,
      (_) => _eateryIdAlphabet[rnd.nextInt(_eateryIdAlphabet.length)],
    ).join();
  }

  // Finance/Expenses methods
  static Future<List<Map<String, dynamic>>> getExpenses() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, expensesCollection)
            .orderBy('createdAt', descending: true)
            .get(),
      );
      return querySnapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();
    } catch (e) {
      throw Exception('Failed to fetch expenses: $e');
    }
  }

  static Future<Map<String, dynamic>> _writeExpense(
    Map<String, dynamic> expenseData,
  ) async {
    final eateryId = await _requireCurrentEateryId();
    final docRef =
        await _eaterySubcollection(eateryId, expensesCollection).add({
      ...expenseData,
      'eateryId': eateryId,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    final docSnapshot = await docRef.get();
    return {
      'id': docRef.id,
      ...?docSnapshot.data(),
    };
  }

  static Future<Map<String, dynamic>> createExpense(
    Map<String, dynamic> expenseData,
  ) async {
    try {
      await _requireAdmin();
      return await _writeExpense(expenseData);
    } catch (e) {
      throw Exception('Failed to create expense: $e');
    }
  }

  /// Finds the expense previously auto-posted for an inventory purchase
  /// receipt. Returns null when none exists. Used to keep the automatic
  /// finance posting idempotent (retrying never creates duplicates).
  static Future<Map<String, dynamic>?> findExpenseByLinkedPurchase(
    String purchaseReceiptId,
  ) async {
    final id = purchaseReceiptId.trim();
    if (id.isEmpty) return null;
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, expensesCollection)
            .where('linkedPurchaseId', isEqualTo: id)
            .limit(1)
            .get(),
      );
      if (querySnapshot.docs.isEmpty) return null;
      final doc = querySnapshot.docs.first;
      return {'id': doc.id, ...doc.data()};
    } catch (e) {
      throw Exception('Failed to look up linked expense: $e');
    }
  }

  /// Auto-posts a recorded inventory purchase (GRN) to the finance ledger as
  /// an expense. This is idempotent: if the receipt was already posted the
  /// existing expense is returned. Unlike manual expense entry this is allowed
  /// for any eatery member (enforced by Firestore rules) so staff recording
  /// goods received always produce a matching cost entry.
  static Future<Map<String, dynamic>> createExpenseFromPurchase({
    required String purchaseReceiptId,
    required String receiptNumber,
    required double total,
    required DateTime date,
    String? supplierName,
    String? supplierId,
    String? notes,
    String category = 'Ingredients',
    String paymentStatus = 'paid',
    String? paymentMethod,
    double taxAmount = 0,
    String? createdBy,
  }) async {
    try {
      final existing = await findExpenseByLinkedPurchase(purchaseReceiptId);
      if (existing != null) return existing;

      final supplier = supplierName?.trim();
      final label =
          (supplier != null && supplier.isNotEmpty) ? supplier : receiptNumber;

      return await _writeExpense({
        'name': 'Inventory purchase - $label',
        'category': category,
        'amount': total,
        'date': date.toIso8601String(),
        'source': 'inventory_purchase',
        'linkedPurchaseId': purchaseReceiptId,
        'purchaseReceiptId': purchaseReceiptId,
        'receiptNumber': receiptNumber,
        if (supplier != null && supplier.isNotEmpty) 'supplierName': supplier,
        if (supplierId != null && supplierId.trim().isNotEmpty)
          'supplierId': supplierId.trim(),
        if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
        'paymentStatus': paymentStatus,
        if (paymentMethod != null && paymentMethod.trim().isNotEmpty)
          'paymentMethod': paymentMethod.trim(),
        if (taxAmount > 0) 'taxAmount': taxAmount,
        if (createdBy != null && createdBy.trim().isNotEmpty)
          'createdBy': createdBy.trim(),
      });
    } catch (e) {
      throw Exception('Failed to post purchase to expenses: $e');
    }
  }

  static Future<Map<String, dynamic>?> findExpenseByLinkedPayrollPayout(
    String payoutId,
  ) async {
    final id = payoutId.trim();
    if (id.isEmpty) return null;
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, expensesCollection)
            .where('linkedPayrollPayoutId', isEqualTo: id)
            .limit(1)
            .get(),
      );
      if (querySnapshot.docs.isEmpty) return null;
      final doc = querySnapshot.docs.first;
      return {'id': doc.id, ...doc.data()};
    } catch (e) {
      throw Exception('Failed to look up linked payroll expense: $e');
    }
  }

  static Future<Map<String, dynamic>> createExpenseFromPayrollPayout({
    required String payoutId,
    required String weekStart,
    required String staffUid,
    required String staffName,
    required double amount,
    required DateTime paidAt,
    required String paidByName,
    String? periodEnd,
    int? daysPaid,
  }) async {
    try {
      final existing = await findExpenseByLinkedPayrollPayout(payoutId);
      if (existing != null) return existing;

      return await _writeExpense(
        FinanceMetrics.payrollPayoutExpenseData(
          payoutId: payoutId,
          weekStart: weekStart,
          staffUid: staffUid,
          staffName: staffName,
          amount: amount,
          paidAt: paidAt,
          paidByName: paidByName,
          periodEnd: periodEnd,
          daysPaid: daysPaid,
        ),
      );
    } catch (e) {
      throw Exception('Failed to post payroll to expenses: $e');
    }
  }

  // Damaged items
  static Future<Map<String, dynamic>> createDamagedItem(
    String inventoryItemId,
    double quantity,
    String reason,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();

      final inventoryRef = _eaterySubcollection(eateryId, inventoryCollection)
          .doc(inventoryItemId);
      final inventorySnap = await inventoryRef.get();
      if (!inventorySnap.exists) throw Exception('Inventory item not found');
      final data = inventorySnap.data() as Map<String, dynamic>;
      final currentStock = (data['currentStock'] ?? 0).toDouble();
      final unitCost = (data['unitCost'] ?? 0).toDouble();
      final unit = (data['unit'] ?? '').toString();
      final name = (data['name'] ?? '').toString();

      if (quantity <= 0) throw Exception('Quantity must be greater than zero');
      if (currentStock < quantity) throw Exception('Not enough stock');

      // Batch: decrement inventory and add damaged record
      final batch = _firestore.batch();
      batch.update(inventoryRef, {
        'currentStock': currentStock - quantity,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      final damagedRef =
          _eaterySubcollection(eateryId, damagedItemsCollection).doc();
      final totalCost = double.parse((unitCost * quantity).toStringAsFixed(2));
      batch.set(damagedRef, {
        'inventoryItemId': inventoryItemId,
        'name': name,
        'quantity': quantity,
        'unit': unit,
        'unitCost': unitCost,
        'totalCost': totalCost,
        'reason': reason,
        'eateryId': eateryId,
        'recordedBy': _auth.currentUser?.uid ?? '',
        'createdAt': FieldValue.serverTimestamp(),
      });

      await _withRetry(() => batch.commit());

      final damagedSnap = await damagedRef.get();
      return {'id': damagedRef.id, ...?damagedSnap.data()};
    } catch (e) {
      throw Exception('Failed to create damaged item: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getDamagedItems() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final subSnap = await _withRetry(
          () => _eaterySubcollection(eateryId, damagedItemsCollection).get());

      final Map<String, Map<String, dynamic>> combined = {};
      for (final d in subSnap.docs) {
        combined[d.id] = {'id': d.id, ...d.data()};
      }

      final list = combined.values.toList();
      list.sort((a, b) {
        final aDate = a['createdAt'];
        final bDate = b['createdAt'];
        final aTs = aDate is Timestamp
            ? aDate.toDate()
            : aDate is DateTime
                ? aDate
                : DateTime.tryParse(aDate?.toString() ?? '');
        final bTs = bDate is Timestamp
            ? bDate.toDate()
            : bDate is DateTime
                ? bDate
                : DateTime.tryParse(bDate?.toString() ?? '');
        if (aTs == null && bTs == null) return 0;
        if (aTs == null) return 1;
        if (bTs == null) return -1;
        return bTs.compareTo(aTs);
      });
      return list;
    } catch (e) {
      throw Exception('Failed to fetch damaged items: $e');
    }
  }

  // Inventory audit trail (movements, purchase receipts, adjustments).
  //
  // These records were previously kept only in device SharedPreferences, so
  // they were lost on reinstall/new devices. They now live in Firestore under
  // the eatery so history is durable and shared across the team.
  static Future<List<Map<String, dynamic>>> getStockMovements() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final snap = await _withRetry(
        () => _eaterySubcollection(eateryId, stockMovementsCollection).get(),
      );
      return snap.docs.map((d) {
        final Map<String, dynamic> result = {'id': d.id};
        result.addAll(d.data());
        return result;
      }).toList();
    } catch (e) {
      throw Exception('Failed to fetch stock movements: $e');
    }
  }

  /// Appends a stock movement. [data] may provide an explicit `id`; when it
  /// does the document uses that id so re-writes are idempotent.
  static Future<Map<String, dynamic>> createStockMovement(
    Map<String, dynamic> data,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final id = (data['id'] ?? '').toString().trim();
      final payload = <String, dynamic>{
        ...data,
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
      };
      final collection =
          _eaterySubcollection(eateryId, stockMovementsCollection);
      if (id.isEmpty) {
        final ref = await _withRetry(() => collection.add(payload));
        return {'id': ref.id, ...payload};
      }
      await _withRetry(() => collection.doc(id).set(payload));
      return {'id': id, ...payload};
    } catch (e) {
      throw Exception('Failed to record stock movement: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getPurchaseReceipts() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final snap = await _withRetry(
        () => _eaterySubcollection(eateryId, purchaseReceiptsCollection).get(),
      );
      return snap.docs.map((d) {
        final Map<String, dynamic> result = {'id': d.id};
        result.addAll(d.data());
        return result;
      }).toList();
    } catch (e) {
      throw Exception('Failed to fetch purchase receipts: $e');
    }
  }

  static Future<Map<String, dynamic>> createPurchaseReceipt(
    Map<String, dynamic> data,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final id = (data['id'] ?? '').toString().trim();
      final payload = <String, dynamic>{
        ...data,
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
      };
      final collection =
          _eaterySubcollection(eateryId, purchaseReceiptsCollection);
      if (id.isEmpty) {
        final ref = await _withRetry(() => collection.add(payload));
        return {'id': ref.id, ...payload};
      }
      await _withRetry(() => collection.doc(id).set(payload));
      return {'id': id, ...payload};
    } catch (e) {
      throw Exception('Failed to record purchase receipt: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getStockAdjustments() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final snap = await _withRetry(
        () => _eaterySubcollection(eateryId, stockAdjustmentsCollection).get(),
      );
      return snap.docs.map((d) {
        final Map<String, dynamic> result = {'id': d.id};
        result.addAll(d.data());
        return result;
      }).toList();
    } catch (e) {
      throw Exception('Failed to fetch stock adjustments: $e');
    }
  }

  static Future<Map<String, dynamic>> createStockAdjustment(
    Map<String, dynamic> data,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final id = (data['id'] ?? '').toString().trim();
      final payload = <String, dynamic>{
        ...data,
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
      };
      final collection =
          _eaterySubcollection(eateryId, stockAdjustmentsCollection);
      if (id.isEmpty) {
        final ref = await _withRetry(() => collection.add(payload));
        return {'id': ref.id, ...payload};
      }
      await _withRetry(() => collection.doc(id).set(payload));
      return {'id': id, ...payload};
    } catch (e) {
      throw Exception('Failed to record stock adjustment: $e');
    }
  }

  static Future<void> deleteExpense(String id) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      await _eaterySubcollection(eateryId, expensesCollection).doc(id).delete();
    } catch (e) {
      throw Exception('Failed to delete expense: $e');
    }
  }

  // Finance/Payables methods
  static Future<List<Map<String, dynamic>>> getPayables() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      // Fetch without a server-side orderBy: Firestore silently omits any
      // document missing the ordered field, so ordering by createdAt would
      // hide bills created outside this helper. Sort client-side instead.
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, payablesCollection).get(),
      );
      final items = querySnapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();
      items.sort((a, b) {
        final ad = _asDateTime(a['createdAt']);
        final bd = _asDateTime(b['createdAt']);
        if (ad == null && bd == null) return 0;
        if (ad == null) return 1;
        if (bd == null) return -1;
        return bd.compareTo(ad);
      });
      return items;
    } catch (e) {
      throw Exception('Failed to fetch payables: $e');
    }
  }

  static DateTime? _asDateTime(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value;
    if (value is Timestamp) return value.toDate();
    if (value is String) return DateTime.tryParse(value);
    return null;
  }

  static Future<Map<String, dynamic>> createPayable(
    Map<String, dynamic> payableData,
  ) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final docRef =
          await _eaterySubcollection(eateryId, payablesCollection).add({
        ...payableData,
        'eateryId': eateryId,
        'status': payableData['status'] ?? 'unpaid',
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      final docSnapshot = await docRef.get();
      return {
        'id': docRef.id,
        ...?docSnapshot.data(),
      };
    } catch (e) {
      throw Exception('Failed to create payable: $e');
    }
  }

  static Future<void> updatePayableStatus(String id,
      {required String status}) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      await _eaterySubcollection(eateryId, payablesCollection).doc(id).update({
        'status': status,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    } catch (e) {
      throw Exception('Failed to update payable: $e');
    }
  }

  static Future<Map<String, dynamic>> updatePayable(
    String id,
    Map<String, dynamic> payableData,
  ) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      await _eaterySubcollection(eateryId, payablesCollection).doc(id).update({
        ...payableData,
        'updatedAt': FieldValue.serverTimestamp(),
      });
      final docSnapshot =
          await _eaterySubcollection(eateryId, payablesCollection)
              .doc(id)
              .get();
      return {
        'id': id,
        ...?docSnapshot.data(),
      };
    } catch (e) {
      throw Exception('Failed to update payable: $e');
    }
  }

  static Future<void> deletePayable(String id) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      await _eaterySubcollection(eateryId, payablesCollection).doc(id).delete();
    } catch (e) {
      throw Exception('Failed to delete payable: $e');
    }
  }

  /// Finds the expense auto-posted when a bill was marked paid. Returns null
  /// when none exists so posting a payment stays idempotent.
  static Future<Map<String, dynamic>?> findExpenseByLinkedPayable(
    String payableId,
  ) async {
    final id = payableId.trim();
    if (id.isEmpty) return null;
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, expensesCollection)
            .where('linkedPayableId', isEqualTo: id)
            .limit(1)
            .get(),
      );
      if (querySnapshot.docs.isEmpty) return null;
      final doc = querySnapshot.docs.first;
      return {'id': doc.id, ...doc.data()};
    } catch (e) {
      throw Exception('Failed to look up linked payable expense: $e');
    }
  }

  /// Records an actual payment against a payable: mirrors it into the expense
  /// ledger and stores the actual amount on the payable (rolling history +
  /// average) so variable bills keep useful estimates. Idempotent per payable:
  /// any previously posted expense for this bill is removed first.
  static Future<Map<String, dynamic>> recordPayablePayment({
    required Map<String, dynamic> payable,
    required double amount,
    required String category,
    DateTime? date,
  }) async {
    final id = (payable['id'] ?? '').toString();
    if (id.isEmpty) throw Exception('Missing payable id');
    if (amount <= 0) throw Exception('Payment amount must be greater than 0');

    await _requireAdmin();
    final eateryId = await _requireCurrentEateryId();
    final paidOn = date ?? DateTime.now();

    // Remove any stale mirror before re-posting so retries never duplicate.
    final existing = await findExpenseByLinkedPayable(id);
    if (existing != null) {
      final existingId = (existing['id'] ?? '').toString();
      if (existingId.isNotEmpty) {
        await _eaterySubcollection(eateryId, expensesCollection)
            .doc(existingId)
            .delete();
      }
    }

    final vendor = (payable['vendor'] ?? '').toString().trim();
    final name = (payable['name'] ?? 'Bill').toString();
    final expense = await _writeExpense({
      'name': name,
      'category': category,
      'amount': amount,
      'date': paidOn.toIso8601String(),
      'source': 'payable_payment',
      'linkedPayableId': id,
      'paymentStatus': 'paid',
      'notes': 'Bill payment${vendor.isNotEmpty ? ' - $vendor' : ''}',
    });

    // Append to bounded history and recompute the rolling average.
    final history = <Map<String, dynamic>>[];
    final rawHistory = payable['amountHistory'];
    if (rawHistory is List) {
      for (final item in rawHistory) {
        if (item is Map) {
          history.add(Map<String, dynamic>.from(item));
        }
      }
    }
    history.add({'amount': amount, 'date': paidOn.toIso8601String()});
    const maxEntries = 12;
    final trimmed = history.length > maxEntries
        ? history.sublist(history.length - maxEntries)
        : history;
    final total = trimmed.fold<double>(0, (sum, e) {
      final v = e['amount'];
      return sum + (v is num ? v.toDouble() : 0.0);
    });
    final average = trimmed.isEmpty ? amount : total / trimmed.length;

    await _eaterySubcollection(eateryId, payablesCollection).doc(id).update({
      'lastAmount': amount,
      'lastPaidAt': FieldValue.serverTimestamp(),
      'amountHistory': trimmed,
      'averageAmount': double.parse(average.toStringAsFixed(2)),
      'status': 'paid',
      'updatedAt': FieldValue.serverTimestamp(),
    });

    return {'data': expense};
  }

  /// Removes the expense mirrored when a bill was marked paid. No-op when no
  /// linked expense exists. Used when a payment is undone.
  static Future<void> removePayablePaymentExpense(String payableId) async {
    final id = payableId.trim();
    if (id.isEmpty) return;
    await _requireAdmin();
    final eateryId = await _requireCurrentEateryId();
    final existing = await findExpenseByLinkedPayable(id);
    if (existing == null) return;
    final existingId = (existing['id'] ?? '').toString();
    if (existingId.isEmpty) return;
    await _eaterySubcollection(eateryId, expensesCollection)
        .doc(existingId)
        .delete();
  }

  // Recipe methods (retained for compatibility)
  static Future<List<Map<String, dynamic>>> getRecipes() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot =
          await _eaterySubcollection(eateryId, recipesCollection).get();

      final items = querySnapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return RecipeConsumption.normalizeRecipe(result);
      }).toList();

      items.sort((a, b) {
        final an = (a['name'] ?? '').toString().toLowerCase();
        final bn = (b['name'] ?? '').toString().toLowerCase();
        return an.compareTo(bn);
      });

      return items;
    } catch (e) {
      throw Exception('Failed to fetch recipes: $e');
    }
  }

  static Future<Map<String, dynamic>> createRecipe(
    Map<String, dynamic> recipeData,
  ) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final data = RecipeConsumption.normalizeRecipe(recipeData);
      data['eateryId'] = eateryId;
      data['createdAt'] = FieldValue.serverTimestamp();
      data['updatedAt'] = FieldValue.serverTimestamp();
      final docRef =
          await _eaterySubcollection(eateryId, recipesCollection).add(data);
      final docSnapshot = await docRef.get();
      return {
        'id': docRef.id,
        ...?docSnapshot.data(),
      };
    } catch (e) {
      throw Exception('Failed to create recipe: $e');
    }
  }

  static Future<void> updateRecipe(
      String recipeId, Map<String, dynamic> updates) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final data = updates.containsKey('ingredients')
          ? RecipeConsumption.normalizeRecipe(updates)
          : Map<String, dynamic>.from(updates);
      data['updatedAt'] = FieldValue.serverTimestamp();
      await _eaterySubcollection(eateryId, recipesCollection)
          .doc(recipeId)
          .update(data);
    } catch (e) {
      throw Exception('Failed to update recipe: $e');
    }
  }

  static Future<void> deleteRecipe(String recipeId) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final linkedMenus = await _eaterySubcollection(eateryId, menuCollection)
          .where('recipeId', isEqualTo: recipeId)
          .get();
      final batch = _firestore.batch();
      for (final doc in linkedMenus.docs) {
        batch.update(doc.reference, {
          'recipeId': '',
          'costingSource': 'manual',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      batch.delete(
          _eaterySubcollection(eateryId, recipesCollection).doc(recipeId));
      await batch.commit();
    } catch (e) {
      throw Exception('Failed to delete recipe: $e');
    }
  }

  static Future<Map<String, dynamic>?> getRecipeById(String recipeId) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final doc = await _eaterySubcollection(eateryId, recipesCollection)
          .doc(recipeId)
          .get();
      if (!doc.exists) return null;
      return RecipeConsumption.normalizeRecipe({
        'id': doc.id,
        ...?doc.data(),
      });
    } catch (e) {
      return null;
    }
  }

  static Map<String, dynamic> computeRecipeCostTotals(
      Map<String, dynamic> recipeData) {
    final data = RecipeConsumption.normalizeRecipe(recipeData);
    data['costingUpdatedAt'] = FieldValue.serverTimestamp();
    return data;
  }

  static Future<Map<String, dynamic>> createInventoryItemFromRecipe({
    required String name,
    required String category,
    required String unit,
    required double unitCost,
    double initialStock = 0.0,
    String? notes,
  }) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final normalized = name.trim().toLowerCase();
      final existing =
          await _eaterySubcollection(eateryId, inventoryCollection).get();
      for (final doc in existing.docs) {
        final data = doc.data();
        final existingName =
            (data['name'] ?? '').toString().trim().toLowerCase();
        if (existingName == normalized) {
          return {'id': doc.id, ...data, 'linkedExisting': true};
        }
      }
      final itemData = {
        'name': name.trim(),
        'category': category.trim(),
        'unit': unit.trim(),
        'unitCost': unitCost,
        'lastPurchaseCost': unitCost,
        'avgCost': unitCost,
        'currentStock': initialStock,
        'minStock': 0.0,
        'reorderPoint': 0.0,
        'maxStock': 0.0,
        'safetyStock': 0.0,
        'isActive': true,
        'consumptionMode': 'recipePending',
        'source': 'menu_recipe',
        'createdBy': 'recipe_auto_create',
        'isAutoCreated': true,
        'notes': notes ?? '',
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      };
      final docRef = await _eaterySubcollection(eateryId, inventoryCollection)
          .add(itemData);
      final doc = await docRef.get();
      return {'id': docRef.id, ...?doc.data()};
    } catch (e) {
      throw Exception('Failed to create inventory item from recipe: $e');
    }
  }

  static Future<void> linkRecipeToMenuItems({
    required String recipeId,
    required List<String> menuItemIds,
    Map<String, dynamic>? recipeCostData,
  }) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final linkedIds = menuItemIds.map((id) => id.trim()).toSet()
        ..removeWhere((id) => id.isEmpty);
      final existing = await _eaterySubcollection(eateryId, menuCollection)
          .where('recipeId', isEqualTo: recipeId)
          .get();
      final batch = _firestore.batch();
      for (final menuItemId in linkedIds) {
        final updates = <String, dynamic>{
          'recipeId': recipeId,
          'inventoryItemId': '',
          'updatedAt': FieldValue.serverTimestamp(),
        };
        if (recipeCostData != null) {
          if (recipeCostData['costPerServing'] != null) {
            updates['costPerServing'] = recipeCostData['costPerServing'];
          }
          if (recipeCostData['batchCost'] != null) {
            updates['batchCost'] = recipeCostData['batchCost'];
          }
          updates['costingSource'] = 'recipe';
        }
        batch.update(
            _eaterySubcollection(eateryId, menuCollection).doc(menuItemId),
            updates);
      }
      for (final doc in existing.docs) {
        if (linkedIds.contains(doc.id)) continue;
        batch.update(doc.reference, {
          'recipeId': '',
          'costingSource': 'manual',
          'updatedAt': FieldValue.serverTimestamp(),
        });
      }
      await batch.commit();
      await updateRecipe(recipeId, {
        'linkedMenuItemIds': linkedIds.toList(),
      });
    } catch (e) {
      throw Exception('Failed to link recipe to menu items: $e');
    }
  }

  static Future<Map<String, dynamic>> getOrderById(String orderId) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final doc = await _eaterySubcollection(eateryId, ordersCollection)
          .doc(orderId)
          .get();
      if (!doc.exists) {
        throw Exception('Order not found');
      }
      final data = doc.data() ?? <String, dynamic>{};
      return {
        'id': doc.id,
        ...data,
      };
    } catch (e) {
      throw Exception('Failed to fetch order: $e');
    }
  }

  static Future<String> generateUniqueEateryId({int length = 6}) async {
    for (var i = 0; i < 20; i++) {
      final id = _randomEateryId(length);
      final doc = await _firestore.collection(eateriesCollection).doc(id).get();
      if (!doc.exists) return id;
    }
    throw Exception('Failed to generate unique eatery id');
  }

  static Future<Map<String, dynamic>?> getEatery(String eateryId) async {
    final docSnapshot =
        await _firestore.collection(eateriesCollection).doc(eateryId).get();
    if (!docSnapshot.exists) return null;
    return {
      'id': docSnapshot.id,
      ...?docSnapshot.data(),
    };
  }

  static Future<Map<String, dynamic>> updateCurrentEateryDetails({
    String? name,
    String? address,
  }) async {
    if (name == null && address == null) {
      throw ArgumentError('At least one eatery field must be provided.');
    }

    final updates = <String, dynamic>{
      'updatedAt': FieldValue.serverTimestamp(),
    };
    if (name != null) {
      final trimmedName = name.trim();
      if (trimmedName.isEmpty || trimmedName.length > 100) {
        throw ArgumentError.value(
            name, 'name', 'Enter a name up to 100 characters');
      }
      updates['name'] = trimmedName;
    }
    if (address != null) {
      final trimmedAddress = address.trim();
      if (trimmedAddress.length > 200) {
        throw ArgumentError.value(
            address, 'address', 'Address must be 200 characters or fewer');
      }
      updates['address'] = trimmedAddress;
    }

    final uid = _auth.currentUser?.uid;
    if (uid != null) invalidateUserProfileCache(uid);
    await _requireAdmin(forceRefresh: true);
    final eateryId = await _requireCurrentEateryId();
    final docRef = _firestore.collection(eateriesCollection).doc(eateryId);
    await docRef.update(updates);

    BusinessContextBuilder.invalidate(eateryId: eateryId);
    final updated = await docRef.get();
    return {'id': updated.id, ...?updated.data()};
  }

  static Future<Map<String, dynamic>> updateCurrentEateryName(
    String name,
  ) {
    return updateCurrentEateryDetails(name: name);
  }

  static Future<Map<String, dynamic>> createEatery({
    required String eateryId,
    required String name,
    required String ownerUid,
  }) async {
    final docRef = _firestore.collection(eateriesCollection).doc(eateryId);
    final existing = await docRef.get();
    if (existing.exists) {
      throw Exception('Eatery ID already exists');
    }

    await docRef.set({
      'eateryId': eateryId,
      'name': name,
      'ownerUid': ownerUid,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });

    final docSnapshot = await docRef.get();
    _invalidateProfileCache(ownerUid);
    return {
      'id': docSnapshot.id,
      ...docSnapshot.data()!,
    };
  }

  // Initialize Firebase
  static Future<void> initializeFirebase() async {
    if (kIsWeb) {
      // Web uses hardcoded Firebase options
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: "AIzaSyAv-5-Db8gu2D1hzBZoCSFwSbeKcmWxuJM",
          authDomain: "smart-eat-2eaf7.firebaseapp.com",
          projectId: "smart-eat-2eaf7",
          storageBucket: "smart-eat-2eaf7.firebasestorage.app",
          messagingSenderId: "362576674400",
          appId: "1:362576674400:web:1ef49ac6e0d384f4eecd05",
          measurementId: "G-630LE42NK7",
        ),
      );
    } else if (defaultTargetPlatform == TargetPlatform.windows) {
      // FlutterFire desktop has no native config file, so pass the existing
      // Android app's Firebase options explicitly.
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: "AIzaSyAFb3IRH3lxjmhrp_0LPZRU5dyLWXq7KWM",
          authDomain: "smart-eat-2eaf7.firebaseapp.com",
          projectId: "smart-eat-2eaf7",
          storageBucket: "smart-eat-2eaf7.firebasestorage.app",
          messagingSenderId: "362576674400",
          appId: "1:362576674400:android:f9965ac89a4b5557eecd05",
        ),
      );
    } else {
      // Android/iOS use native configuration from google-services.json/GoogleService-Info.plist
      await Firebase.initializeApp();
    }
  }

  // Get current user
  static User? getCurrentUser() => _auth.currentUser;

  static Future<String?> getCurrentEateryId() => _getCurrentEateryId();

  /// Reads the current user's custom claims without touching Firestore.
  /// Used as a fallback when the profile document cannot be read (for example
  /// while Firestore is rate-limited) so role and eatery scoping still work.
  static Future<Map<String, dynamic>> getCurrentAuthClaims({
    bool forceRefresh = false,
  }) async {
    final user = _auth.currentUser;
    if (user == null) return const <String, dynamic>{};
    try {
      final token = await user.getIdTokenResult(forceRefresh);
      return Map<String, dynamic>.from(
        token.claims ?? const <String, dynamic>{},
      );
    } catch (error) {
      debugPrint('Unable to read auth claims: $error');
      return const <String, dynamic>{};
    }
  }

  static String? eateryIdFromClaims(Map<String, dynamic> claims) {
    for (final key in const ['eateryId', 'eatery_id', 'tenantId']) {
      final value = (claims[key] ?? '').toString().trim();
      if (value.isNotEmpty) return value;
    }
    return null;
  }

  // OPTIMIZATION: the user→eatery mapping almost never changes, but it costs
  // a Firestore round-trip that used to run before every chat message and
  // every context build. Cache it briefly and share concurrent lookups.
  static const Duration _eateryIdCacheTtl = Duration(seconds: 60);
  static String? _cachedEateryId;
  static String? _cachedEateryUid;
  static DateTime? _cachedEateryAt;
  static bool _cachedEateryValid = false;
  static Future<String?>? _eateryIdInFlight;

  static Future<String?> _getCurrentEateryId() {
    final uid = _auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      return Future.value(null);
    }

    final cachedAt = _cachedEateryAt;
    if (_cachedEateryValid &&
        _cachedEateryUid == uid &&
        cachedAt != null &&
        DateTime.now().difference(cachedAt) < _eateryIdCacheTtl) {
      return Future.value(_cachedEateryId);
    }

    return _eateryIdInFlight ??= _loadEateryId(uid);
  }

  static Future<String?> _loadEateryId(String uid) async {
    try {
      debugFirestoreRequest(
        collection: usersCollection,
        document: uid,
        operation: 'get',
        eateryId: null,
      );

      final docSnapshot =
          await _firestore.collection(usersCollection).doc(uid).get();
      if (!docSnapshot.exists) {
        _storeEateryId(uid, null);
        return null;
      }

      final data = docSnapshot.data();
      final eateryId = (data?['eateryId'] ?? '').toString().trim();
      _storeEateryId(uid, eateryId.isEmpty ? null : eateryId);
      return eateryId.isEmpty ? null : eateryId;
    } catch (error) {
      final cachedClaims = await getCurrentAuthClaims();
      var eateryId = eateryIdFromClaims(cachedClaims);
      if (eateryId == null) {
        final refreshedClaims = await getCurrentAuthClaims(forceRefresh: true);
        eateryId = eateryIdFromClaims(refreshedClaims);
      }
      if (eateryId != null) {
        _storeEateryId(uid, eateryId);
        return eateryId;
      }
      debugPrint('Unable to resolve eatery from profile or claims: $error');
      rethrow;
    } finally {
      _eateryIdInFlight = null;
    }
  }

  static void _storeEateryId(String uid, String? eateryId) {
    _cachedEateryId = eateryId;
    _cachedEateryUid = uid;
    _cachedEateryAt = DateTime.now();
    _cachedEateryValid = true;
  }

  static Future<String> _requireCurrentEateryId() async {
    final uid = _auth.currentUser?.uid;
    final collection = '$usersCollection/$uid';
    try {
      final eateryId = await _getCurrentEateryId();
      if (eateryId == null || eateryId.isEmpty) {
        throw Exception('Eatery is not set for this account');
      }
      return eateryId;
    } catch (error, stackTrace) {
      debugFirestoreError(error, stackTrace,
          collection: collection,
          document: uid,
          operation: 'get',
          eateryId: null);
      rethrow;
    }
  }

  // OPTIMIZATION: the current user's profile is read repeatedly on load (role
  // checks, display names, eatery association). Cache it briefly, de-duplicate
  // concurrent reads, and invalidate on every profile write / sign-out.
  static const Duration _profileCacheTtl = Duration(seconds: 60);
  static final Map<String, Map<String, dynamic>> _profileCache = {};
  static final Map<String, DateTime> _profileCachedAt = {};
  static final Map<String, Future<Map<String, dynamic>?>> _profileInFlight = {};

  static Map<String, dynamic>? _cachedProfileFor(String uid) {
    final cachedAt = _profileCachedAt[uid];
    if (cachedAt == null) return null;
    if (DateTime.now().difference(cachedAt) >= _profileCacheTtl) return null;
    final profile = _profileCache[uid];
    return profile == null ? null : Map<String, dynamic>.from(profile);
  }

  static void _storeProfile(String uid, Map<String, dynamic>? profile) {
    _profileCachedAt[uid] = DateTime.now();
    if (profile == null) {
      _profileCache.remove(uid);
    } else {
      _profileCache[uid] = profile;
    }
  }

  static void _invalidateProfileCache([String? uid]) {
    if (uid == null) {
      _profileCache.clear();
      _profileCachedAt.clear();
    } else {
      _profileCache.remove(uid);
      _profileCachedAt.remove(uid);
    }
  }

  static Future<Map<String, dynamic>?> _fetchUserProfile(String uid) async {
    debugFirestoreRequest(
      collection: usersCollection,
      document: uid,
      operation: 'get',
      eateryId: null,
    );
    final doc = await _firestore.collection(usersCollection).doc(uid).get();
    if (!doc.exists) return null;
    final data = doc.data();
    final profile = <String, dynamic>{
      'id': doc.id,
      ...(data ?? const <String, dynamic>{}),
      'uid': doc.id,
    };
    _storeProfile(uid, profile);
    return Map<String, dynamic>.from(profile);
  }

  static Future<Map<String, dynamic>?> _loadUserProfile(String uid) {
    if (uid.isEmpty) return Future.value(null);
    final cached = _cachedProfileFor(uid);
    if (cached != null) return Future.value(cached);
    final inFlight = _profileInFlight[uid];
    if (inFlight != null) return inFlight;
    final future = () async {
      try {
        return await _fetchUserProfile(uid);
      } finally {
        _profileInFlight.remove(uid);
      }
    }();
    _profileInFlight[uid] = future;
    return future;
  }

  static Future<Map<String, dynamic>> _requireCurrentUserProfile({
    bool forceRefresh = false,
  }) async {
    final uid = _auth.currentUser?.uid;
    if (uid == null || uid.isEmpty) {
      throw Exception('Not authenticated');
    }
    if (forceRefresh) invalidateUserProfileCache(uid);
    try {
      final profile = await _loadUserProfile(uid);
      if (profile != null) return profile;

      final claims = await getCurrentAuthClaims(forceRefresh: forceRefresh);
      final hasRoleClaim =
          (claims['role'] ?? '').toString().trim().isNotEmpty ||
              claims.containsKey('isAdmin');
      final eateryId = eateryIdFromClaims(claims);
      if (hasRoleClaim && eateryId != null) {
        final fallbackProfile = <String, dynamic>{
          ...claims,
          'uid': uid,
          'id': uid,
          'eateryId': eateryId,
        };
        _storeProfile(uid, fallbackProfile);
        return Map<String, dynamic>.from(fallbackProfile);
      }
      throw Exception('User profile not found');
    } catch (error, stackTrace) {
      debugFirestoreError(error, stackTrace,
          collection: usersCollection,
          document: uid,
          operation: 'get',
          eateryId: null);
      rethrow;
    }
  }

  static Future<void> _requireAdmin({bool forceRefresh = false}) async {
    final profile =
        await _requireCurrentUserProfile(forceRefresh: forceRefresh);
    if (!isAdminUser(profile)) {
      throw Exception('Access denied');
    }
  }

  static Future<Map<String, dynamic>> _requireStaffOrAdmin() async {
    final profile = await _requireCurrentUserProfile();
    final role = (profile['role'] ?? '').toString().trim().toLowerCase();
    final dynamic isAdminRaw = profile['isAdmin'];
    final bool isAdminFlag = isAdminRaw == true ||
        isAdminRaw == 1 ||
        (isAdminRaw is String && isAdminRaw.toLowerCase().trim() == 'true');
    final isAdmin = isAdminFlag || role == 'admin';
    final isStaff = role == 'staff';
    final bool approved = profile['approved'] != false;

    if (!isAdmin && !(isStaff && approved)) {
      throw Exception('Access denied');
    }
    return profile;
  }

  static String _norm(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[^a-z0-9\s]'), '')
        .trim();
  }

  // Aggressive error extraction for Flutter web boxed errors
  static String _extractErrorDetails(dynamic e) {
    if (e is FirebaseException) {
      final code = (e.code).toString().trim();
      final msg = (e.message ?? '').toString().trim();
      return msg.isEmpty
          ? 'Firebase error: $code'
          : 'Firebase error: $code — $msg';
    }

    // Handle the specific Flutter web boxed error case
    final errorString = e.toString();
    if (errorString.contains('Dart exception thrown from converted Future')) {
      // Try to extract nested error using safe property access
      dynamic nestedError;
      try {
        // Use hasProperty check before accessing
        final hasErrorProp = (e as dynamic).hasProperty != null
            ? (e as dynamic).hasProperty('error')
            : true;
        if (hasErrorProp) {
          nestedError = (e as dynamic).error;
        }
      } catch (_) {
        nestedError = null;
      }

      if (nestedError != null) {
        // Recursively extract from nested error
        final nestedStr = _extractErrorDetails(nestedError);
        if (nestedStr.isNotEmpty &&
            !nestedStr
                .contains('Dart exception thrown from converted Future')) {
          return nestedStr;
        }
        // If recursive extraction didn't work, try toString on nested
        try {
          final nestedToStr = nestedError.toString();
          if (nestedToStr.isNotEmpty &&
              !nestedToStr
                  .contains('Dart exception thrown from converted Future')) {
            return nestedToStr;
          }
        } catch (_) {}
      }

      // Try to get message property safely
      dynamic messageObj;
      try {
        messageObj = (e as dynamic).message;
      } catch (_) {}

      if (messageObj != null) {
        final msgStr = messageObj.toString();
        if (msgStr.isNotEmpty &&
            !msgStr.contains('Dart exception thrown from converted Future')) {
          return msgStr;
        }
      }

      // Fallback: return a cleaned-up version
      return 'Transaction failed. Please try again or check inventory levels.';
    }

    dynamic current = e;
    for (int i = 0; i < 5; i++) {
      if (current is FirebaseException) {
        final code = (current.code).toString().trim();
        final msg = (current.message ?? '').toString().trim();
        return msg.isEmpty
            ? 'Firebase error: $code'
            : 'Firebase error: $code — $msg';
      }

      // Try to access JS properties using dynamic - with safe guards
      dynamic errorObj;
      dynamic messageObj;
      dynamic codeObj;

      try {
        errorObj = (current as dynamic).error;
      } catch (_) {}

      try {
        messageObj = (current as dynamic).message;
      } catch (_) {}

      try {
        codeObj = (current as dynamic).code;
      } catch (_) {}

      // If we have a nested error object, try to extract from it
      if (errorObj != null) {
        // If the wrapper error is the generic converted-future message,
        // try unwrapping the nested error directly.
        final wrapperStr = current.toString();
        if (wrapperStr.contains('Dart exception thrown from Future') ||
            wrapperStr
                .contains('Dart exception thrown from converted Future')) {
          try {
            final nested = _extractErrorDetails(errorObj);
            if (nested.isNotEmpty &&
                !nested
                    .contains('Dart exception thrown from converted Future')) {
              return nested;
            }
          } catch (_) {}
        }

        // Try to convert error object to string
        String errorStr;
        try {
          errorStr = errorObj.toString();
        } catch (_) {
          errorStr = '';
        }

        // If it's not a generic wrapper, use it
        if (errorStr.isNotEmpty &&
            !errorStr.contains('Dart exception thrown from converted Future') &&
            !errorStr.contains('[object Object]')) {
          return errorStr;
        }

        // Try to get nested error properties
        dynamic nestedMessage;
        dynamic nestedCode;
        try {
          (errorObj as dynamic).error;
        } catch (_) {}

        try {
          nestedMessage = (errorObj as dynamic).message;
        } catch (_) {}

        try {
          nestedCode = (errorObj as dynamic).code;
        } catch (_) {}

        if (nestedMessage != null) {
          final msg = nestedMessage.toString();
          if (msg.isNotEmpty) {
            final code = nestedCode?.toString() ?? '';
            if (code.isNotEmpty) {
              return 'Firebase error: $code — $msg';
            }
            return msg;
          }
        }

        // Unwrap to next level
        current = errorObj;
        continue;
      }

      // If no nested error but we have a message, use it
      if (messageObj != null) {
        final msg = messageObj.toString();
        if (msg.isNotEmpty &&
            !msg.contains('Dart exception thrown from converted Future')) {
          final code = codeObj?.toString() ?? '';
          if (code.isNotEmpty) {
            return 'Firebase error: $code — $msg';
          }
          return msg;
        }
      }

      break;
    }
    return current.toString();
  }

  // Auth methods
  static Future<UserCredential> signInWithEmailAndPassword(
    String email,
    String password,
  ) async {
    return await _auth.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
  }

  static Future<UserCredential> createUserWithEmailAndPassword(
    String email,
    String password,
  ) async {
    return await _auth.createUserWithEmailAndPassword(
      email: email,
      password: password,
    );
  }

  static Future<void> signOut() async {
    await _auth.signOut();
    _invalidateProfileCache();
    BusinessContextBuilder.invalidate();
    _cachedEateryValid = false;
    _cachedEateryId = null;
    _cachedEateryUid = null;
    _cachedEateryAt = null;
  }

  // Firestore methods
  static CollectionReference<Map<String, dynamic>> getCollection(
    String collectionName,
  ) {
    return _firestore.collection(collectionName);
  }

  // Menu methods
  static Future<List<Map<String, dynamic>>> getMenuItems() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, menuCollection).get(),
      );

      final items = querySnapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();

      items.sort((a, b) {
        final aCreated = a['createdAt'];
        final bCreated = b['createdAt'];
        final aDate = aCreated is Timestamp
            ? aCreated.toDate()
            : aCreated is DateTime
                ? aCreated
                : DateTime.tryParse(aCreated?.toString() ?? '');
        final bDate = bCreated is Timestamp
            ? bCreated.toDate()
            : bCreated is DateTime
                ? bCreated
                : DateTime.tryParse(bCreated?.toString() ?? '');
        if (aDate == null && bDate == null) return 0;
        if (aDate == null) return 1;
        if (bDate == null) return -1;
        return bDate.compareTo(aDate);
      });

      return items;
    } catch (e) {
      throw Exception('Failed to fetch menu items: $e');
    }
  }

  static Stream<List<Map<String, dynamic>>> getMenuItemsStream() async* {
    final eateryId = await _getCurrentEateryId();
    if (eateryId == null || eateryId.isEmpty) {
      throw Exception('No eatery selected');
    }

    yield* _eaterySubcollection(eateryId, menuCollection)
        .snapshots()
        .map((snapshot) {
      final items = snapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();

      items.sort((a, b) {
        final aCreated = a['createdAt'];
        final bCreated = b['createdAt'];
        final aDate = aCreated is Timestamp
            ? aCreated.toDate()
            : aCreated is DateTime
                ? aCreated
                : DateTime.tryParse(aCreated?.toString() ?? '');
        final bDate = bCreated is Timestamp
            ? bCreated.toDate()
            : bCreated is DateTime
                ? bCreated
                : DateTime.tryParse(bCreated?.toString() ?? '');
        if (aDate == null && bDate == null) return 0;
        if (aDate == null) return 1;
        if (bDate == null) return -1;
        return bDate.compareTo(aDate);
      });

      return items;
    });
  }

  static Future<void> _setRecipeMenuLink({
    required String recipeId,
    required String menuItemId,
    required bool linked,
  }) async {
    if (recipeId.trim().isEmpty || menuItemId.trim().isEmpty) return;
    final eateryId = await _requireCurrentEateryId();
    final ref = _eaterySubcollection(eateryId, recipesCollection).doc(recipeId);
    final snap = await ref.get();
    if (!snap.exists) return;
    final rawIds = snap.data()?['linkedMenuItemIds'];
    final ids = rawIds is List
        ? rawIds.map((id) => id.toString()).where((id) => id.isNotEmpty).toSet()
        : <String>{};
    if (linked) {
      ids.add(menuItemId);
    } else {
      ids.remove(menuItemId);
    }
    await ref.update({
      'linkedMenuItemIds': ids.toList(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
  }

  static Future<Map<String, dynamic>> createMenuItem(
    Map<String, dynamic> menuData,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final data = Map<String, dynamic>.from(menuData);
      final recipeId = (data['recipeId'] ?? '').toString().trim();
      final inventoryItemId = (data['inventoryItemId'] ?? '').toString().trim();
      if (recipeId.isNotEmpty && inventoryItemId.isNotEmpty) {
        throw Exception(
          'Choose either a recipe or a direct inventory link, not both.',
        );
      }
      if (recipeId.isNotEmpty) data['inventoryItemId'] = '';
      if (inventoryItemId.isNotEmpty) data['recipeId'] = '';

      final docRef = await _eaterySubcollection(eateryId, menuCollection).add({
        ...data,
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
      if (recipeId.isNotEmpty) {
        await _setRecipeMenuLink(
          recipeId: recipeId,
          menuItemId: docRef.id,
          linked: true,
        );
      }

      final docSnapshot = await docRef.get();
      BusinessContextBuilder.invalidate();
      return {
        'id': docRef.id,
        ...docSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to create menu item: $e');
    }
  }

  static Future<Map<String, dynamic>> updateMenuItem(
    String id,
    Map<String, dynamic> updates,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final existing =
          await _eaterySubcollection(eateryId, menuCollection).doc(id).get();
      if (!existing.exists) {
        throw Exception('Menu item not found');
      }
      final existingEateryId =
          (existing.data()?['eateryId'] ?? '').toString().trim();
      if (existingEateryId.isNotEmpty && existingEateryId != eateryId) {
        throw Exception('Access denied');
      }

      final existingData = existing.data() ?? <String, dynamic>{};
      final oldRecipeId = (existingData['recipeId'] ?? '').toString().trim();
      final data = Map<String, dynamic>.from(updates);
      var newRecipeId = data.containsKey('recipeId')
          ? (data['recipeId'] ?? '').toString().trim()
          : oldRecipeId;
      var newInventoryItemId = data.containsKey('inventoryItemId')
          ? (data['inventoryItemId'] ?? '').toString().trim()
          : (existingData['inventoryItemId'] ?? '').toString().trim();

      if (newRecipeId.isNotEmpty && newInventoryItemId.isNotEmpty) {
        if (data.containsKey('inventoryItemId') &&
            !data.containsKey('recipeId')) {
          newRecipeId = '';
          data['recipeId'] = '';
        } else {
          newInventoryItemId = '';
          data['inventoryItemId'] = '';
        }
      }

      await _eaterySubcollection(eateryId, menuCollection).doc(id).update({
        ...data,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      if (oldRecipeId != newRecipeId) {
        if (oldRecipeId.isNotEmpty) {
          await _setRecipeMenuLink(
            recipeId: oldRecipeId,
            menuItemId: id,
            linked: false,
          );
        }
        if (newRecipeId.isNotEmpty) {
          await _setRecipeMenuLink(
            recipeId: newRecipeId,
            menuItemId: id,
            linked: true,
          );
        }
      }

      final docSnapshot =
          await _eaterySubcollection(eateryId, menuCollection).doc(id).get();
      BusinessContextBuilder.invalidate();
      return {
        'id': docSnapshot.id,
        ...docSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to update menu item: $e');
    }
  }

  static Future<void> deleteMenuItem(String id) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final existing =
          await _eaterySubcollection(eateryId, menuCollection).doc(id).get();
      if (!existing.exists) {
        return;
      }
      final existingEateryId =
          (existing.data()?['eateryId'] ?? '').toString().trim();
      if (existingEateryId.isNotEmpty && existingEateryId != eateryId) {
        throw Exception('Access denied');
      }
      final recipeId = (existing.data()?['recipeId'] ?? '').toString().trim();
      await _eaterySubcollection(eateryId, menuCollection).doc(id).delete();
      if (recipeId.isNotEmpty) {
        await _setRecipeMenuLink(
          recipeId: recipeId,
          menuItemId: id,
          linked: false,
        );
      }
      BusinessContextBuilder.invalidate();
    } catch (e) {
      throw Exception('Failed to delete menu item: $e');
    }
  }

  static bool _isDrinkMenu(Map<String, dynamic> menu) {
    final category = _norm((menu['category'] ?? '').toString());
    if (category == 'drink' || category == 'drinks') return true;
    final categories = menu['categories'];
    if (categories is! List) return false;
    return categories.any((value) {
      final normalized = _norm(value.toString());
      return normalized == 'drink' || normalized == 'drinks';
    });
  }

  static double _asDouble(dynamic value, [double fallback = 0.0]) {
    if (value is num) return value.toDouble();
    return double.tryParse(value?.toString() ?? '') ?? fallback;
  }

  static double _positiveCost(dynamic value) {
    final parsed = value is num
        ? value.toDouble()
        : double.tryParse(value?.toString().trim() ?? '');
    return parsed != null && parsed > 0 ? parsed : 0.0;
  }

  static double _inventoryUnitCost(Map<String, dynamic> inventory) {
    final unit = _positiveCost(inventory['unitCost']);
    if (unit > 0) return unit;
    final lastPurchase = _positiveCost(inventory['lastPurchaseCost']);
    if (lastPurchase > 0) return lastPurchase;
    return _positiveCost(inventory['avgCost']);
  }

  static Future<List<Map<String, dynamic>>> _loadInventoryForDeduction(
    String eateryId,
  ) async {
    final snap =
        await _eaterySubcollection(eateryId, inventoryCollection).get();
    return snap.docs
        .map((doc) => <String, dynamic>{'id': doc.id, ...doc.data()})
        .toList();
  }

  static Future<_OrderDeductionResult> _applyOrderDeduction({
    required Transaction tx,
    required String eateryId,
    required String orderId,
    required List<Map<String, dynamic>> orderItems,
    required List<Map<String, dynamic>> inventory,
    String? performedBy,
    bool staffMeal = false,
  }) async {
    final menuIds = <String>{};
    for (final item in orderItems) {
      final menuItemId =
          (item['menuItemId'] ?? item['menuId'] ?? '').toString().trim();
      final quantity = item['quantity'] is num
          ? (item['quantity'] as num).toInt()
          : int.tryParse(item['quantity']?.toString() ?? '') ?? 0;
      if (menuItemId.isNotEmpty && quantity > 0) menuIds.add(menuItemId);
    }

    if (menuIds.isEmpty) {
      return _OrderDeductionResult(
        plan: const RecipeConsumptionPlan(
          lines: [],
          requiredByInventoryId: {},
          perServingByMenuId: {},
          inventoryNameById: {},
          inventoryUnitById: {},
          recipeMenuItemIds: {},
        ),
        nextStockById: const {},
        lowStockItems: const [],
      );
    }

    final menuRefs = {
      for (final id in menuIds)
        id: _eaterySubcollection(eateryId, menuCollection).doc(id),
    };
    final menuSnaps =
        await Future.wait(menuRefs.values.map((ref) => tx.get(ref)));
    final menuById = <String, Map<String, dynamic>>{};
    for (final snap in menuSnaps) {
      if (!snap.exists) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'not-found',
          message: 'Menu item not found (id: ${snap.id}).',
        );
      }
      final data = snap.data() ?? <String, dynamic>{};
      final menuEateryId = (data['eateryId'] ?? '').toString().trim();
      if (menuEateryId.isEmpty || menuEateryId != eateryId) {
        throw Exception('Access denied');
      }
      menuById[snap.id] = {'id': snap.id, ...data};
    }

    final recipeIds = <String>{};
    for (final menu in menuById.values) {
      final recipeId = (menu['recipeId'] ?? '').toString().trim();
      if (recipeId.isNotEmpty) recipeIds.add(recipeId);
    }
    final recipeRefs = {
      for (final id in recipeIds)
        id: _eaterySubcollection(eateryId, recipesCollection).doc(id),
    };
    final recipeSnaps =
        await Future.wait(recipeRefs.values.map((ref) => tx.get(ref)));
    final recipeById = <String, Map<String, dynamic>>{};
    for (final snap in recipeSnaps) {
      if (!snap.exists) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'not-found',
          message: 'Recipe not found (id: ${snap.id}).',
        );
      }
      recipeById[snap.id] = {'id': snap.id, ...?snap.data()};
    }

    final inventoryById = RecipeConsumption.indexById(inventory);
    final inventoryByName = RecipeConsumption.indexByName(inventory);

    final resolvedMenuById = <String, Map<String, dynamic>>{};
    for (final entry in menuById.entries) {
      final menu = Map<String, dynamic>.from(entry.value);
      final recipeId = (menu['recipeId'] ?? '').toString().trim();
      final inventoryItemId = (menu['inventoryItemId'] ?? '').toString().trim();
      if (recipeId.isEmpty && inventoryItemId.isEmpty && _isDrinkMenu(menu)) {
        final match = inventoryByName[_norm((menu['name'] ?? '').toString())];
        final matchId = (match?['id'] ?? '').toString().trim();
        if (matchId.isNotEmpty) menu['inventoryItemId'] = matchId;
      }
      resolvedMenuById[entry.key] = menu;
    }

    final plan = RecipeConsumption.buildPlan(
      orderItems: orderItems,
      menuById: resolvedMenuById,
      recipeById: recipeById,
      inventoryById: inventoryById,
      inventoryByName: inventoryByName,
    );

    final stockIds = plan.requiredByInventoryId.keys.toList();
    final stockSnaps = await Future.wait(
      stockIds.map(
        (id) => tx.get(
          _eaterySubcollection(eateryId, inventoryCollection).doc(id),
        ),
      ),
    );
    final txInventoryById = <String, Map<String, dynamic>>{};
    for (final snap in stockSnaps) {
      if (snap.exists) {
        txInventoryById[snap.id] = {
          'id': snap.id,
          ...?snap.data(),
        };
      }
    }

    final movementIdPrefix =
        orderConsumptionMovementPrefix(staffMeal: staffMeal);
    final movementIds = plan.requiredByInventoryId.keys.toList();
    final movementSnaps = await Future.wait(
      movementIds.map(
        (id) => tx.get(
          _eaterySubcollection(eateryId, stockMovementsCollection)
              .doc(orderConsumptionMovementId(
            orderId,
            id,
            prefix: movementIdPrefix,
          )),
        ),
      ),
    );
    final movementExistsById = <String, bool>{
      for (var index = 0; index < movementIds.length; index++)
        movementIds[index]: movementSnaps[index].exists,
    };

    final nextStockById = <String, double>{};
    for (final entry in plan.requiredByInventoryId.entries) {
      final inventoryItemId = entry.key;
      final required = entry.value;
      final inventoryItem = txInventoryById[inventoryItemId];
      if (inventoryItem == null) {
        throw Exception('Inventory item not found: $inventoryItemId');
      }
      final currentStock = _asDouble(inventoryItem['currentStock'], -1);
      if (currentStock < 0) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'failed-precondition',
          message:
              'Inventory item ${(inventoryItem['name'] ?? 'Unknown').toString()} has no currentStock set (id: $inventoryItemId).',
        );
      }
      final nextStock = currentStock - required;
      if (nextStock < -0.000001) {
        throw FirebaseException(
          plugin: 'cloud_firestore',
          code: 'failed-precondition',
          message:
              'Insufficient inventory stock for ${(inventoryItem['name'] ?? 'item').toString()} (need ${required.toStringAsFixed(3)}, available ${currentStock.toStringAsFixed(3)}).',
        );
      }
      nextStockById[inventoryItemId] = max(0.0, nextStock);
    }

    final remainingServings = RecipeConsumption.remainingServings(
      plan: plan,
      nextStockById: nextStockById,
    );
    final lowStockItems = <Map<String, dynamic>>[];

    for (final entry in plan.requiredByInventoryId.entries) {
      final inventoryItemId = entry.key;
      final required = entry.value;
      final inventoryItem = txInventoryById[inventoryItemId]!;
      final currentStock = _asDouble(inventoryItem['currentStock'], 0.0);
      final nextStock = nextStockById[inventoryItemId] ?? 0.0;
      tx.update(
        _eaterySubcollection(eateryId, inventoryCollection)
            .doc(inventoryItemId),
        {
          'currentStock': nextStock,
          'updatedAt': FieldValue.serverTimestamp(),
        },
      );

      final movementRef =
          _eaterySubcollection(eateryId, stockMovementsCollection).doc(
        orderConsumptionMovementId(
          orderId,
          inventoryItemId,
          prefix: movementIdPrefix,
        ),
      );
      if (movementExistsById[inventoryItemId] != true) {
        final unitCostAtEvent = _inventoryUnitCost(inventoryItem);
        final serverTime = FieldValue.serverTimestamp();
        final isDirect = plan.lines.any((line) =>
            line.inventoryItemId == inventoryItemId && line.source == 'direct');
        final movement = buildOrderConsumptionMovement(
          orderId: orderId,
          eateryId: eateryId,
          itemId: inventoryItemId,
          qtyBeforeBase: currentStock,
          qtyAfterBase: nextStock,
          changeBase: -required,
          unitCostAtEvent: unitCostAtEvent,
          timestamp: serverTime,
          performedBy: performedBy,
          referenceType: orderConsumptionReferenceType(staffMeal: staffMeal),
          reasonCode: orderConsumptionReasonCode(
              direct: isDirect, staffMeal: staffMeal),
          idPrefix: movementIdPrefix,
        );
        tx.set(movementRef, movement);
      }

      final minStock = _asDouble(inventoryItem['minStock'], 5.0);
      if (nextStock <= minStock) {
        lowStockItems.add({
          'id': inventoryItemId,
          'name': (inventoryItem['name'] ?? 'Unknown').toString(),
          'currentStock': nextStock,
          'minStock': minStock,
          'unit': (inventoryItem['unit'] ?? '').toString(),
          'isInventory': true,
        });
      }
    }

    for (final menuItemId in menuIds) {
      final menu = resolvedMenuById[menuItemId]!;
      final menuRef =
          _eaterySubcollection(eateryId, menuCollection).doc(menuItemId);
      if (plan.recipeMenuItemIds.contains(menuItemId)) {
        final servings = remainingServings[menuItemId] ?? 0;
        tx.update(menuRef, {
          'availableServings': servings,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        continue;
      }
      final inventoryItemId = (menu['inventoryItemId'] ?? '').toString().trim();
      if (inventoryItemId.isNotEmpty) {
        final nextStock = nextStockById[inventoryItemId] ??
            _asDouble(
              txInventoryById[inventoryItemId]?['currentStock'] ??
                  inventoryById[inventoryItemId]?['currentStock'],
            );
        final manualAvailability = menu['isAvailable'];
        final manualOn = manualAvailability is bool ? manualAvailability : true;
        tx.update(menuRef, {
          'inventoryItemId': inventoryItemId,
          'availableServings': nextStock,
          'isAvailable': manualOn && nextStock > 0,
          'updatedAt': FieldValue.serverTimestamp(),
        });
        continue;
      }
    }

    return _OrderDeductionResult(
      plan: plan,
      nextStockById: nextStockById,
      lowStockItems: lowStockItems,
    );
  }

  // Order methods
  static Future<Map<String, dynamic>> createOrder(
    Map<String, dynamic> orderData, {
    String? orderId,
    String status = 'pending',
  }) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final ordersRef = _eaterySubcollection(eateryId, ordersCollection);
      // Resolved before the transaction so the same reference is checked and
      // written, even when Firestore retries the transaction.
      final docRef = orderId != null && orderId.trim().isNotEmpty
          ? ordersRef.doc(orderId.trim())
          : ordersRef.doc();

      final orderStatus =
          status.trim().toLowerCase() == 'completed' ? 'completed' : 'pending';
      final isCompleted = orderStatus == 'completed';

      final rawItems =
          (orderData['items'] as List?)?.cast<dynamic>() ?? const [];
      final items = rawItems
          .map((raw) {
            if (raw is Map<String, dynamic>) return raw;
            if (raw is Map) return Map<String, dynamic>.from(raw);
            return <String, dynamic>{};
          })
          .where((item) => item.isNotEmpty)
          .toList();
      final totalAmount = (orderData['totalAmount'] as num?)?.toDouble() ?? 0.0;

      final currentUser = _auth.currentUser;
      final createdByUid = currentUser?.uid ?? '';
      final userProfile = await _requireCurrentUserProfile();
      await StaffShiftGate.requireOpenShiftForStaff(
        db: _firestore,
        eateryId: eateryId,
        uid: createdByUid,
        role: (userProfile['role'] ?? '').toString(),
      );
      final firstName = (userProfile['firstName'] ?? '').toString().trim();
      final lastName = (userProfile['lastName'] ?? '').toString().trim();
      final createdByName = [
        (userProfile['name'] ?? '').toString().trim(),
        '$firstName $lastName'.trim(),
        (userProfile['displayName'] ?? '').toString().trim(),
        (currentUser?.displayName ?? '').toString().trim(),
        (userProfile['email'] ?? currentUser?.email ?? '').toString().trim(),
      ].firstWhere((value) => value.isNotEmpty, orElse: () => 'Unknown');

      final inventory = isCompleted
          ? await _loadInventoryForDeduction(eateryId)
          : const <Map<String, dynamic>>[];

      final transactionResult = await _runTrackedTransaction(
        'create-order',
        (tx) async {
          final existingSnap = await tx.get(docRef);
          final incomingDeductions = orderData['inventoryDeductions'];
          final decision = planCreateOrderIdempotency(
            documentExists: existingSnap.exists,
            documentId: docRef.id,
            existingData: existingSnap.data(),
            requestedCompleted: isCompleted,
            inventoryDeducted: orderData['inventoryDeducted'] == true,
            hasDeductionSnapshot:
                incomingDeductions is List && incomingDeductions.isNotEmpty,
          );
          if (decision.isDuplicate) {
            return {
              'duplicate': true,
              'existingOrder': decision.existingOrder,
            };
          }

          var lowStockItems = <Map<String, dynamic>>[];
          RecipeConsumptionPlan? plan;

          if (decision.deductStock) {
            final deduction = await _applyOrderDeduction(
              tx: tx,
              eateryId: eateryId,
              orderId: docRef.id,
              orderItems: items,
              inventory: inventory,
              performedBy: createdByUid,
            );
            lowStockItems = deduction.lowStockItems;
            plan = deduction.plan;
          }

          final orderFields = <String, dynamic>{
            ...orderData,
            'items': items,
            'eateryId': eateryId,
            'createdAt': FieldValue.serverTimestamp(),
            'status': orderStatus,
            'createdBy': createdByUid,
            'createdByName': createdByName,
            'inventoryDeducted': isCompleted,
            if (decision.deductStock)
              'inventoryDeductions': plan?.toJsonLines() ?? [],
            if (decision.deductStock)
              'inventoryPerServing': plan?.perServingByMenuId ?? {},
            if (isCompleted) 'completedAt': FieldValue.serverTimestamp(),
            'updatedAt': FieldValue.serverTimestamp(),
          };

          tx.set(docRef, orderFields);

          return {'docRef': docRef, 'lowStockItems': lowStockItems};
        },
        eateryId: eateryId,
      );

      if (transactionResult['duplicate'] == true) {
        return Map<String, dynamic>.from(
            transactionResult['existingOrder'] as Map<String, dynamic>);
      }

      final result = transactionResult['docRef'] as DocumentReference;
      final lowStockItems =
          (transactionResult['lowStockItems'] as List?)?.map((e) {
                return Map<String, dynamic>.from(e as Map);
              }).toList() ??
              <Map<String, dynamic>>[];

      final docSnapshot = await result.get();
      final docData = Map<String, dynamic>.from(
          (docSnapshot.data() as Map?) ?? <String, dynamic>{});
      final orderResult = {
        'id': result.id,
        ...docData,
      };

      try {
        for (final lowStock in lowStockItems) {
          await NotificationService().showLowStockNotification(
            itemName: lowStock['name'] as String,
            currentStock: (lowStock['currentStock'] as num).toDouble(),
            minStock: (lowStock['minStock'] as num).toDouble(),
          );
          try {
            await SmsService.sendLowStock(
              eateryId: eateryId,
              itemId: (lowStock['id'] ?? '').toString().isNotEmpty
                  ? (lowStock['id'] ?? '').toString()
                  : (lowStock['name'] ?? '').toString(),
              itemName: lowStock['name'] as String,
              currentStock: (lowStock['currentStock'] as num).toDouble(),
              unit: (lowStock['unit'] ?? '').toString(),
              threshold: (lowStock['minStock'] as num).toDouble(),
            );
          } catch (_) {}
        }
      } catch (_) {}

      try {
        await NotificationService().showOrderCreatedNotification(
          orderId: result.id,
          creatorName: createdByName,
          total: totalAmount,
          itemCount: items.length,
        );
      } catch (_) {}

      BusinessContextBuilder.invalidate();
      return orderResult;
    } on FirebaseException catch (e) {
      final msg = _extractErrorDetails(e);
      throw Exception(msg.isEmpty ? 'Failed to create order: ${e.code}' : msg);
    } catch (e) {
      final msg = _extractErrorDetails(e);
      throw Exception(msg.isEmpty
          ? 'Failed to create order: $e'
          : 'Failed to create order: $msg');
    }
  }

  static Future<List<Map<String, dynamic>>> getPendingOrders(
      {int limit = 20}) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      if (limit <= 0) return const [];

      // Single-field query: ordering by `status` + `createdAt` needs a
      // composite index that is not provisioned, so run the equality query
      // only and sort on the client.
      final querySnapshot = await _withRetry(
        () => _eaterySubcollection(eateryId, ordersCollection)
            .where('status', isEqualTo: 'pending')
            .get(),
      );

      final orders = querySnapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();

      DateTime? parseCreatedAt(dynamic createdAt) {
        if (createdAt is Timestamp) return createdAt.toDate();
        if (createdAt is DateTime) return createdAt;
        return DateTime.tryParse(createdAt?.toString() ?? '');
      }

      orders.sort((a, b) {
        final aDate = parseCreatedAt(a['createdAt']);
        final bDate = parseCreatedAt(b['createdAt']);
        if (aDate == null && bDate == null) return 0;
        if (aDate == null) return 1;
        if (bDate == null) return -1;
        return bDate.compareTo(aDate);
      });

      if (orders.length > limit) {
        return orders.take(limit).toList();
      }
      return orders;
    } catch (e) {
      throw Exception('Failed to fetch pending orders: $e');
    }
  }

  static Future<Map<String, dynamic>> addItemsToPendingOrder(
    String orderId,
    List<Map<String, dynamic>> itemsToAdd, {
    String? addRequestId,
  }) async {
    if (orderId.trim().isEmpty) {
      throw Exception('Order ID is required');
    }
    if (itemsToAdd.isEmpty) {
      throw Exception('No items to add');
    }

    try {
      final eateryId = await _requireCurrentEateryId();
      final orderRef =
          _eaterySubcollection(eateryId, ordersCollection).doc(orderId);

      final sanitizedAddedItems = itemsToAdd.map((it) {
        final menuItemId = (it['menuItemId'] ?? '').toString().trim();
        final name = (it['name'] ?? '').toString();
        final qtyRaw = it['quantity'];
        final qty = qtyRaw is num
            ? qtyRaw.toInt()
            : int.tryParse((qtyRaw ?? '').toString()) ?? 0;
        final priceRaw = it['price'];
        final price = priceRaw is num
            ? priceRaw.toDouble()
            : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;
        final subtotal = price * qty;
        return {
          'menuItemId': menuItemId,
          'name': name,
          'quantity': qty,
          'price': price,
          'subtotal': subtotal,
        };
      }).toList();

      final Map<String, dynamic> updated = await _runTrackedTransaction(
        'add-items-to-order',
        (tx) async {
          final orderSnap = await tx.get(orderRef);
          if (!orderSnap.exists) {
            throw FirebaseException(
              plugin: 'cloud_firestore',
              message: 'Order not found',
            );
          }
          final order = orderSnap.data() ?? <String, dynamic>{};
          final orderEateryId = (order['eateryId'] ?? '').toString().trim();
          if (orderEateryId.isEmpty || orderEateryId != eateryId) {
            throw FirebaseException(
              plugin: 'cloud_firestore',
              message: 'Access denied (eatery mismatch)',
            );
          }

          final requestIds = recordedAddRequestIds(order['addRequestIds']);
          if (isDuplicateAddRequest(requestIds, addRequestId ?? '')) {
            return {
              'id': orderRef.id,
              ...order,
              'duplicateRequest': true,
            };
          }

          final status =
              (order['status'] ?? '').toString().trim().toLowerCase();
          if (status != 'pending') {
            throw FirebaseException(
              plugin: 'cloud_firestore',
              message: 'Only pending orders can be updated (status: $status)',
            );
          }

          List<Map<String, dynamic>> existing = (order['items'] as List?)
                  ?.map((e) {
                    if (e is Map<String, dynamic>) return e;
                    if (e is Map) return Map<String, dynamic>.from(e);
                    return <String, dynamic>{};
                  })
                  .where((e) => e.isNotEmpty)
                  .toList() ??
              <Map<String, dynamic>>[];

          final byMenuId = <String, Map<String, dynamic>>{};
          for (final it in existing) {
            final menuItemId = (it['menuItemId'] ?? '').toString().trim();
            if (menuItemId.isEmpty) continue;
            byMenuId[menuItemId] = Map<String, dynamic>.from(it);
          }

          for (final it in itemsToAdd) {
            final menuItemId = (it['menuItemId'] ?? '').toString().trim();
            if (menuItemId.isEmpty) {
              throw FirebaseException(
                plugin: 'cloud_firestore',
                message: 'Invalid order item (missing menuItemId)',
              );
            }

            final qtyRaw = it['quantity'];
            final qty = qtyRaw is num
                ? qtyRaw.toInt()
                : int.tryParse((qtyRaw ?? '').toString()) ?? 0;
            if (qty <= 0) {
              throw FirebaseException(
                plugin: 'cloud_firestore',
                message: 'Invalid order quantity',
              );
            }

            final priceRaw = it['price'];
            final price = priceRaw is num
                ? priceRaw.toDouble()
                : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;

            final existingLine = byMenuId[menuItemId];
            if (existingLine != null) {
              final existingQtyRaw = existingLine['quantity'];
              final existingQty = existingQtyRaw is num
                  ? existingQtyRaw.toInt()
                  : int.tryParse((existingQtyRaw ?? '').toString()) ?? 0;
              final nextQty = existingQty + qty;
              existingLine['quantity'] = nextQty;
              existingLine['price'] = price;
              existingLine['subtotal'] = price * nextQty;
              if ((it['name'] ?? '').toString().trim().isNotEmpty) {
                existingLine['name'] = it['name'];
              }
              byMenuId[menuItemId] = existingLine;
            } else {
              final name = (it['name'] ?? '').toString();
              byMenuId[menuItemId] = {
                'menuItemId': menuItemId,
                'name': name,
                'quantity': qty,
                'price': price,
                'subtotal': price * qty,
              };
            }
          }

          final mergedItems = byMenuId.values.toList();
          mergedItems.sort((a, b) {
            final an = (a['name'] ?? '').toString().toLowerCase();
            final bn = (b['name'] ?? '').toString().toLowerCase();
            return an.compareTo(bn);
          });

          double totalAmount = 0.0;
          for (final it in mergedItems) {
            final subRaw = it['subtotal'];
            final sub = subRaw is num
                ? subRaw.toDouble()
                : double.tryParse((subRaw ?? '').toString()) ?? 0.0;
            totalAmount += sub;
          }

          final nextRequestIds =
              appendAddRequestId(requestIds, addRequestId ?? '');
          tx.update(orderRef, {
            'items': mergedItems,
            'totalAmount': totalAmount,
            'updatedAt': FieldValue.serverTimestamp(),
            'lastAddedItems': sanitizedAddedItems,
            'lastAddedAt': FieldValue.serverTimestamp(),
            if (addRequestId != null && addRequestId.trim().isNotEmpty)
              'addRequestIds': nextRequestIds,
            if (addRequestId != null && addRequestId.trim().isNotEmpty)
              'lastAddRequestId': addRequestId,
          });

          return {
            'id': orderRef.id,
            ...order,
            'items': mergedItems,
            'totalAmount': totalAmount,
            'lastAddedItems': sanitizedAddedItems,
            if (addRequestId != null && addRequestId.trim().isNotEmpty)
              'duplicateRequest': false,
          };
        },
        eateryId: eateryId,
      );

      return updated;
    } on FirebaseException catch (e) {
      throw e;
    } catch (e) {
      throw Exception('Failed to update order: $e');
    }
  }

  static Future<Map<String, dynamic>> completeOrder(
    String orderId, {
    String? paymentMethod,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String? paymentStatus,
  }) async {
    String eateryId = '';
    final paymentFields = <String, dynamic>{
      if (paymentMethod != null && paymentMethod.isNotEmpty)
        'paymentMethod': paymentMethod,
      if (amountReceived != null) 'amountReceived': amountReceived,
      if (change != null) 'change': change,
      if (referenceNumber != null && referenceNumber.isNotEmpty)
        'referenceNumber': referenceNumber,
      if (paymentStatus != null && paymentStatus.isNotEmpty)
        'paymentStatus': paymentStatus,
    };
    final viewerProfile = await _requireStaffOrAdmin();
    eateryId = await _requireCurrentEateryId();
    await StaffShiftGate.requireOpenShiftForStaff(
      db: _firestore,
      eateryId: eateryId,
      uid: _auth.currentUser?.uid ?? '',
      role: (viewerProfile['role'] ?? '').toString(),
    );
    try {
      final orderRef =
          _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
      final inventory = await _loadInventoryForDeduction(eateryId);

      final Map<String, dynamic> result = await _runTrackedTransaction(
        'complete-order',
        (tx) async {
          final orderSnap = await tx.get(orderRef);
          if (!orderSnap.exists) {
            throw Exception('Order not found');
          }
          final order = orderSnap.data() ?? <String, dynamic>{};
          final orderEateryId = (order['eateryId'] ?? '').toString().trim();
          if (orderEateryId.isEmpty || orderEateryId != eateryId) {
            throw Exception('Access denied');
          }

          final status =
              (order['status'] ?? '').toString().trim().toLowerCase();
          if (status == 'completed') {
            return {
              'ok': true,
              'status': 'completed',
              'alreadyCompleted': true,
            };
          }
          if (status == 'rejected') {
            return {'ok': true, 'status': 'rejected'};
          }

          final deductedRaw = order['inventoryDeducted'];
          final snapshot =
              (order['inventoryDeductions'] as List?)?.cast<dynamic>() ??
                  const [];
          final alreadyDeducted = deductedRaw == true ||
              (deductedRaw == null && snapshot.isNotEmpty);
          if (alreadyDeducted || deductedRaw == null) {
            tx.set(
              orderRef,
              {
                'status': 'completed',
                'completedAt': FieldValue.serverTimestamp(),
                'updatedAt': FieldValue.serverTimestamp(),
                'inventoryDeducted': true,
                ...paymentFields,
              },
              SetOptions(merge: true),
            );
            return {
              'ok': true,
              'status': 'completed',
              'newlyCompleted': true,
              'orderTotal': order['totalAmount'] ?? 0,
            };
          }

          final rawItems =
              (order['items'] as List?)?.cast<dynamic>() ?? const [];
          if (rawItems.isEmpty) {
            throw Exception('Invalid order payload');
          }
          final items = rawItems
              .map((raw) {
                if (raw is Map<String, dynamic>) return raw;
                if (raw is Map) return Map<String, dynamic>.from(raw);
                return <String, dynamic>{};
              })
              .where((item) => item.isNotEmpty)
              .toList();

          final deduction = await _applyOrderDeduction(
            tx: tx,
            eateryId: eateryId,
            orderId: orderId,
            orderItems: items,
            inventory: inventory,
            performedBy: _auth.currentUser?.uid,
          );

          tx.set(
            orderRef,
            {
              'status': 'completed',
              'completedAt': FieldValue.serverTimestamp(),
              'updatedAt': FieldValue.serverTimestamp(),
              'inventoryDeducted': true,
              'inventoryDeductions': deduction.plan.toJsonLines(),
              'inventoryPerServing': deduction.plan.perServingByMenuId,
              ...paymentFields,
            },
            SetOptions(merge: true),
          );

          return {
            'ok': true,
            'status': 'completed',
            'newlyCompleted': true,
            'orderTotal': order['totalAmount'] ?? 0,
            'lowStockItems': deduction.lowStockItems,
          };
        },
        eateryId: eateryId,
      );

      if (result['status'] == 'completed' && result['newlyCompleted'] == true) {
        final total = result['orderTotal'] is num
            ? (result['orderTotal'] as num).toDouble()
            : 0.0;
        final shortId = orderId.length > 6 ? orderId.substring(0, 6) : orderId;
        await NotificationService().persistFeedNotification(
          title: 'Order completed',
          body: 'Order #$shortId was completed (₱${total.toStringAsFixed(2)}).',
          type: 'order_completed',
          source: 'orders',
          audience: 'admin',
          dedupeKey: 'order_completed_$orderId',
          preserveReadState: true,
          data: <String, dynamic>{
            'orderId': orderId,
            'total': total,
            'target': 'orders',
            'route': 'orders',
            'ignoreKey': 'order_completed',
          },
        );
      }

      BusinessContextBuilder.invalidate();
      return result;
    } on FirebaseException catch (e) {
      final msg = _extractErrorDetails(e);
      try {
        await _requireStaffOrAdmin();
        if (eateryId.trim().isEmpty) {
          eateryId = await _requireCurrentEateryId();
        }
        final orderRef =
            _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
        await orderRef.set({
          'rejectReason': msg,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}
      throw Exception(msg);
    } catch (e) {
      final msg = _extractErrorDetails(e);
      try {
        await _requireStaffOrAdmin();
        if (eateryId.trim().isEmpty) {
          eateryId = await _requireCurrentEateryId();
        }
        final orderRef =
            _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
        await orderRef.set({
          'rejectReason': msg,
          'updatedAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true));
      } catch (_) {}

      throw Exception(msg);
    }
  }

  static Future<void> restoreOrderToPending(String orderId) async {
    try {
      await _requireAdmin();
      final eateryId = await _requireCurrentEateryId();
      final orderRef =
          _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
      final snap = await orderRef.get();
      if (!snap.exists) {
        throw Exception('Order not found');
      }
      final currentStatus =
          (snap.data()?['status'] ?? '').toString().trim().toLowerCase();
      await orderRef.set({
        'status': 'pending',
        'rejectReason': '',
        if (currentStatus == 'rejected' || currentStatus == 'voided')
          'inventoryDeducted': false,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      BusinessContextBuilder.invalidate();
    } catch (e) {
      throw Exception('Failed to restore order: $e');
    }
  }

  static Future<void> voidOrder(
    String orderId, {
    String reason = '',
  }) async {
    try {
      await _requireStaffOrAdmin();
      final eateryId = await _requireCurrentEateryId();
      final orderRef =
          _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
      final snap = await orderRef.get();
      if (!snap.exists) {
        throw Exception('Order not found');
      }
      final data = snap.data() ?? <String, dynamic>{};

      final status = (data['status'] ?? '').toString().trim().toLowerCase();
      if (status != 'pending') {
        throw Exception('Only pending orders can be voided');
      }

      final uid = _auth.currentUser?.uid ?? '';
      final marker = data['inventoryDeducted'];
      final rawSnapshot = data['inventoryDeductions'];
      final snapshot = rawSnapshot is List
          ? rawSnapshot
              .whereType<Map>()
              .map((line) => Map<String, dynamic>.from(line))
              .where((line) =>
                  (line['inventoryItemId'] ?? '').toString().isNotEmpty)
              .toList()
          : <Map<String, dynamic>>[];
      final shouldRestore = snapshot.isNotEmpty || marker != false;

      await _runTrackedTransaction(
        'void-order',
        (tx) async {
          if (shouldRestore) {
            if (snapshot.isNotEmpty) {
              final restoreByInventoryId = <String, double>{};
              for (final line in snapshot) {
                final id = (line['inventoryItemId'] ?? '').toString().trim();
                final qty = _asDouble(line['quantityBase']);
                if (id.isEmpty || qty <= 0) continue;
                restoreByInventoryId[id] =
                    (restoreByInventoryId[id] ?? 0) + qty;
              }
              final invRefs = {
                for (final id in restoreByInventoryId.keys)
                  id: _eaterySubcollection(eateryId, inventoryCollection)
                      .doc(id),
              };
              final invSnaps =
                  await Future.wait(invRefs.values.map((ref) => tx.get(ref)));
              final nextStockById = <String, double>{};
              for (final invSnap in invSnaps) {
                if (!invSnap.exists) continue;
                final currentStock = _asDouble(invSnap.data()?['currentStock']);
                nextStockById[invSnap.id] =
                    currentStock + (restoreByInventoryId[invSnap.id] ?? 0.0);
              }
              for (final entry in nextStockById.entries) {
                tx.update(invRefs[entry.key]!, {
                  'currentStock': entry.value,
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }

              final perServingRaw = data['inventoryPerServing'];
              final affectedMenuIds = <String>{};
              if (perServingRaw is Map) {
                affectedMenuIds.addAll(
                  perServingRaw.keys.map((key) => key.toString()),
                );
              }
              affectedMenuIds.addAll(
                snapshot
                    .where((line) => line['source'] == 'direct')
                    .map((line) => (line['menuItemId'] ?? '').toString())
                    .where((id) => id.isNotEmpty),
              );
              final menuRefs = {
                for (final id in affectedMenuIds)
                  id: _eaterySubcollection(eateryId, menuCollection).doc(id),
              };
              final menuSnaps =
                  await Future.wait(menuRefs.values.map((ref) => tx.get(ref)));
              final manualAvailabilityByMenuId = <String, bool>{
                for (final menuSnap in menuSnaps)
                  if (menuSnap.exists)
                    menuSnap.id: menuSnap.data()?['isAvailable'] is bool
                        ? menuSnap.data()!['isAvailable'] as bool
                        : true,
              };

              if (perServingRaw is Map) {
                for (final entry in perServingRaw.entries) {
                  final menuItemId = entry.key.toString();
                  if (entry.value is! Map) continue;
                  double? limiting;
                  for (final requirement in (entry.value as Map).entries) {
                    final id = requirement.key.toString();
                    final qty = _asDouble(requirement.value);
                    if (qty <= 0) continue;
                    final stock = nextStockById[id] ?? 0.0;
                    final servings = stock / qty;
                    limiting =
                        limiting == null ? servings : min(limiting, servings);
                  }
                  if (limiting == null) continue;
                  final servings = max(0, limiting.floor());
                  tx.update(
                    _eaterySubcollection(eateryId, menuCollection)
                        .doc(menuItemId),
                    {
                      'availableServings': servings,
                      'updatedAt': FieldValue.serverTimestamp(),
                    },
                  );
                }
              }

              final directMenuIds = snapshot
                  .where((line) => line['source'] == 'direct')
                  .map((line) => (line['menuItemId'] ?? '').toString())
                  .where((id) => id.isNotEmpty)
                  .toSet();
              for (final menuItemId in directMenuIds) {
                final line = snapshot.firstWhere(
                  (line) =>
                      line['menuItemId'] == menuItemId &&
                      line['source'] == 'direct',
                  orElse: () => const <String, dynamic>{},
                );
                final inventoryItemId =
                    (line['inventoryItemId'] ?? '').toString();
                if (inventoryItemId.isEmpty) continue;
                final nextStock = nextStockById[inventoryItemId] ?? 0.0;
                final manualOn = manualAvailabilityByMenuId[menuItemId] ?? true;
                tx.update(
                  _eaterySubcollection(eateryId, menuCollection)
                      .doc(menuItemId),
                  {
                    'availableServings': nextStock,
                    'isAvailable': manualOn && nextStock > 0,
                    'updatedAt': FieldValue.serverTimestamp(),
                  },
                );
              }
            } else {
              final rawItems =
                  (data['items'] as List?)?.cast<dynamic>() ?? const [];
              final qtyByMenuId = <String, int>{};
              for (final raw in rawItems) {
                final item = raw as Map?;
                final menuItemId =
                    (item?['menuItemId'] ?? '').toString().trim();
                final quantity = item?['quantity'] is num
                    ? (item!['quantity'] as num).toInt()
                    : int.tryParse(item?['quantity']?.toString() ?? '') ?? 0;
                if (menuItemId.isEmpty || quantity <= 0) continue;
                qtyByMenuId[menuItemId] =
                    (qtyByMenuId[menuItemId] ?? 0) + quantity;
              }
              final menuRefs = {
                for (final id in qtyByMenuId.keys)
                  id: _eaterySubcollection(eateryId, menuCollection).doc(id),
              };
              final menuSnaps =
                  await Future.wait(menuRefs.values.map((ref) => tx.get(ref)));
              final qtyByInventoryId = <String, double>{};
              final menuInventoryById = <String, String>{};
              final manualAvailabilityByMenuId = <String, bool>{};
              for (final menuSnap in menuSnaps) {
                if (!menuSnap.exists) continue;
                final menu = menuSnap.data() ?? <String, dynamic>{};
                final manualAvailability = menu['isAvailable'];
                manualAvailabilityByMenuId[menuSnap.id] =
                    manualAvailability is bool ? manualAvailability : true;
                final inventoryItemId =
                    (menu['inventoryItemId'] ?? '').toString().trim();
                if (inventoryItemId.isEmpty) continue;
                menuInventoryById[menuSnap.id] = inventoryItemId;
                qtyByInventoryId[inventoryItemId] =
                    (qtyByInventoryId[inventoryItemId] ?? 0.0) +
                        (qtyByMenuId[menuSnap.id] ?? 0).toDouble();
              }
              final invRefs = {
                for (final id in qtyByInventoryId.keys)
                  id: _eaterySubcollection(eateryId, inventoryCollection)
                      .doc(id),
              };
              final invSnaps =
                  await Future.wait(invRefs.values.map((ref) => tx.get(ref)));
              final nextStockById = <String, double>{};
              for (final invSnap in invSnaps) {
                if (!invSnap.exists) continue;
                final currentStock = _asDouble(invSnap.data()?['currentStock']);
                nextStockById[invSnap.id] =
                    currentStock + (qtyByInventoryId[invSnap.id] ?? 0.0);
                tx.update(invSnap.reference, {
                  'currentStock': nextStockById[invSnap.id],
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
              for (final entry in menuInventoryById.entries) {
                final nextStock = nextStockById[entry.value] ?? 0.0;
                final manualOn = manualAvailabilityByMenuId[entry.key] ?? true;
                tx.update(menuRefs[entry.key]!, {
                  'availableServings': nextStock,
                  'isAvailable': manualOn && nextStock > 0,
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
            }
          }

          tx.set(
              orderRef,
              {
                'status': 'voided',
                'voidReason': reason.trim(),
                'voidedAt': FieldValue.serverTimestamp(),
                'voidedBy': uid,
                'inventoryDeducted': false,
                'inventoryDeductions': [],
                'inventoryPerServing': {},
                'updatedAt': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true));
        },
        eateryId: eateryId,
      );
      BusinessContextBuilder.invalidate();
    } catch (e) {
      throw Exception('Failed to void order: $e');
    }
  }

  /// Void specific items from an order (partial void)
  static Future<void> voidOrderItems(
    String orderId,
    List<Map<String, dynamic>> itemsToVoid, {
    String reason = '',
  }) async {
    try {
      await _requireStaffOrAdmin();
      final eateryId = await _requireCurrentEateryId();
      final orderRef =
          _eaterySubcollection(eateryId, ordersCollection).doc(orderId);
      final snap = await orderRef.get();
      if (!snap.exists) {
        throw Exception('Order not found');
      }
      final data = snap.data() ?? <String, dynamic>{};

      final status = (data['status'] ?? '').toString().trim().toLowerCase();
      if (status != 'pending') {
        throw Exception('Only pending orders can be modified');
      }

      final currentItems =
          (data['items'] as List?)?.cast<dynamic>() ?? const [];
      final uid = _auth.currentUser?.uid ?? '';

      final marker = data['inventoryDeducted'];
      final rawSnapshot = data['inventoryDeductions'];
      final snapshot = rawSnapshot is List
          ? rawSnapshot
              .whereType<Map>()
              .map((line) => Map<String, dynamic>.from(line))
              .where((line) =>
                  (line['inventoryItemId'] ?? '').toString().isNotEmpty)
              .toList()
          : <Map<String, dynamic>>[];
      final shouldRestore = snapshot.isNotEmpty || marker != false;

      // Use transaction to void items and restore stock atomically
      await _runTrackedTransaction(
        'void-order-items',
        (tx) async {
          if (shouldRestore) {
            final voidQtyByMenuId = <String, int>{};
            for (final voidItem in itemsToVoid) {
              final menuItemId =
                  (voidItem['menuItemId'] ?? '').toString().trim();
              final quantity = voidItem['quantity'] is num
                  ? (voidItem['quantity'] as num).toInt()
                  : int.tryParse(voidItem['quantity']?.toString() ?? '') ?? 0;
              if (menuItemId.isEmpty || quantity <= 0) continue;
              voidQtyByMenuId[menuItemId] =
                  (voidQtyByMenuId[menuItemId] ?? 0) + quantity;
            }

            if (snapshot.isNotEmpty) {
              final restoreByInventoryId = <String, double>{};
              for (final line in snapshot) {
                final menuItemId = (line['menuItemId'] ?? '').toString();
                final voidQty = voidQtyByMenuId[menuItemId] ?? 0;
                final lineQty = _asDouble(line['menuQuantity']);
                if (voidQty <= 0 || lineQty <= 0) continue;
                final ratio = min(1.0, voidQty / lineQty);
                final id = (line['inventoryItemId'] ?? '').toString().trim();
                final qty = _asDouble(line['quantityBase']) * ratio;
                if (id.isEmpty || qty <= 0) continue;
                restoreByInventoryId[id] =
                    (restoreByInventoryId[id] ?? 0.0) + qty;
              }
              final invRefs = {
                for (final id in restoreByInventoryId.keys)
                  id: _eaterySubcollection(eateryId, inventoryCollection)
                      .doc(id),
              };
              final invSnaps =
                  await Future.wait(invRefs.values.map((ref) => tx.get(ref)));
              final nextStockById = <String, double>{};
              for (final invSnap in invSnaps) {
                if (!invSnap.exists) continue;
                nextStockById[invSnap.id] =
                    _asDouble(invSnap.data()?['currentStock']) +
                        (restoreByInventoryId[invSnap.id] ?? 0.0);
                tx.update(invSnap.reference, {
                  'currentStock': nextStockById[invSnap.id],
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }

              final perServingRaw = data['inventoryPerServing'];
              final affectedMenuIds = <String>{};
              if (perServingRaw is Map) {
                affectedMenuIds.addAll(
                  perServingRaw.keys.map((key) => key.toString()),
                );
              }
              affectedMenuIds.addAll(
                snapshot
                    .where((line) => line['source'] == 'direct')
                    .map((line) => (line['menuItemId'] ?? '').toString())
                    .where((id) => id.isNotEmpty),
              );
              final menuRefs = {
                for (final id in affectedMenuIds)
                  id: _eaterySubcollection(eateryId, menuCollection).doc(id),
              };
              final menuSnaps =
                  await Future.wait(menuRefs.values.map((ref) => tx.get(ref)));
              final manualAvailabilityByMenuId = <String, bool>{
                for (final menuSnap in menuSnaps)
                  if (menuSnap.exists)
                    menuSnap.id: menuSnap.data()?['isAvailable'] is bool
                        ? menuSnap.data()!['isAvailable'] as bool
                        : true,
              };

              if (perServingRaw is Map) {
                for (final entry in perServingRaw.entries) {
                  final menuItemId = entry.key.toString();
                  if (!voidQtyByMenuId.containsKey(menuItemId)) continue;
                  if (entry.value is! Map) continue;
                  double? limiting;
                  for (final requirement in (entry.value as Map).entries) {
                    final id = requirement.key.toString();
                    final qty = _asDouble(requirement.value);
                    if (qty <= 0) continue;
                    final stock = nextStockById[id] ?? 0.0;
                    final servings = stock / qty;
                    limiting =
                        limiting == null ? servings : min(limiting, servings);
                  }
                  if (limiting == null) continue;
                  final servings = max(0, limiting.floor());
                  tx.update(
                    _eaterySubcollection(eateryId, menuCollection)
                        .doc(menuItemId),
                    {
                      'availableServings': servings,
                      'updatedAt': FieldValue.serverTimestamp(),
                    },
                  );
                }
              }

              final directMenuIds = snapshot
                  .where((line) => line['source'] == 'direct')
                  .map((line) => (line['menuItemId'] ?? '').toString())
                  .where((id) => id.isNotEmpty)
                  .toSet();
              for (final menuItemId in directMenuIds) {
                final line = snapshot.firstWhere(
                  (line) =>
                      line['menuItemId'] == menuItemId &&
                      line['source'] == 'direct',
                  orElse: () => const <String, dynamic>{},
                );
                final inventoryItemId =
                    (line['inventoryItemId'] ?? '').toString();
                if (inventoryItemId.isEmpty) continue;
                final nextStock = nextStockById[inventoryItemId] ?? 0.0;
                final manualOn = manualAvailabilityByMenuId[menuItemId] ?? true;
                tx.update(
                  _eaterySubcollection(eateryId, menuCollection)
                      .doc(menuItemId),
                  {
                    'availableServings': nextStock,
                    'isAvailable': manualOn && nextStock > 0,
                    'updatedAt': FieldValue.serverTimestamp(),
                  },
                );
              }
            } else {
              final menuRefs = {
                for (final id in voidQtyByMenuId.keys)
                  id: _eaterySubcollection(eateryId, menuCollection).doc(id),
              };
              final menuSnaps =
                  await Future.wait(menuRefs.values.map((ref) => tx.get(ref)));
              final qtyByInventoryId = <String, double>{};
              final menuInventoryById = <String, String>{};
              final manualAvailabilityByMenuId = <String, bool>{};
              for (final menuSnap in menuSnaps) {
                if (!menuSnap.exists) continue;
                final menu = menuSnap.data() ?? <String, dynamic>{};
                final manualAvailability = menu['isAvailable'];
                manualAvailabilityByMenuId[menuSnap.id] =
                    manualAvailability is bool ? manualAvailability : true;
                final inventoryItemId =
                    (menu['inventoryItemId'] ?? '').toString().trim();
                if (inventoryItemId.isEmpty) continue;
                menuInventoryById[menuSnap.id] = inventoryItemId;
                qtyByInventoryId[inventoryItemId] =
                    (qtyByInventoryId[inventoryItemId] ?? 0.0) +
                        (voidQtyByMenuId[menuSnap.id] ?? 0).toDouble();
              }
              final invRefs = {
                for (final id in qtyByInventoryId.keys)
                  id: _eaterySubcollection(eateryId, inventoryCollection)
                      .doc(id),
              };
              final invSnaps =
                  await Future.wait(invRefs.values.map((ref) => tx.get(ref)));
              final nextStockById = <String, double>{};
              for (final invSnap in invSnaps) {
                if (!invSnap.exists) continue;
                nextStockById[invSnap.id] =
                    _asDouble(invSnap.data()?['currentStock']) +
                        (qtyByInventoryId[invSnap.id] ?? 0.0);
                tx.update(invSnap.reference, {
                  'currentStock': nextStockById[invSnap.id],
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
              for (final entry in menuInventoryById.entries) {
                final nextStock = nextStockById[entry.value] ?? 0.0;
                final manualOn = manualAvailabilityByMenuId[entry.key] ?? true;
                tx.update(menuRefs[entry.key]!, {
                  'availableServings': nextStock,
                  'isAvailable': manualOn && nextStock > 0,
                  'updatedAt': FieldValue.serverTimestamp(),
                });
              }
            }
          }

          // Update order items - remove voided items or reduce quantities
          final updatedItems = <Map<String, dynamic>>[];
          double newTotal = 0.0;

          for (final raw in currentItems) {
            final it = raw as Map?;
            final menuItemId = (it?['menuItemId'] ?? '').toString().trim();
            final qtyNum = it?['quantity'];
            final quantity = qtyNum is num
                ? qtyNum.toInt()
                : int.tryParse(qtyNum?.toString() ?? '') ?? 0;
            final price = (it?['price'] as num?)?.toDouble() ?? 0.0;

            // Find if this item should be voided
            final voidItem = itemsToVoid.firstWhere(
              (v) => (v['menuItemId'] ?? '').toString().trim() == menuItemId,
              orElse: () => {},
            );

            if (voidItem.isNotEmpty) {
              final voidQtyNum = voidItem['quantity'];
              final voidQty = voidQtyNum is num
                  ? voidQtyNum.toInt()
                  : int.tryParse(voidQtyNum?.toString() ?? '') ?? 0;

              if (quantity > voidQty) {
                // Partial void - keep remaining quantity
                final remainingQty = quantity - voidQty;
                final subtotal = price * remainingQty;
                updatedItems.add({
                  'menuItemId': menuItemId,
                  'name': it?['name'] ?? 'Unknown',
                  'quantity': remainingQty,
                  'price': price,
                  'subtotal': subtotal,
                });
                newTotal += subtotal;
              }
              // If quantity == voidQty, item is fully voided and not added
            } else {
              // Item not voided - keep it
              updatedItems.add(Map<String, dynamic>.from(it!));
              newTotal += price * quantity;
            }
          }

          // Update the order
          tx.set(
              orderRef,
              {
                'items': updatedItems,
                'totalAmount': newTotal,
                'voidReason': reason.trim(),
                'voidedAt': FieldValue.serverTimestamp(),
                'voidedBy': uid,
                'updatedAt': FieldValue.serverTimestamp(),
              },
              SetOptions(merge: true));
        },
        eateryId: eateryId,
      );
      BusinessContextBuilder.invalidate();
    } catch (e) {
      throw Exception('Failed to void items: $e');
    }
  }

  // De-duplicates concurrent identical order queries so one screen load that
  // requests the same range from several helpers only hits Firestore once.
  static final Map<String, Future<List<Map<String, dynamic>>>> _ordersInFlight =
      {};

  static Future<List<Map<String, dynamic>>> getOrders({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final eateryId = await _requireCurrentEateryId();
    final key = orderQueryKey(eateryId, startDate, endDate);
    final inFlight = _ordersInFlight[key];
    if (inFlight != null) return inFlight;

    final future = _fetchOrders(eateryId, startDate, endDate);
    _ordersInFlight[key] = future;
    try {
      return await future;
    } finally {
      if (identical(_ordersInFlight[key], future)) {
        _ordersInFlight.remove(key);
      }
    }
  }

  static List<Map<String, dynamic>> _filterOrdersByRange(
    List<Map<String, dynamic>> orders,
    DateTime? startDate,
    DateTime? endDate,
  ) {
    DateTime? parseCreatedAt(dynamic createdAt) {
      if (createdAt is Timestamp) return createdAt.toDate();
      if (createdAt is DateTime) return createdAt;
      if (createdAt is int)
        return DateTime.fromMillisecondsSinceEpoch(createdAt);
      return DateTime.tryParse(createdAt?.toString() ?? '');
    }

    final filtered = orders.where((order) {
      final date = parseCreatedAt(order['createdAt']);
      if (date == null) return false;
      if (startDate != null && date.isBefore(startDate)) return false;
      if (endDate != null && !date.isBefore(endDate)) return false;
      return true;
    }).toList();

    filtered.sort((a, b) {
      final aDate = parseCreatedAt(a['createdAt']);
      final bDate = parseCreatedAt(b['createdAt']);
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });
    return filtered;
  }

  static Future<List<Map<String, dynamic>>> _fetchOrders(
    String eateryId,
    DateTime? startDate,
    DateTime? endDate,
  ) async {
    try {
      CollectionReference<Map<String, dynamic>> collection =
          _eaterySubcollection(eateryId, ordersCollection);

      // Fast path: push the date window into Firestore (single-field
      // `createdAt`) so ranged callers (analytics, forecasts, recommendations)
      // don't download the whole orders collection.
      //
      // Best-effort: if the ranged query fails for ANY reason (missing index,
      // environment quirk, SDK behaviour), fall back to the full collection and
      // filter on the client, exactly as callers did before the ranged query
      // was introduced. This guarantees analytics/reports still get data.
      if (startDate != null || endDate != null) {
        Query<Map<String, dynamic>> query = collection;
        if (startDate != null) {
          query = query.where('createdAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(startDate));
        }
        if (endDate != null) {
          query =
              query.where('createdAt', isLessThan: Timestamp.fromDate(endDate));
        }
        query = query.orderBy('createdAt', descending: true);

        try {
          final subSnap = await _withRetry(() => query.get());
          final ranged =
              subSnap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList();
          return _filterOrdersByRange(ranged, null, null);
        } catch (e) {
          debugPrint(
              'FirebaseService: ranged orders query failed, falling back to '
              'full collection (${e.runtimeType}: $e)');
        }
      }

      final allSnap = await _withRetry(() => collection.get());
      final allOrders =
          allSnap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList();
      return _filterOrdersByRange(allOrders, startDate, endDate);
    } catch (e) {
      throw Exception('Failed to fetch orders: $e');
    }
  }

  /// Pending orders created before today — the ones that were opened on an
  /// earlier day and never completed.
  ///
  /// Queries only on the `createdAt` range and filters `status` on the client, so
  /// it runs on the single-field index. Filtering `status` in the query instead
  /// would need a composite index that does not exist yet.
  static Future<List<Map<String, dynamic>>> getIncompleteOrders({
    int limit = 200,
  }) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final now = DateTime.now();
      final startOfToday = DateTime(now.year, now.month, now.day);

      final snap = await _withRetry(
        () => _eaterySubcollection(eateryId, ordersCollection)
            .where('createdAt', isLessThan: Timestamp.fromDate(startOfToday))
            .orderBy('createdAt', descending: true)
            .limit(limit)
            .get(),
      );

      return snap.docs
          .map((doc) => {'id': doc.id, ...doc.data()})
          .where((o) =>
              (o['status'] ?? '').toString().trim().toLowerCase() == 'pending')
          .toList();
    } catch (e) {
      throw Exception('Failed to fetch incomplete orders: $e');
    }
  }

  /// Orders created strictly before today, newest first.
  ///
  /// Uses a range query with an explicit [limit] rather than [getOrders], which
  /// downloads the whole collection before filtering on the client. Only the
  /// single-field descending index on `createdAt` is needed, so no composite
  /// index has to be provisioned.
  static Future<List<Map<String, dynamic>>> getOrderHistory({
    int limit = 500,
  }) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final now = DateTime.now();
      final startOfToday = DateTime(now.year, now.month, now.day);

      final snap = await _withRetry(
        () => _eaterySubcollection(eateryId, ordersCollection)
            .where('createdAt', isLessThan: Timestamp.fromDate(startOfToday))
            .orderBy('createdAt', descending: true)
            .limit(limit)
            .get(),
      );

      return snap.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList();
    } catch (e) {
      throw Exception('Failed to fetch order history: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getTodayOrders() async {
    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));
    return getOrders(startDate: startOfDay, endDate: endOfDay);
  }

  /// Polls today's orders once a minute instead of holding a realtime
  /// `.snapshots()` listener. Each document write would otherwise re-read the
  /// whole day's query, which burns the Firestore quota during service.
  static Stream<List<Map<String, dynamic>>> getTodayOrdersStream({
    Duration interval = const Duration(seconds: 60),
  }) async* {
    final eateryId = await _requireCurrentEateryId();

    while (true) {
      final now = DateTime.now();
      final startOfDay = DateTime(now.year, now.month, now.day);
      final snapshot = await _eaterySubcollection(eateryId, ordersCollection)
          .where('createdAt',
              isGreaterThanOrEqualTo: Timestamp.fromDate(startOfDay))
          .orderBy('createdAt', descending: true)
          .get();
      yield snapshot.docs.map((doc) {
        final Map<String, dynamic> result = {'id': doc.id};
        result.addAll(doc.data());
        return result;
      }).toList();
      await Future<void>.delayed(interval);
    }
  }

  // Inventory methods
  static Future<List<Map<String, dynamic>>> getInventoryItems({
    String? category,
  }) async {
    try {
      final eateryId = await _requireCurrentEateryId();

      final subSnap = await _withRetry(
        () => _eaterySubcollection(eateryId, inventoryCollection).get(),
      );

      final Map<String, Map<String, dynamic>> combined = {};

      for (final doc in subSnap.docs) {
        combined[doc.id] = {'id': doc.id, ...doc.data()};
      }

      final items = combined.values.toList();

      final filtered = (category != null && category.isNotEmpty)
          ? items
              .where((i) =>
                  (i['category'] ?? '').toString().toLowerCase().trim() ==
                  category.toLowerCase().trim())
              .toList()
          : items;

      filtered.sort((a, b) {
        final aCreated = a['createdAt'];
        final bCreated = b['createdAt'];
        final aDate = aCreated is Timestamp
            ? aCreated.toDate()
            : aCreated is DateTime
                ? aCreated
                : DateTime.tryParse(aCreated?.toString() ?? '');
        final bDate = bCreated is Timestamp
            ? bCreated.toDate()
            : bCreated is DateTime
                ? bCreated
                : DateTime.tryParse(bCreated?.toString() ?? '');
        if (aDate == null && bDate == null) return 0;
        if (aDate == null) return 1;
        if (bDate == null) return -1;
        return bDate.compareTo(aDate);
      });

      return filtered;
    } catch (e) {
      throw Exception('Failed to fetch inventory items: $e');
    }
  }

  static Future<Map<String, dynamic>> createInventoryItem(
    Map<String, dynamic> inventoryData,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final docRef =
          await _eaterySubcollection(eateryId, inventoryCollection).add({
        ...inventoryData,
        'eateryId': eateryId,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      final docSnapshot = await docRef.get();
      BusinessContextBuilder.invalidate();
      return {
        'id': docRef.id,
        ...docSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to create inventory item: $e');
    }
  }

  static Future<Map<String, dynamic>> updateInventoryItem(
    String id,
    Map<String, dynamic> updates,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final existing = await _eaterySubcollection(eateryId, inventoryCollection)
          .doc(id)
          .get();
      if (!existing.exists) {
        throw Exception('Inventory item not found');
      }
      final existingEateryId =
          (existing.data()?['eateryId'] ?? '').toString().trim();
      if (existingEateryId.isNotEmpty && existingEateryId != eateryId) {
        throw Exception('Access denied');
      }

      await _eaterySubcollection(eateryId, inventoryCollection).doc(id).update({
        ...updates,
        'updatedAt': FieldValue.serverTimestamp(),
      });

      final docSnapshot =
          await _eaterySubcollection(eateryId, inventoryCollection)
              .doc(id)
              .get();
      BusinessContextBuilder.invalidate();
      return {
        'id': docSnapshot.id,
        ...docSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to update inventory item: $e');
    }
  }

  static Future<void> deleteInventoryItem(String id) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final existing = await _eaterySubcollection(eateryId, inventoryCollection)
          .doc(id)
          .get();
      if (!existing.exists) {
        return;
      }
      final existingEateryId =
          (existing.data()?['eateryId'] ?? '').toString().trim();
      if (existingEateryId.isNotEmpty && existingEateryId != eateryId) {
        throw Exception('Access denied');
      }
      await _eaterySubcollection(eateryId, inventoryCollection)
          .doc(id)
          .delete();
      BusinessContextBuilder.invalidate();
    } catch (e) {
      throw Exception('Failed to delete inventory item: $e');
    }
  }

  static Future<Map<String, dynamic>> updateInventoryStock(
    String id,
    double quantity,
    String operation,
  ) async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final docRef =
          _eaterySubcollection(eateryId, inventoryCollection).doc(id);

      // Read-modify-write inside a transaction so concurrent sales cannot
      // overwrite each other's stock delta.
      await _runTrackedTransaction(
        'update-inventory-stock',
        (tx) async {
          final docSnapshot = await tx.get(docRef);
          if (!docSnapshot.exists) {
            throw Exception('Inventory item not found');
          }
          final data = docSnapshot.data() ?? <String, dynamic>{};
          final existingEateryId = (data['eateryId'] ?? '').toString().trim();
          if (existingEateryId.isNotEmpty && existingEateryId != eateryId) {
            throw Exception('Access denied');
          }

          final newStock = computeStockAfterOperation(
            currentStock: _asDouble(data['currentStock']),
            quantity: quantity,
            operation: operation,
          );
          tx.update(docRef, {
            'currentStock': newStock,
            'updatedAt': FieldValue.serverTimestamp(),
          });
        },
        eateryId: eateryId,
      );

      final updatedSnapshot = await docRef.get();
      BusinessContextBuilder.invalidate();
      return {
        'id': updatedSnapshot.id,
        ...updatedSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to update stock: $e');
    }
  }

  static Future<List<Map<String, dynamic>>> getLowStockItems() async {
    try {
      // Since Firestore doesn't support field comparisons with other fields directly,
      // we'll filter client-side
      final allItems = await getInventoryItems();
      return allItems.where((item) {
        final currentStock = (item['currentStock'] as num?)?.toDouble() ?? 0;
        final minStock = (item['minStock'] as num?)?.toDouble() ?? 0;
        return currentStock <= minStock;
      }).toList();
    } catch (e) {
      throw Exception('Failed to fetch low stock items: $e');
    }
  }

  // Analytics methods
  /// Best-effort ingredient usage derived from completed orders and recipes.
  /// This is read-only and separate from Actual COGS (stock movements).
  static Future<Map<String, dynamic>> getIngredientUsageByMenuItem({
    int days = 30,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    try {
      final orders = await getOrders(startDate: startDate, endDate: endDate);
      final menuItems = await getMenuItems();
      final recipes = await getRecipes();
      final inventory = await getInventoryItems();
      final menuById = <String, Map<String, dynamic>>{
        for (final m in menuItems)
          if ((m['id'] ?? '').toString().isNotEmpty) (m['id'] as String): m,
      };
      final recipeById = <String, Map<String, dynamic>>{
        for (final r in recipes)
          if ((r['id'] ?? '').toString().isNotEmpty) (r['id'] as String): r,
      };
      final invByNormName = <String, Map<String, dynamic>>{};
      final invById = <String, Map<String, dynamic>>{};
      for (final i in inventory) {
        final k = _norm((i['name'] ?? '').toString());
        if (k.isNotEmpty) invByNormName[k] = i;
        final id = (i['id'] ?? '').toString();
        if (id.isNotEmpty) invById[id] = i;
      }
      final cutoff = startDate ?? DateTime.now().subtract(Duration(days: days));
      DateTime? parseDate(dynamic v) {
        if (v is Timestamp) return v.toDate();
        if (v is DateTime) return v;
        return DateTime.tryParse(v?.toString() ?? '');
      }

      final byIngredient = <String, Map<String, dynamic>>{};
      final byMenu = <String, Map<String, dynamic>>{};

      for (final order in orders) {
        final status = (order['status'] ?? '').toString().toLowerCase();
        if (status != 'completed') continue;
        final when = parseDate(order['completedAt']) ??
            parseDate(order['updatedAt']) ??
            parseDate(order['createdAt']);
        if (when != null && when.isBefore(cutoff)) continue;
        if (when != null && endDate != null && when.isAfter(endDate)) continue;
        final items = order['items'] as List<dynamic>? ?? const [];
        for (final raw in items) {
          final it = raw as Map? ?? const {};
          final menuItemId = (it['menuItemId'] ?? it['id'] ?? '').toString();
          final qtySold = (it['quantity'] as num?)?.toDouble() ?? 0;
          if (menuItemId.isEmpty || qtySold <= 0) continue;
          final menu = menuById[menuItemId];
          if (menu == null) continue;
          final menuName = (menu['name'] ?? 'Menu item').toString();
          final recipeId = (menu['recipeId'] ?? '').toString();
          final recipe = recipeById[recipeId];
          final menuAgg = byMenu.putIfAbsent(
              menuItemId,
              () => {
                    'menuItemId': menuItemId,
                    'menuItemName': menuName,
                    'recipeId': recipeId,
                    'recipeName': (recipe?['name'] ?? '').toString(),
                    'quantitySold': 0.0,
                    'estimatedIngredientCost': 0.0,
                    'ingredients': <Map<String, dynamic>>[],
                  });
          menuAgg['quantitySold'] =
              (menuAgg['quantitySold'] as double) + qtySold;

          if (recipe == null) {
            final inventoryId =
                (menu['inventoryItemId'] ?? '').toString().trim();
            final inv = invById[inventoryId] ?? invByNormName[_norm(menuName)];
            final resolvedId = inventoryId.isNotEmpty
                ? inventoryId
                : (inv?['id'] ?? '').toString().trim();
            final unitCost = inv == null ? 0.0 : _inventoryUnitCost(inv);
            if (resolvedId.isEmpty || unitCost <= 0) continue;
            final usedCost = qtySold * unitCost;
            final agg = byIngredient.putIfAbsent(
                resolvedId,
                () => {
                      'ingredientKey': resolvedId,
                      'inventoryItemId': resolvedId,
                      'name': (inv?['name'] ?? menuName).toString(),
                      'unit': (inv?['unit'] ?? '').toString(),
                      'usedQty': 0.0,
                      'estimatedCost': 0.0,
                      'menuItems': <String, double>{},
                      'reasonCode': 'direct_inventory',
                    });
            agg['usedQty'] = (agg['usedQty'] as double) + qtySold;
            agg['estimatedCost'] = (agg['estimatedCost'] as double) + usedCost;
            (agg['menuItems'] as Map<String, double>)[menuName] =
                ((agg['menuItems'] as Map<String, double>)[menuName] ?? 0) +
                    qtySold;
            menuAgg['reasonCode'] = 'direct_inventory';
            menuAgg['estimatedIngredientCost'] =
                (menuAgg['estimatedIngredientCost'] as double) + usedCost;
            menuAgg['ingredients'] = [
              {
                'name': (inv?['name'] ?? menuName).toString(),
                'unit': (inv?['unit'] ?? '').toString(),
                'usedQty': qtySold,
                'estimatedCost': usedCost,
                'reasonCode': 'direct_inventory',
              },
            ];
            continue;
          }

          final recipeYield = RecipeConsumption.recipeYield(recipe);
          final ingredients =
              recipe['ingredients'] as List<dynamic>? ?? const [];
          double menuCost = 0;
          final menuIngAgg = <String, Map<String, dynamic>>{};
          for (final ingRaw in ingredients) {
            final ing = ingRaw as Map? ?? const {};
            final ingName = (ing['name'] ?? '').toString().trim();
            if (ingName.isEmpty) continue;
            final rawQty = ing['quantityPerServing'] ?? ing['quantity'];
            final perServing = rawQty is num
                ? rawQty.toDouble()
                : double.tryParse(rawQty?.toString() ?? '') ?? 0.0;
            final normalizedPerServing = ing['quantityPerServing'] == null
                ? perServing / recipeYield
                : perServing;
            if (normalizedPerServing <= 0) continue;
            final usedQty = normalizedPerServing * qtySold;
            final unitCost = (ing['unitCost'] as num?)?.toDouble() ?? 0;
            final usedCost = usedQty * unitCost;
            final inv = invByNormName[_norm(ingName)];
            final invId = inv?['id']?.toString() ?? '';
            final key = invId.isNotEmpty ? invId : _norm(ingName);
            final agg = byIngredient.putIfAbsent(
                key,
                () => {
                      'ingredientKey': key,
                      'inventoryItemId': invId,
                      'name': ingName,
                      'unit': (ing['unit'] ?? inv?['unit'] ?? '').toString(),
                      'usedQty': 0.0,
                      'estimatedCost': 0.0,
                      'menuItems': <String, double>{},
                      'reasonCode': 'recipe',
                    });
            agg['usedQty'] = (agg['usedQty'] as double) + usedQty;
            agg['estimatedCost'] = (agg['estimatedCost'] as double) + usedCost;
            final mm = (agg['menuItems'] as Map<String, double>);
            mm[menuName] = (mm[menuName] ?? 0) + usedQty;
            menuCost += usedCost;
            final mi = menuIngAgg.putIfAbsent(
                key,
                () => {
                      'name': ingName,
                      'unit': (ing['unit'] ?? '').toString(),
                      'usedQty': 0.0,
                      'estimatedCost': 0.0,
                      'reasonCode': 'recipe',
                    });
            mi['usedQty'] = (mi['usedQty'] as double) + usedQty;
            mi['estimatedCost'] = (mi['estimatedCost'] as double) + usedCost;
          }
          menuAgg['estimatedIngredientCost'] =
              (menuAgg['estimatedIngredientCost'] as double) + menuCost;
          (menuAgg['ingredients'] as List<Map<String, dynamic>>)
            ..clear()
            ..addAll(menuIngAgg.values);
        }
      }

      List<Map<String, dynamic>> ingredientList = byIngredient.values.map((e) {
        final m = Map<String, dynamic>.from(e);
        final menuItems = (e['menuItems'] as Map<String, double>)
            .entries
            .map((x) => {'name': x.key, 'usedQty': x.value})
            .toList()
          ..sort((a, b) =>
              ((b['usedQty'] as double)).compareTo((a['usedQty'] as double)));
        m['menuItems'] = menuItems;
        return m;
      }).toList()
        ..sort((a, b) => ((b['usedQty'] as num?)?.toDouble() ?? 0)
            .compareTo((a['usedQty'] as num?)?.toDouble() ?? 0));

      final menuList = byMenu.values.toList()
        ..sort((a, b) => ((b['quantitySold'] as num?)?.toDouble() ?? 0)
            .compareTo((a['quantitySold'] as num?)?.toDouble() ?? 0));

      return {
        'ingredients': ingredientList,
        'menuItems': menuList,
        'days': days,
        if (startDate != null) 'startDate': startDate.toIso8601String(),
        if (endDate != null) 'endDate': endDate.toIso8601String(),
      };
    } catch (e) {
      throw Exception('Failed to compute ingredient usage: $e');
    }
  }

  static Future<Map<String, dynamic>> getDailySalesAnalytics({
    int days = 30,
  }) async {
    try {
      final endDate = DateTime.now();
      final startDate = endDate.subtract(Duration(days: days));

      final orders = await getOrders(startDate: startDate, endDate: endDate);

      // Group by date and calculate metrics
      final dailyData = <String, Map<String, dynamic>>{};

      for (final order in orders) {
        final status = (order['status'] ?? '').toString().toLowerCase();
        if (status != 'completed') continue;

        final completedAt = order['completedAt'];
        final date = completedAt is Timestamp
            ? completedAt.toDate()
            : completedAt is DateTime
                ? completedAt
                : DateTime.tryParse(completedAt?.toString() ?? '') ?? endDate;
        final dateKey = '${date.year}-${date.month}-${date.day}';

        if (!dailyData.containsKey(dateKey)) {
          dailyData[dateKey] = {
            'date': dateKey,
            'orders': 0,
            'revenue': 0.0,
          };
        }

        dailyData[dateKey]!['orders'] = dailyData[dateKey]!['orders'] + 1;
        dailyData[dateKey]!['revenue'] =
            (dailyData[dateKey]!['revenue'] as double) +
                ((order['totalAmount'] as num?)?.toDouble() ?? 0.0);
      }

      return {
        'dailySales': dailyData.values.toList()
          ..sort((a, b) => b['date'].compareTo(a['date'])),
      };
    } catch (e) {
      throw Exception('Failed to fetch daily sales analytics: $e');
    }
  }

  static Future<Map<String, dynamic>> getItemPerformance({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    try {
      final itemStats = <String, Map<String, dynamic>>{};

      final orders = await getOrders(startDate: startDate, endDate: endDate);

      for (final order in orders) {
        final status = (order['status'] ?? '').toString().toLowerCase();
        if (status != 'completed') continue;
        final items = order['items'] as List<dynamic>? ?? [];

        for (final item in items) {
          if (item is! Map) continue;
          final itemMap = Map<String, dynamic>.from(item);
          final rawId = itemMap['menuItemId'] ??
              itemMap['id'] ??
              itemMap['itemId'] ??
              itemMap['name'];
          final itemId = rawId?.toString().trim();
          if (itemId == null || itemId.isEmpty) continue;
          final quantity = (itemMap['quantity'] as num?)?.toInt() ?? 0;
          final price = (itemMap['price'] as num?)?.toDouble() ?? 0.0;

          if (!itemStats.containsKey(itemId)) {
            itemStats[itemId] = {
              'id': itemId,
              'name': itemMap['name'] ?? 'Unknown',
              'quantitySold': 0,
              'revenue': 0.0,
            };
          }

          itemStats[itemId]!['quantitySold'] =
              itemStats[itemId]!['quantitySold'] + quantity;
          itemStats[itemId]!['revenue'] =
              itemStats[itemId]!['revenue'] + (price * quantity);
        }
      }

      // Merge recipe/menu costing fields for "Gross Margin (by Menu Costing)".
      // This is additive and does not affect Actual COGS (movement-based).
      try {
        double positiveCost(dynamic value) => _positiveCost(value);

        final menuItems = await getMenuItems();
        final needsInventoryCost = menuItems.any((m) =>
            (m['inventoryItemId'] ?? '').toString().trim().isNotEmpty &&
            (m['recipeId'] ?? '').toString().trim().isEmpty);
        final inventoryItems = needsInventoryCost
            ? await getInventoryItems()
            : <Map<String, dynamic>>[];
        final inventoryById = <String, Map<String, dynamic>>{
          for (final item in inventoryItems)
            if ((item['id'] ?? '').toString().isNotEmpty)
              (item['id'] as String): item,
        };
        final menuById = <String, Map<String, dynamic>>{
          for (final m in menuItems)
            if ((m['id'] ?? '').toString().isNotEmpty) (m['id'] as String): m,
        };
        final menuByName = <String, Map<String, dynamic>>{
          for (final m in menuItems)
            if ((m['name'] ?? '').toString().isNotEmpty)
              (m['name'] as String).toLowerCase().trim(): m,
        };
        final menuByInventoryId = <String, Map<String, dynamic>>{
          for (final m in menuItems)
            if ((m['inventoryItemId'] ?? '').toString().trim().isNotEmpty)
              (m['inventoryItemId'] as String).trim(): m,
        };
        for (final stat in itemStats.values) {
          final statId = stat['id']?.toString();
          final menu = menuById[statId] ??
              menuByInventoryId[statId] ??
              menuByName[(stat['name'] ?? '').toString().toLowerCase().trim()];
          if (menu == null) continue;
          if (menu['costPerServing'] != null) {
            stat['costPerServing'] = menu['costPerServing'];
          }
          if (menu['costPerUnit'] != null) {
            stat['costPerUnit'] = menu['costPerUnit'];
          }
          if (menu['price'] != null) stat['price'] = menu['price'];
          if (menu['recipeId'] != null) stat['recipeId'] = menu['recipeId'];
          if (menu['costingSource'] != null) {
            stat['costingSource'] = menu['costingSource'];
          }

          final inventoryId = (menu['inventoryItemId'] ?? '').toString().trim();
          if (inventoryId.isEmpty ||
              (menu['recipeId'] ?? '').toString().trim().isNotEmpty) {
            continue;
          }
          stat['inventoryItemId'] = inventoryId;
          if (positiveCost(menu['costPerServing']) > 0 ||
              positiveCost(menu['costPerUnit']) > 0) {
            continue;
          }
          final inventory = inventoryById[inventoryId] ??
              inventoryById[(stat['id'] ?? '').toString().trim()];
          if (inventory == null) continue;
          final directCost = _inventoryUnitCost(inventory);
          if (directCost <= 0) continue;
          stat['directUnitCost'] = directCost;
          stat['costingSource'] = 'direct_inventory';
        }
      } catch (_) {}

      return {
        'items': itemStats.values.toList()
          ..sort((a, b) =>
              (b['revenue'] as double).compareTo(a['revenue'] as double)),
        if (startDate != null) 'startDate': startDate.toIso8601String(),
        if (endDate != null) 'endDate': endDate.toIso8601String(),
      };
    } catch (e) {
      throw Exception('Failed to fetch item performance: $e');
    }
  }

  static Future<Map<String, dynamic>> getSummaryStats() async {
    try {
      final eateryId = await _requireCurrentEateryId();
      final orders = await getOrders();
      final now = DateTime.now();
      final todayStart = DateTime(now.year, now.month, now.day);
      final weekStart = todayStart.subtract(const Duration(days: 7));
      final monthStart = DateTime(now.year, now.month, 1);

      DateTime? parseCompletedAt(dynamic completedAt) {
        if (completedAt is Timestamp) return completedAt.toDate();
        if (completedAt is DateTime) return completedAt;
        return DateTime.tryParse(completedAt?.toString() ?? '');
      }

      final completedOnly = orders.where((o) {
        final status = (o['status'] ?? '').toString().trim().toLowerCase();
        return status == 'completed';
      }).toList();

      final todayOrders = completedOnly.where((o) {
        final completed = parseCompletedAt(o['completedAt']);
        return completed == null ? false : !completed.isBefore(todayStart);
      }).toList();

      final weekOrders = completedOnly.where((o) {
        final completed = parseCompletedAt(o['completedAt']);
        return completed == null ? false : !completed.isBefore(weekStart);
      }).toList();

      final monthOrders = completedOnly.where((o) {
        final completed = parseCompletedAt(o['completedAt']);
        return completed == null ? false : !completed.isBefore(monthStart);
      }).toList();

      final calculateStats = (List<Map<String, dynamic>> list) {
        int orders = 0;
        double revenue = 0.0;
        for (final data in list) {
          orders++;
          revenue += (data['totalAmount'] as num?)?.toDouble() ?? 0.0;
        }
        return {'orders': orders, 'revenue': revenue};
      };

      final menuCount = await _withRetry(
        () => _eaterySubcollection(eateryId, menuCollection).count().get(),
      );

      return {
        'today': calculateStats(todayOrders),
        'week': calculateStats(weekOrders),
        'month': calculateStats(monthOrders),
        'menuItems': menuCount.count,
      };
    } catch (e) {
      throw Exception('Failed to fetch summary stats: $e');
    }
  }

  // User methods
  static Future<Map<String, dynamic>> createUserProfile(
    String uid,
    Map<String, dynamic> userData,
  ) async {
    try {
      await _firestore.collection(usersCollection).doc(uid).set({
        ...userData,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });

      _invalidateProfileCache(uid);
      final docSnapshot =
          await _firestore.collection(usersCollection).doc(uid).get();
      return {
        'id': docSnapshot.id,
        ...docSnapshot.data()!,
      };
    } catch (e) {
      throw Exception('Failed to create user profile: $e');
    }
  }

  static Future<Map<String, dynamic>?> getUserProfile(String uid) async {
    try {
      return await _loadUserProfile(uid);
    } catch (e) {
      throw Exception('Failed to fetch user profile: $e');
    }
  }

  /// Drops the cached profile so the next read hits Firestore. Call after any
  /// change that affects role, approval, or eatery association.
  static void invalidateUserProfileCache([String? uid]) {
    _invalidateProfileCache(uid);
  }

  // Mock data for testing - made public for ApiService
  static Map<String, dynamic> mockDemandForecast(int days) {
    final List<Map<String, dynamic>> forecast = [];
    for (int i = 1; i <= days; i++) {
      forecast.add({
        'day': i,
        'predictedDemand': 20 + (i * 3),
        'confidence': 0.85,
      });
    }
    return {'data': forecast, 'note': 'Mock data'};
  }

  static Map<String, dynamic> mockSalesForecast(int days) {
    final List<Map<String, dynamic>> forecast = [];
    for (int i = 1; i <= days; i++) {
      forecast.add({
        'day': i,
        'predictedSales': 2000 + (i * 100),
        'confidence': 0.82,
      });
    }
    return {'data': forecast, 'note': 'Mock data'};
  }

  static Map<String, dynamic> mockRecommendations() {
    return {
      'data': {
        'promoteItems': [
          {
            'id': '1',
            'name': 'Burger Special',
            'reason': 'High profit potential',
            'expectedIncrease': '25%'
          },
          {
            'id': '2',
            'name': 'Fried Rice',
            'reason': 'Strong customer demand',
            'expectedIncrease': '18%'
          },
        ],
        'removeItems': [
          {
            'id': '5',
            'name': 'Rare Dish',
            'reason': 'Low sales',
            'wasteReduction': '40%'
          },
        ],
        'optimizeInventory': [
          {
            'ingredient': 'Tomatoes',
            'action': 'Reduce order by 20%',
            'reason': 'Excess stock'
          },
          {
            'ingredient': 'Chicken',
            'action': 'Increase order by 15%',
            'reason': 'High demand'
          },
        ],
      },
      'note': 'Mock data'
    };
  }

  // Staff meal methods
  static Future<Map<String, dynamic>> createStaffMealOrder(
    Map<String, dynamic> data,
  ) async {
    final eateryId = (data['eateryId'] ?? '').toString().trim();
    if (eateryId.isEmpty) {
      throw Exception('Eatery ID is required');
    }

    final rawItems =
        (data['items'] as List?)?.cast<dynamic>() ?? const <dynamic>[];
    final menuIds = <String>{};
    for (final raw in rawItems) {
      if (raw is! Map) continue;
      final id = (raw['menuItemId'] ?? raw['menuId'] ?? raw['id'] ?? '')
          .toString()
          .trim();
      if (id.isNotEmpty) menuIds.add(id);
    }
    if (menuIds.isEmpty) {
      throw Exception('At least one menu item is required');
    }

    final menuSnaps = await Future.wait(
      menuIds.map(
        (id) => _eaterySubcollection(eateryId, menuCollection).doc(id).get(),
      ),
    );
    final menuById = <String, Map<String, dynamic>>{};
    for (final snap in menuSnaps) {
      if (!snap.exists) {
        throw Exception('Menu item not found (id: ${snap.id}).');
      }
      final menuData = snap.data() ?? <String, dynamic>{};
      final menuEateryId = (menuData['eateryId'] ?? '').toString().trim();
      if (menuEateryId.isEmpty || menuEateryId != eateryId) {
        throw Exception('Access denied');
      }
      menuById[snap.id] = {'id': snap.id, ...menuData};
    }

    final recipeIds = <String>{};
    for (final menu in menuById.values) {
      final recipeId = (menu['recipeId'] ?? '').toString().trim();
      if (recipeId.isNotEmpty) recipeIds.add(recipeId);
    }
    final recipeSnaps = await Future.wait(
      recipeIds.map(
        (id) => _eaterySubcollection(eateryId, recipesCollection).doc(id).get(),
      ),
    );
    final recipeById = <String, Map<String, dynamic>>{
      for (final snap in recipeSnaps)
        if (snap.exists) snap.id: {'id': snap.id, ...?snap.data()},
    };
    final inventorySnap =
        await _eaterySubcollection(eateryId, inventoryCollection).get();
    final inventoryById = <String, Map<String, dynamic>>{
      for (final doc in inventorySnap.docs)
        doc.id: {'id': doc.id, ...doc.data()},
    };

    final items = normalizeStaffMealItems(
      rawItems,
      menuById: menuById,
      recipeById: recipeById,
      inventoryById: inventoryById,
    );
    if (items.isEmpty) {
      throw Exception('At least one valid staff meal item is required');
    }

    final orderData = {
      ...data,
      'eateryId': eateryId,
      'items': items,
      'createdAt': data['createdAt'] ?? DateTime.now().toIso8601String(),
      'updatedAt': DateTime.now().toIso8601String(),
    };

    // Store in eatery subcollection for proper data organization
    final docRef = await _eaterySubcollection(eateryId, staffMealsCollection)
        .add(orderData);

    return {
      'id': docRef.id,
      ...orderData,
    };
  }

  static Future<List<Map<String, dynamic>>> getStaffMealOrders({
    String? eateryId,
    String? staffId,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    if (eateryId == null || eateryId.isEmpty) {
      return [];
    }

    Query<Map<String, dynamic>> query =
        _eaterySubcollection(eateryId, staffMealsCollection);

    if (staffId != null && staffId.isNotEmpty) {
      query = query.where('staffId', isEqualTo: staffId);
    }

    if (startDate != null) {
      query = query.where('createdAt',
          isGreaterThanOrEqualTo: startDate.toIso8601String());
    }

    if (endDate != null) {
      query = query.where('createdAt',
          isLessThanOrEqualTo: endDate.toIso8601String());
    }

    query = query.orderBy('createdAt', descending: true);

    final snapshot = await query.get();
    return snapshot.docs.map((doc) => {'id': doc.id, ...doc.data()}).toList();
  }

  static Future<void> updateStaffMealOrderStatus(
    String id, {
    required String status,
    String? eateryId,
  }) async {
    if (eateryId == null || eateryId.isEmpty) {
      throw Exception('Eatery ID is required');
    }
    final normalizedStatus = status.toString().trim().toLowerCase();
    if (!const {'pending', 'completed', 'cancelled'}
        .contains(normalizedStatus)) {
      throw Exception('Unsupported staff meal status: $status');
    }

    await _requireAdmin();
    final mealRef =
        _eaterySubcollection(eateryId, staffMealsCollection).doc(id);
    final inventory = normalizedStatus == 'completed'
        ? await _loadInventoryForDeduction(eateryId)
        : const <Map<String, dynamic>>[];

    await _runTrackedTransaction('update-staff-meal-status', (tx) async {
      final mealSnap = await tx.get(mealRef);
      if (!mealSnap.exists) {
        throw Exception('Meal order not found');
      }
      final meal = mealSnap.data() ?? <String, dynamic>{};
      final mealEateryId = (meal['eateryId'] ?? '').toString().trim();
      if (mealEateryId.isEmpty || mealEateryId != eateryId) {
        throw Exception('Access denied');
      }

      final currentStatus =
          (meal['status'] ?? '').toString().trim().toLowerCase();
      if (currentStatus == normalizedStatus) return;
      if (currentStatus == 'cancelled' && normalizedStatus == 'completed') {
        throw Exception('Cancelled meal orders cannot be completed');
      }

      final now = FieldValue.serverTimestamp();
      if (normalizedStatus != 'completed') {
        tx.update(mealRef, {
          'status': normalizedStatus,
          'updatedAt': now,
        });
        return;
      }

      final deductedRaw = meal['inventoryDeducted'];
      final deductionSnapshot =
          (meal['inventoryDeductions'] as List?)?.cast<dynamic>() ??
              const <dynamic>[];
      final alreadyDeducted =
          deductedRaw == true || deductionSnapshot.isNotEmpty;
      final update = <String, dynamic>{
        'status': 'completed',
        'completedAt': now,
        'updatedAt': now,
        'inventoryDeducted': true,
      };
      if (alreadyDeducted) {
        tx.set(mealRef, update, SetOptions(merge: true));
        return;
      }

      final rawItems =
          (meal['items'] as List?)?.cast<dynamic>() ?? const <dynamic>[];
      if (rawItems.isEmpty) {
        throw Exception('Invalid staff meal payload');
      }
      final items = rawItems.map((raw) {
        if (raw is Map<String, dynamic>) return raw;
        if (raw is Map) return Map<String, dynamic>.from(raw);
        return <String, dynamic>{};
      }).where((item) {
        final menuItemId =
            (item['menuItemId'] ?? item['menuId'] ?? '').toString().trim();
        return menuItemId.isNotEmpty;
      }).map((item) {
        final normalized = Map<String, dynamic>.from(item);
        normalized['menuItemId'] =
            (normalized['menuItemId'] ?? normalized['menuId'] ?? '')
                .toString()
                .trim();
        return normalized;
      }).toList();
      if (items.isEmpty) {
        throw Exception('Invalid staff meal payload');
      }

      final deduction = await _applyOrderDeduction(
        tx: tx,
        eateryId: eateryId,
        orderId: id,
        orderItems: items,
        inventory: inventory,
        performedBy: _auth.currentUser?.uid,
        staffMeal: true,
      );

      update['inventoryDeductions'] = deduction.plan.toJsonLines();
      update['inventoryPerServing'] = deduction.plan.perServingByMenuId;
      tx.set(mealRef, update, SetOptions(merge: true));
    }, eateryId: eateryId);
  }

  // User profile update methods
  static Future<void> updateUser(String uid, Map<String, dynamic> data) async {
    try {
      await _firestore.collection(usersCollection).doc(uid).update({
        ...data,
        'updatedAt': DateTime.now().toIso8601String(),
      });
      _invalidateProfileCache(uid);
    } catch (e) {
      throw Exception('Failed to update user: $e');
    }
  }

  static Future<void> updateAdminProfileInEatery(
    String eateryId,
    String uid,
    Map<String, dynamic> data,
  ) async {
    try {
      await _eaterySubcollection(eateryId, 'admin_profiles').doc(uid).update({
        ...data,
        'updatedAt': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      // If doc doesn't exist, create it
      await _eaterySubcollection(eateryId, 'admin_profiles').doc(uid).set({
        ...data,
        'uid': uid,
        'eateryId': eateryId,
        'createdAt': DateTime.now().toIso8601String(),
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }
  }

  static Future<void> updateStaffProfileInEatery(
    String eateryId,
    String uid,
    Map<String, dynamic> data,
  ) async {
    try {
      await _eaterySubcollection(eateryId, 'staff_profiles').doc(uid).update({
        ...data,
        'updatedAt': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      // If doc doesn't exist, create it
      await _eaterySubcollection(eateryId, 'staff_profiles').doc(uid).set({
        ...data,
        'uid': uid,
        'eateryId': eateryId,
        'createdAt': DateTime.now().toIso8601String(),
        'updatedAt': DateTime.now().toIso8601String(),
      });
    }
  }

  static Future<void> sendPasswordResetEmail(String email) async {
    try {
      await _auth.sendPasswordResetEmail(email: email);
    } on FirebaseAuthException catch (e) {
      throw Exception('Failed to send password reset email: ${e.message}');
    }
  }

  // Attendance tracking methods
  static Future<List<Map<String, dynamic>>> getStaffAttendanceForMonth({
    required String eateryId,
    required String uid,
    required int year,
    required int month,
  }) async {
    final startDate = DateTime(year, month, 1);
    final endDate = DateTime(year, month + 1, 0);

    final startKey =
        '${startDate.year.toString().padLeft(4, '0')}-${startDate.month.toString().padLeft(2, '0')}-01';
    final endKey =
        '${endDate.year.toString().padLeft(4, '0')}-${endDate.month.toString().padLeft(2, '0')}-${endDate.day.toString().padLeft(2, '0')}';

    // Keep this to a single-field date range so it works without a composite
    // index, then filter the staff member client-side.
    final snapshot = await _eaterySubcollection(eateryId, 'staff_attendance')
        .where('date', isGreaterThanOrEqualTo: startKey)
        .where('date', isLessThanOrEqualTo: endKey)
        .get();

    return snapshot.docs
        .where((doc) => (doc.data()['uid'] ?? '').toString() == uid)
        .map((doc) => {'id': doc.id, ...doc.data()})
        .toList();
  }

  static Future<Map<String, dynamic>?> getTodayAttendance({
    required String eateryId,
    required String uid,
  }) async {
    final now = DateTime.now();
    final todayKey =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';

    final docId = '${eateryId}_${uid}_$todayKey';
    final doc = await _eaterySubcollection(eateryId, 'staff_attendance')
        .doc(docId)
        .get();

    if (!doc.exists) return null;
    return {'id': doc.id, ...doc.data()!};
  }
}
