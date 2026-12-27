import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import '../features/inventory/domain/usecases/reports.dart';
import '../models/inventory_item.dart';
import 'firebase_service.dart';

class NotificationApiException implements Exception {
  final String message;
  final int? statusCode;

  const NotificationApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}

class ChatApiException implements Exception {
  final int? statusCode;
  final String code;
  final String message;

  const ChatApiException({
    required this.code,
    required this.message,
    this.statusCode,
  });

  @override
  String toString() => message;
}

/// Stable per-action id for add-to-order requests. Callers that may retry pass
/// the same value again so the server can short-circuit the duplicate.
String resolveAddRequestId(String? requestId) {
  final trimmed = (requestId ?? '').trim();
  if (trimmed.isNotEmpty) return trimmed;
  final random = math.Random();
  return 'add_${DateTime.now().microsecondsSinceEpoch}_${random.nextInt(1 << 30)}';
}

class ApiService {
  static const String _baseUrl = String.fromEnvironment(
    'SMARTEAT_API_BASE_URL',
    defaultValue: 'https://smarteat-backend-n5ta.onrender.com/api',
  );

  static String get apiBaseUrl => _baseUrl;

  // A single keep-alive client reused across requests. Creating a new client
  // per call forced a fresh TCP connection every time, adding latency.
  static final http.Client _client = http.Client();

  static Future<String?> _getAuthToken() async {
    final user = FirebaseAuth.instance.currentUser;
    return user?.getIdToken();
  }

  // SMS (proxied via backend to avoid browser CORS and keep provider token server-side)
  static Future<Map<String, dynamic>> sendSmsMessage({
    required String phoneNumber,
    required String message,
    String purpose = 'reminder',
  }) async {
    final token = await _getAuthToken();
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (token != null) headers['Authorization'] = 'Bearer $token';
    final response = await http
        .post(
          Uri.parse('$_baseUrl/sms/send'),
          headers: headers,
          body: jsonEncode({
            'phone_number': phoneNumber,
            'message': message,
            'purpose': purpose,
          }),
        )
        .timeout(const Duration(seconds: 60));
    dynamic data;
    try {
      data = jsonDecode(response.body);
    } catch (_) {
      data = {'message': response.body};
    }
    if (response.statusCode >= 200 && response.statusCode < 300) {
      return data is Map<String, dynamic> ? data : {'data': data};
    }
    final err = data is Map ? (data['message'] ?? data['error']) : null;
    throw Exception(err?.toString().isNotEmpty == true
        ? err.toString()
        : 'SMS send failed (HTTP ${response.statusCode})');
  }

  static Map<String, String> _notificationHeaders(String token) =>
      <String, String>{
        'Content-Type': 'application/json',
        'Accept': 'application/json',
        'Authorization': 'Bearer $token',
      };

  static Future<String> _requireNotificationToken() async {
    final token = await _getAuthToken();
    if (token == null || token.isEmpty) {
      throw const NotificationApiException(
          'You must be signed in to view notifications.');
    }
    return token;
  }

  static String _notificationError(http.Response response, String action) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        final error = decoded['error'] ?? decoded['message'];
        if (error != null && error.toString().isNotEmpty)
          return error.toString();
      }
    } catch (_) {}
    return 'Failed to $action notifications (HTTP ${response.statusCode}).';
  }

  static Future<List<Map<String, dynamic>>> fetchNotifications({
    int limit = 400,
  }) async {
    final token = await _requireNotificationToken();
    final response = await _client
        .get(
          Uri.parse('$_baseUrl/notifications?limit=$limit'),
          headers: _notificationHeaders(token),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NotificationApiException(
        _notificationError(response, 'load'),
        statusCode: response.statusCode,
      );
    }
    final decoded = jsonDecode(response.body);
    final payload = decoded is Map ? decoded['data'] : null;
    final items = payload is Map ? payload['items'] : null;
    if (items is! List) {
      throw const NotificationApiException(
          'Notification service returned an invalid response.');
    }
    return items
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .toList();
  }

  static Future<bool> recordSystemNotification(
    Map<String, dynamic> payload,
  ) async {
    try {
      final token = await _requireNotificationToken();
      final response = await _client
          .post(
            Uri.parse('$_baseUrl/notifications/record'),
            headers: _notificationHeaders(token),
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));
      return response.statusCode >= 200 && response.statusCode < 300;
    } on NotificationApiException {
      return false;
    } catch (_) {
      return false;
    }
  }

  static Future<int> syncSystemNotifications() async {
    try {
      final token = await _requireNotificationToken();
      final response = await _client
          .post(
            Uri.parse('$_baseUrl/notifications/sync'),
            headers: _notificationHeaders(token),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode < 200 || response.statusCode >= 300) return 0;
      final decoded = jsonDecode(response.body);
      final data = decoded is Map ? decoded['data'] : null;
      return data is Map ? (data['created'] is int ? data['created'] : 0) : 0;
    } catch (_) {
      return 0;
    }
  }

  static Future<void> markNotificationRead(String id) async {
    final token = await _requireNotificationToken();
    final response = await _client
        .post(
          Uri.parse('$_baseUrl/notifications/${Uri.encodeComponent(id)}/read'),
          headers: _notificationHeaders(token),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NotificationApiException(
        _notificationError(response, 'update'),
        statusCode: response.statusCode,
      );
    }
  }

  static Future<void> markAllNotificationsRead() async {
    final token = await _requireNotificationToken();
    final response = await _client
        .post(
          Uri.parse('$_baseUrl/notifications/read-all'),
          headers: _notificationHeaders(token),
        )
        .timeout(const Duration(seconds: 15));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NotificationApiException(
        _notificationError(response, 'update'),
        statusCode: response.statusCode,
      );
    }
  }

  static Future<void> deleteNotification(String id) async {
    final token = await _requireNotificationToken();
    final response = await _client
        .delete(
          Uri.parse('$_baseUrl/notifications/${Uri.encodeComponent(id)}'),
          headers: _notificationHeaders(token),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NotificationApiException(
        _notificationError(response, 'delete'),
        statusCode: response.statusCode,
      );
    }
  }

  static Future<void> updateNotificationPreference(
    String id, {
    bool? removed,
    bool? pinned,
    bool? ignored,
  }) async {
    final token = await _requireNotificationToken();
    final response = await _client
        .patch(
          Uri.parse(
            '$_baseUrl/notifications/${Uri.encodeComponent(id)}/preferences',
          ),
          headers: _notificationHeaders(token),
          body: jsonEncode(<String, dynamic>{
            if (removed != null) 'removed': removed,
            if (pinned != null) 'pinned': pinned,
            if (ignored != null) 'ignored': ignored,
          }),
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw NotificationApiException(
        _notificationError(response, 'update'),
        statusCode: response.statusCode,
      );
    }
  }

  // Menu endpoints - using Firebase
  static Future<Map<String, dynamic>> getMenuItems() async {
    final items = await FirebaseService.getMenuItems();
    return {'data': items};
  }

  static Stream<List<Map<String, dynamic>>> getMenuItemsStream() {
    return FirebaseService.getMenuItemsStream();
  }

  static Future<Map<String, dynamic>> getRecipes() async {
    final items = await FirebaseService.getRecipes();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createRecipe({
    required String name,
    required int baseServings,
    required List<Map<String, dynamic>> ingredients,
  }) async {
    final item = await FirebaseService.createRecipe({
      'name': name,
      'baseServings': baseServings,
      'ingredients': ingredients,
    });
    return {'data': item};
  }

  static Future<Map<String, dynamic>> createMenuItem({
    required String name,
    required String category,
    List<String>? categories,
    String? recipeId,
    String? inventoryItemId,
    required int price,
    required int availableServings,
    bool? isAvailable,
    String? description,
  }) async {
    final item = await FirebaseService.createMenuItem({
      'name': name,
      'category': category,
      if (categories != null) 'categories': categories,
      if (recipeId != null && recipeId.trim().isNotEmpty)
        'recipeId': recipeId.trim(),
      if (inventoryItemId != null && inventoryItemId.trim().isNotEmpty)
        'inventoryItemId': inventoryItemId.trim(),
      'price': price,
      'availableServings': availableServings,
      'description': description ?? '',
      'isAvailable': isAvailable ?? true,
    });
    return {'data': item};
  }

  static Future<Map<String, dynamic>> updateMenuItem(
    String id, {
    String? name,
    String? category,
    List<String>? categories,
    String? recipeId,
    String? inventoryItemId,
    int? price,
    int? availableServings,
    String? description,
    bool? isAvailable,
  }) async {
    final Map<String, dynamic> updates = {};
    if (name != null) updates['name'] = name;
    if (category != null) updates['category'] = category;
    if (categories != null) updates['categories'] = categories;
    if (recipeId != null) {
      final trimmed = recipeId.trim();
      if (trimmed.isEmpty) {
        updates['recipeId'] = '';
      } else {
        updates['recipeId'] = trimmed;
      }
    }
    if (inventoryItemId != null) {
      final trimmed = inventoryItemId.trim();
      if (trimmed.isEmpty) {
        updates['inventoryItemId'] = '';
      } else {
        updates['inventoryItemId'] = trimmed;
      }
    }
    if (price != null) updates['price'] = price;
    if (availableServings != null) {
      updates['availableServings'] = availableServings;
    }
    if (description != null) updates['description'] = description;
    if (isAvailable != null) updates['isAvailable'] = isAvailable;

    final item = await FirebaseService.updateMenuItem(id, updates);
    return {'data': item};
  }

  static Future<Map<String, dynamic>> deleteMenuItem(String id) async {
    await FirebaseService.deleteMenuItem(id);
    return {'success': true};
  }

  // Order endpoints
  static Future<Map<String, dynamic>> createOrder({
    required List<Map<String, dynamic>> items,
    String paymentMethod = 'cash',
    String? notes,
    String? orderId,
    bool completeNow = false,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String? paymentStatus,
    int? tableNumber,
  }) async {
    // Calculate total amount
    double totalAmount = 0;
    for (final item in items) {
      final priceRaw = item['price'];
      final price = priceRaw is num
          ? priceRaw.toDouble()
          : double.tryParse((priceRaw ?? '').toString()) ?? 0.0;
      final qty = (item['quantity'] as int?) ??
          int.tryParse((item['quantity'] ?? '').toString()) ??
          0;
      totalAmount += price * qty;
    }

    // `completeNow` is passed through rather than implemented by creating the
    // order and then calling completeOrder: createOrder already deducts stock
    // in its transaction, so completing afterwards would deduct it twice.
    final order = await FirebaseService.createOrder({
      'items': items,
      'totalAmount': totalAmount,
      'paymentMethod': paymentMethod,
      'notes': notes ?? '',
      'status': completeNow ? 'completed' : FirebaseService.activeOrderStatus,
      if (amountReceived != null) 'amountReceived': amountReceived,
      if (change != null) 'change': change,
      if (referenceNumber != null && referenceNumber.isNotEmpty)
        'referenceNumber': referenceNumber,
      'paymentStatus': completeNow
          ? (paymentStatus ?? 'paid')
          : (paymentStatus ?? 'pending'),
      if (tableNumber != null) 'tableNumber': tableNumber,
    },
        orderId: orderId,
        status: completeNow ? 'completed' : FirebaseService.activeOrderStatus);
    return {'data': order};
  }

  static Future<Map<String, dynamic>> getTodayOrders() async {
    final orders = await FirebaseService.getTodayOrders();
    return {'data': orders};
  }

  static Future<Map<String, dynamic>> getOrdersByDateRange({
    required DateTime startDate,
    required DateTime endDate,
  }) async {
    final orders =
        await FirebaseService.getOrders(startDate: startDate, endDate: endDate);
    return {'data': orders};
  }

  /// All orders for the current eatery. Shares the same de-duplicated query as
  /// the summary/item-performance helpers so one screen load fetches once.
  static Future<Map<String, dynamic>> getAllOrders() async {
    final orders = await FirebaseService.getOrders();
    return {'data': orders};
  }

  static Future<Map<String, dynamic>> getPendingOrders({int limit = 20}) async {
    final orders = await FirebaseService.getPendingOrders(limit: limit);
    return {'data': orders};
  }

  static Stream<List<Map<String, dynamic>>> getPendingOrdersStream({
    int limit = 20,
  }) {
    return FirebaseService.getPendingOrdersStream(limit: limit);
  }

  static Stream<List<Map<String, dynamic>>> getTableLocksStream() {
    return FirebaseService.getTableLocksStream();
  }

  static Future<List<Map<String, dynamic>>> getOrdersByIds(
      List<String> orderIds) async {
    return FirebaseService.getOrdersByIds(orderIds);
  }

  static Future<void> clearTable(int tableNumber) async {
    await FirebaseService.clearTable(tableNumber);
  }

  static Future<void> mergeTables({
    required int anchorTable,
    required List<int> memberTables,
  }) async {
    await FirebaseService.mergeTables(
      anchorTable: anchorTable,
      memberTables: memberTables,
    );
  }

  static Future<Map<String, dynamic>> addItemsToPendingOrder({
    required String orderId,
    required List<Map<String, dynamic>> items,
    String? addRequestId,
  }) async {
    final updated = await FirebaseService.addItemsToPendingOrder(
      orderId,
      items,
      addRequestId: resolveAddRequestId(addRequestId),
    );
    return {'data': updated};
  }

  static Future<Map<String, dynamic>> getOrderById(String orderId) async {
    final order = await FirebaseService.getOrderById(orderId);
    return {'data': order};
  }

  static Future<Map<String, dynamic>> setOrderItemPrepared(
    String orderId,
    int itemIndex, {
    required bool prepared,
  }) async {
    final res = await FirebaseService.setOrderItemPrepared(
      orderId,
      itemIndex,
      prepared: prepared,
    );
    return {'data': res};
  }

  static Future<Map<String, dynamic>> setOrderItemsPrepared(
    String orderId,
    List<int> itemIndexes, {
    required bool prepared,
  }) async {
    final res = await FirebaseService.setOrderItemsPrepared(
      orderId,
      itemIndexes,
      prepared: prepared,
    );
    return {'data': res};
  }

  static Future<Map<String, dynamic>> completeOrder(
    String orderId, {
    String? paymentMethod,
    double? amountReceived,
    double? change,
    String? referenceNumber,
    String? paymentStatus,
  }) async {
    final res = await FirebaseService.completeOrder(
      orderId,
      paymentMethod: paymentMethod,
      amountReceived: amountReceived,
      change: change,
      referenceNumber: referenceNumber,
      paymentStatus: paymentStatus,
    );
    return {'data': res};
  }

  static Future<Map<String, dynamic>> voidOrder(
    String orderId, {
    String reason = '',
  }) async {
    await FirebaseService.voidOrder(orderId, reason: reason);
    return {'ok': true};
  }

  static Future<Map<String, dynamic>> voidOrderItems(
    String orderId,
    List<Map<String, dynamic>> itemsToVoid, {
    String reason = '',
  }) async {
    await FirebaseService.voidOrderItems(orderId, itemsToVoid, reason: reason);
    return {'ok': true};
  }

  static Future<Map<String, dynamic>> restoreOrderToPending(
      String orderId) async {
    await FirebaseService.restoreOrderToPending(orderId);
    return {'ok': true};
  }

  // Inventory endpoints
  static Future<Map<String, dynamic>> getInventoryItems(
      {String? category}) async {
    final items = await FirebaseService.getInventoryItems(category: category);
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createInventoryItem({
    required String name,
    required String category,
    required double currentStock,
    required String unit,
    required double minStock,
    required double unitCost,
    double? sellingPrice,
    String? supplier,
    Map<String, dynamic>? extra,
  }) async {
    final item = await FirebaseService.createInventoryItem({
      'name': name,
      'category': category,
      'currentStock': currentStock,
      'unit': unit,
      'minStock': minStock,
      'unitCost': unitCost,
      if (sellingPrice != null) 'sellingPrice': sellingPrice,
      'supplier': supplier ?? '',
      ...?extra,
    });
    return {'data': item};
  }

  static Future<Map<String, dynamic>> updateInventoryItem(
    String id, {
    String? name,
    String? category,
    double? minStock,
    double? unitCost,
    double? sellingPrice,
    String? supplier,
    Map<String, dynamic>? extra,
  }) async {
    final Map<String, dynamic> updates = {};
    if (name != null) updates['name'] = name;
    if (category != null) updates['category'] = category;
    if (minStock != null) updates['minStock'] = minStock;
    if (unitCost != null) updates['unitCost'] = unitCost;
    if (sellingPrice != null) updates['sellingPrice'] = sellingPrice;
    if (supplier != null) updates['supplier'] = supplier;
    if (extra != null) {
      const protectedKeys = {
        'id',
        'eateryId',
        'currentStock',
        'lastPurchaseCost',
        'avgCost',
        'createdAt',
        'updatedAt',
        'stockLogs',
      };
      for (final entry in extra.entries) {
        if (!protectedKeys.contains(entry.key))
          updates[entry.key] = entry.value;
      }
    }

    final item = await FirebaseService.updateInventoryItem(id, updates);
    return {'data': item};
  }

  static Future<Map<String, dynamic>> updateInventoryStock(
    String id, {
    required double quantity,
    String operation = 'set',
  }) async {
    final item =
        await FirebaseService.updateInventoryStock(id, quantity, operation);
    return {'data': item};
  }

  static Future<Map<String, dynamic>> markInventoryDamaged(
    String id, {
    required double quantity,
    String reason = 'Damaged',
  }) async {
    final item = await FirebaseService.createDamagedItem(id, quantity, reason);
    return {'data': item};
  }

  static Future<Map<String, dynamic>> getDamagedItems() async {
    final items = await FirebaseService.getDamagedItems();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> getLowStockItems() async {
    final items = await FirebaseService.getLowStockItems();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> deleteInventoryItem(String id) async {
    await FirebaseService.deleteInventoryItem(id);
    return {'success': true};
  }

  // Inventory audit trail (durable, Firestore-backed history).
  static Future<Map<String, dynamic>> getStockMovements() async {
    final items = await FirebaseService.getStockMovements();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createStockMovement(
    Map<String, dynamic> movement,
  ) async {
    final result = await FirebaseService.createStockMovement(movement);
    return {'data': result};
  }

  static Future<Map<String, dynamic>> getPurchaseReceipts() async {
    final items = await FirebaseService.getPurchaseReceipts();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createPurchaseReceipt(
    Map<String, dynamic> receipt,
  ) async {
    final result = await FirebaseService.createPurchaseReceipt(receipt);
    return {'data': result};
  }

  static Future<Map<String, dynamic>> getStockAdjustments() async {
    final items = await FirebaseService.getStockAdjustments();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createStockAdjustment(
    Map<String, dynamic> adjustment,
  ) async {
    final result = await FirebaseService.createStockAdjustment(adjustment);
    return {'data': result};
  }

  // Analytics endpoints
  static Future<Map<String, dynamic>> getDailySalesAnalytics(
      {int days = 30}) async {
    final data = await FirebaseService.getDailySalesAnalytics(days: days);
    return {'data': data};
  }

  static Future<Map<String, dynamic>> getIngredientUsageByMenuItem({
    int days = 30,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final data = await FirebaseService.getIngredientUsageByMenuItem(
      days: days,
      startDate: startDate,
      endDate: endDate,
    );
    return {'data': data};
  }

  static Future<Map<String, dynamic>> getItemPerformance({
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final data = await FirebaseService.getItemPerformance(
      startDate: startDate,
      endDate: endDate,
    );
    return {'data': data};
  }

  static Future<Map<String, dynamic>> getSummaryStats() async {
    final data = await FirebaseService.getSummaryStats();
    return {'data': data};
  }

  // Get order count forecast based on historical day-of-week averages
  static Future<Map<String, dynamic>> getOrdersForecast({int days = 7}) async {
    try {
      // Get last 60 days of orders for historical analysis
      final endDate = DateTime.now();
      final startDate = endDate.subtract(const Duration(days: 60));
      final ordersResult =
          await getOrdersByDateRange(startDate: startDate, endDate: endDate);
      final orders = ordersResult['data'] as List<dynamic>? ?? [];

      // Group orders by day of week (1=Monday, 7=Sunday)
      final dayOfWeekOrderCounts = <int, List<int>>{};
      for (int i = 1; i <= 7; i++) {
        dayOfWeekOrderCounts[i] = [];
      }

      // Count orders per day
      final ordersPerDay = <String, int>{};
      for (final order in orders) {
        if (order is Map) {
          final createdAt = order['createdAt'];
          final status = (order['status'] ?? '').toString().toLowerCase();

          if (createdAt != null && status == 'completed') {
            // Handle both Timestamp and String formats
            DateTime? orderDate;
            if (createdAt is Timestamp) {
              orderDate = createdAt.toDate();
            } else if (createdAt is String) {
              orderDate = DateTime.tryParse(createdAt);
            }
            if (orderDate != null) {
              final dateStr = orderDate.toIso8601String().split('T')[0];
              ordersPerDay[dateStr] = (ordersPerDay[dateStr] ?? 0) + 1;
            }
          }
        }
      }

      // Group by day of week
      for (var i = 0; i < 60; i++) {
        final date = endDate.subtract(Duration(days: i));
        final dateStr = date.toIso8601String().split('T')[0];
        final dayOfWeek = date.weekday;
        final count = ordersPerDay[dateStr] ?? 0;
        dayOfWeekOrderCounts[dayOfWeek]!.add(count);
      }

      // Calculate average orders per day of week (plus spread for confidence)
      final dayOfWeekAverages = <int, double>{};
      final dayOfWeekStdDev = <int, double>{};
      final dayOfWeekSamples = <int, int>{};
      for (int i = 1; i <= 7; i++) {
        final counts = dayOfWeekOrderCounts[i]!;
        if (counts.isNotEmpty) {
          final sum = counts.reduce((a, b) => a + b);
          final mean = sum / counts.length;
          dayOfWeekAverages[i] = mean;
          // Standard deviation of the observations for this weekday.
          final variance = counts
                  .map((c) => (c - mean) * (c - mean))
                  .reduce((a, b) => a + b) /
              counts.length;
          dayOfWeekStdDev[i] = variance <= 0 ? 0.0 : math.sqrt(variance);
          // Only count days that actually had orders as usable samples.
          dayOfWeekSamples[i] = counts.where((c) => c > 0).length;
        } else {
          dayOfWeekAverages[i] = 0.0;
          dayOfWeekStdDev[i] = 0.0;
          dayOfWeekSamples[i] = 0;
        }
      }

      // Generate forecast
      final forecast = <Map<String, dynamic>>[];
      for (var i = 1; i <= days; i++) {
        final date = endDate.add(Duration(days: i));
        final dayOfWeek = date.weekday;
        final mean = dayOfWeekAverages[dayOfWeek]!;
        final predictedOrders = mean.round();
        final confidence = _forecastConfidence(
          mean: mean,
          stdDev: dayOfWeekStdDev[dayOfWeek]!,
          sampleSize: dayOfWeekSamples[dayOfWeek]!,
        );

        forecast.add({
          'day': i,
          'date': date.toIso8601String().split('T')[0],
          'predictedOrders': predictedOrders,
          'confidence': confidence,
          'sampleSize': dayOfWeekSamples[dayOfWeek],
          'dayName': _getDayName(date.weekday),
          'isWeekend': date.weekday == 6 || date.weekday == 7,
        });
      }

      return {
        'data': forecast,
        'model': 'historical_day_of_week',
        'note': 'Based on average orders per day of week from last 60 days',
      };
    } catch (e) {
      // Fallback: return zeros if no data available
      return _generateEmptyForecast(days);
    }
  }

  static Map<String, dynamic> _generateEmptyForecast(int days) {
    final forecast = <Map<String, dynamic>>[];
    final now = DateTime.now();
    for (var i = 1; i <= days; i++) {
      final date = now.add(Duration(days: i));
      forecast.add({
        'day': i,
        'date': date.toIso8601String().split('T')[0],
        'predictedOrders': 0,
        'confidence': 0.0,
        'dayName': _getDayName(date.weekday),
        'isWeekend': date.weekday == 6 || date.weekday == 7,
      });
    }
    return {
      'data': forecast,
      'model': 'empty',
      'note': 'No historical data available'
    };
  }

  static Future<Map<String, dynamic>> getSalesForecast({int days = 7}) async {
    try {
      // Get last 60 days of orders for historical revenue analysis
      final endDate = DateTime.now();
      final startDate = endDate.subtract(const Duration(days: 60));
      final ordersResult =
          await getOrdersByDateRange(startDate: startDate, endDate: endDate);
      final orders = ordersResult['data'] as List<dynamic>? ?? [];

      // Group revenue by day of week (1=Monday, 7=Sunday)
      final dayOfWeekRevenues = <int, List<double>>{};
      for (int i = 1; i <= 7; i++) {
        dayOfWeekRevenues[i] = [];
      }

      // Calculate daily revenue
      final dailyRevenue = <String, double>{};
      for (final order in orders) {
        if (order is Map) {
          final createdAt = order['createdAt'];
          final total = (order['totalAmount'] as num?)?.toDouble() ?? 0.0;
          final status = (order['status'] ?? '').toString().toLowerCase();

          if (createdAt != null && status == 'completed') {
            // Handle both Timestamp and String formats
            DateTime? orderDate;
            if (createdAt is Timestamp) {
              orderDate = createdAt.toDate();
            } else if (createdAt is String) {
              orderDate = DateTime.tryParse(createdAt);
            }
            if (orderDate != null) {
              final dateStr = orderDate.toIso8601String().split('T')[0];
              dailyRevenue[dateStr] = (dailyRevenue[dateStr] ?? 0.0) + total;
            }
          }
        }
      }

      // Group revenue by day of week
      for (var i = 0; i < 60; i++) {
        final date = endDate.subtract(Duration(days: i));
        final dateStr = date.toIso8601String().split('T')[0];
        final dayOfWeek = date.weekday;
        final revenue = dailyRevenue[dateStr] ?? 0.0;
        dayOfWeekRevenues[dayOfWeek]!.add(revenue);
      }

      // Calculate average revenue per day of week (plus spread for confidence)
      final dayOfWeekAverages = <int, double>{};
      final dayOfWeekStdDev = <int, double>{};
      final dayOfWeekSamples = <int, int>{};
      for (int i = 1; i <= 7; i++) {
        final revenues = dayOfWeekRevenues[i]!;
        if (revenues.isNotEmpty) {
          final sum = revenues.reduce((a, b) => a + b);
          final mean = sum / revenues.length;
          dayOfWeekAverages[i] = mean;
          final variance = revenues
                  .map((r) => (r - mean) * (r - mean))
                  .reduce((a, b) => a + b) /
              revenues.length;
          dayOfWeekStdDev[i] = variance <= 0 ? 0.0 : math.sqrt(variance);
          dayOfWeekSamples[i] = revenues.where((r) => r > 0).length;
        } else {
          dayOfWeekAverages[i] = 0.0;
          dayOfWeekStdDev[i] = 0.0;
          dayOfWeekSamples[i] = 0;
        }
      }

      // Generate forecast
      final forecast = <Map<String, dynamic>>[];
      for (var i = 1; i <= days; i++) {
        final date = endDate.add(Duration(days: i));
        final dayOfWeek = date.weekday;
        final mean = dayOfWeekAverages[dayOfWeek]!;
        final predictedRevenue = mean.round();
        final confidence = _forecastConfidence(
          mean: mean,
          stdDev: dayOfWeekStdDev[dayOfWeek]!,
          sampleSize: dayOfWeekSamples[dayOfWeek]!,
        );

        forecast.add({
          'day': i,
          'date': date.toIso8601String().split('T')[0],
          'predictedRevenue': predictedRevenue,
          'confidence': confidence,
          'sampleSize': dayOfWeekSamples[dayOfWeek],
          'dayName': _getDayName(date.weekday),
          'isWeekend': date.weekday == 6 || date.weekday == 7,
        });
      }

      return {
        'data': forecast,
        'model': 'historical_day_of_week',
        'note': 'Based on average revenue per day of week from last 60 days',
      };
    } catch (e) {
      // Fallback: return zeros if no data available
      return _generateEmptySalesForecast(days);
    }
  }

  static Map<String, dynamic> _generateEmptySalesForecast(int days) {
    final forecast = <Map<String, dynamic>>[];
    final now = DateTime.now();
    for (var i = 1; i <= days; i++) {
      final date = now.add(Duration(days: i));
      forecast.add({
        'day': i,
        'date': date.toIso8601String().split('T')[0],
        'predictedRevenue': 0,
        'confidence': 0.0,
        'dayName': _getDayName(date.weekday),
        'isWeekend': date.weekday == 6 || date.weekday == 7,
      });
    }
    return {
      'data': forecast,
      'model': 'empty',
      'note': 'No historical data available'
    };
  }

  static Future<Map<String, dynamic>> getRecommendations() async {
    try {
      const windowDays = 30;
      final now = DateTime.now();
      final start = DateTime(now.year, now.month, now.day)
          .subtract(const Duration(days: windowDays - 1));
      final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);

      final ordersResult =
          await getOrdersByDateRange(startDate: start, endDate: end);
      final orders = ordersResult['data'] as List<dynamic>? ?? [];

      final inventoryResult = await getInventoryItems();
      final inventory = inventoryResult['data'] as List<dynamic>? ?? [];

      final data = buildRecommendationData(
        orders: orders,
        inventory: inventory,
        now: now,
        windowDays: windowDays,
      );

      return {
        'available': true,
        'windowDays': windowDays,
        'data': data,
      };
    } catch (e) {
      return {
        'available': false,
        'error': e.toString(),
        'windowDays': 30,
        'data': {
          'promoteItems': [],
          'removeItems': [],
          'optimizeInventory': [],
        }
      };
    }
  }

  static Map<String, dynamic> buildRecommendationData({
    required List<dynamic> orders,
    required List<dynamic> inventory,
    required DateTime now,
    int windowDays = 30,
  }) {
    final start = DateTime(now.year, now.month, now.day)
        .subtract(Duration(days: windowDays - 1));
    final end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);

    final promoteItems = <Map<String, dynamic>>[];
    final removeItems = <Map<String, dynamic>>[];
    final optimizeInventory = <Map<String, dynamic>>[];

    DateTime? parseDate(dynamic value) {
      if (value is Timestamp) return value.toDate();
      if (value is DateTime) return value;
      if (value is int) return DateTime.fromMillisecondsSinceEpoch(value);
      if (value is String) return DateTime.tryParse(value);
      return null;
    }

    double asDouble(dynamic value) {
      if (value is num) return value.toDouble();
      return double.tryParse(value?.toString() ?? '') ?? 0.0;
    }

    final itemSales = <String, Map<String, dynamic>>{};
    for (final order in orders) {
      if (order is! Map) continue;
      final status = (order['status'] ?? '').toString().toLowerCase();
      if (status != 'completed') continue;

      final orderDate = parseDate(order['completedAt'] ?? order['createdAt']);
      if (orderDate == null) continue;
      final orderDay = DateTime(orderDate.year, orderDate.month, orderDate.day);
      if (orderDay.isBefore(start) || orderDay.isAfter(end)) continue;

      final items = order['items'] as List<dynamic>? ?? const [];
      for (final item in items) {
        if (item is! Map) continue;
        final rawName = item['name'] ?? item['itemName'] ?? 'Unknown';
        final trimmedName = rawName.toString().trim();
        final name = trimmedName.isEmpty ? 'Unknown' : trimmedName;
        final rawId = item['menuItemId'] ?? item['id'] ?? item['itemId'];
        final id = rawId?.toString().trim() ?? '';
        final key = id.isNotEmpty ? 'id:$id' : 'name:${name.toLowerCase()}';
        final qty = asDouble(item['quantity'] ?? item['qty']).round();
        final price = asDouble(item['price'] ?? item['unitPrice']);

        final entry = itemSales.putIfAbsent(
          key,
          () => {
            'key': key,
            'name': name,
            'totalSold': 0,
            'revenue': 0.0,
            'lastSoldAt': null,
          },
        );
        entry['totalSold'] = (entry['totalSold'] as int) + (qty > 0 ? qty : 1);
        entry['revenue'] =
            (entry['revenue'] as double) + (price * (qty > 0 ? qty : 1));
        final previous = entry['lastSoldAt'] as DateTime?;
        if (previous == null || orderDate.isAfter(previous)) {
          entry['lastSoldAt'] = orderDate;
        }
      }
    }

    final sortedItems = itemSales.values.toList()
      ..sort((a, b) {
        final bySold = (b['totalSold'] as int).compareTo(a['totalSold'] as int);
        if (bySold != 0) return bySold;
        return (b['revenue'] as double).compareTo(a['revenue'] as double);
      });

    final promoteCandidates = sortedItems
        .where((item) => (item['totalSold'] as int) >= 5)
        .take(3)
        .toList();
    final promotedKeys = promoteCandidates.map((item) => item['key']).toSet();

    for (final item in promoteCandidates) {
      final sold = item['totalSold'] as int;
      final revenue = item['revenue'] as double;
      promoteItems.add({
        'name': item['name'],
        'reason':
            'Strong seller — $sold sold in the last $windowDays days (${_currencyShort(revenue)} revenue)',
        'expectedIncrease': '15-20%',
        'impact': '≈${_currencyShort(revenue * 0.15)} potential lift',
        'severity': sold >= 20 ? 'high' : 'medium',
      });
    }

    final removeCandidates = sortedItems
        .where((item) =>
            !promotedKeys.contains(item['key']) &&
            (item['totalSold'] as int) <= 2)
        .take(3)
        .toList();
    for (final item in removeCandidates) {
      final sold = item['totalSold'] as int;
      removeItems.add({
        'name': item['name'],
        'reason': 'Low demand — only $sold sold in the last $windowDays days',
        'wasteReduction': 'Reduce slow-mover stock',
        'impact': 'Frees shelf space & stock capital',
        'severity': sold <= 1 ? 'high' : 'low',
      });
    }

    for (final invItem in inventory) {
      if (invItem is! Map) continue;
      final raw = Map<String, dynamic>.from(invItem);
      final name = (raw['name'] ?? '').toString().trim();
      if (name.isEmpty) continue;

      InventoryItem item;
      try {
        item = InventoryItem.fromJson(raw);
      } catch (_) {
        continue;
      }

      final unit = item.effectiveBaseUnit.trim().isEmpty
          ? 'units'
          : item.effectiveBaseUnit;
      final reorderLevel =
          item.reorderPoint > 0 ? item.reorderPoint : item.minStock;
      final qty = suggestedRestockQty(item);

      if (qty > 0) {
        final reason = item.maxStock > item.currentStock
            ? 'Below max stock (${item.currentStock.toStringAsFixed(1)} of ${item.maxStock.toStringAsFixed(1)} $unit max)'
            : reorderLevel > 0
                ? 'Stock low (${item.currentStock.toStringAsFixed(1)} of ${reorderLevel.toStringAsFixed(1)} $unit threshold)'
                : 'Out of stock';
        optimizeInventory.add({
          'ingredient': name,
          'reason': reason,
          'action': 'Order ${qty.toStringAsFixed(0)} $unit',
          'impact': 'Restore to reorder target',
          'severity': item.currentStock <= 0 ||
                  (reorderLevel > 0 && item.currentStock < reorderLevel * 0.5)
              ? 'high'
              : 'medium',
        });
      } else if (item.minStock > 0 && item.currentStock > item.minStock * 5) {
        final excess = item.currentStock - (item.minStock * 3);
        optimizeInventory.add({
          'ingredient': name,
          'reason':
              'Overstocked (${item.currentStock.toStringAsFixed(1)} $unit, ${(item.currentStock / item.minStock).toStringAsFixed(1)}× minimum)',
          'action': 'Pause reordering or run a promo to use stock',
          'impact': '${excess.toStringAsFixed(0)} $unit above target',
          'severity': 'low',
        });
      }
    }

    const severityRank = {'high': 0, 'medium': 1, 'low': 2};
    optimizeInventory.sort((a, b) {
      final sa = severityRank[a['severity']] ?? 3;
      final sb = severityRank[b['severity']] ?? 3;
      return sa.compareTo(sb);
    });

    return {
      'promoteItems': promoteItems,
      'removeItems': removeItems,
      'optimizeInventory': optimizeInventory.take(6).toList(),
    };
  }

  /// Compact peso formatter for recommendation copy (e.g. ₱12.5k).
  static String _currencyShort(double value) {
    if (value >= 1000000) return '₱${(value / 1000000).toStringAsFixed(1)}M';
    if (value >= 1000) return '₱${(value / 1000).toStringAsFixed(1)}k';
    return '₱${value.toStringAsFixed(0)}';
  }

  static String _getDayName(int weekday) {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return days[weekday - 1];
  }

  /// Derives a 0.5–0.95 confidence score for a weekday forecast from how
  /// consistent that weekday's history has been (coefficient of variation),
  /// with a small penalty for thin samples. Mirrors the server model so both
  /// paths report comparable numbers.
  static double _forecastConfidence({
    required double mean,
    required double stdDev,
    required int sampleSize,
  }) {
    if (mean <= 0) return 0.0;
    final cv = stdDev / mean;
    var confidence = 1 - cv;
    // Thin samples (few observed weeks) lower confidence.
    if (sampleSize < 4) {
      confidence -= (4 - sampleSize) * 0.05;
    }
    confidence = confidence.clamp(0.5, 0.95);
    return (confidence * 100).round() / 100;
  }

  // Finance endpoints
  static Future<Map<String, dynamic>> getExpenses() async {
    final items = await FirebaseService.getExpenses();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createExpense({
    required String name,
    required String category,
    required double amount,
    DateTime? date,
    String? notes,
    String? supplierName,
    String? supplierId,
    String? receiptNumber,
    String? paymentMethod,
    String? paymentStatus,
    double? taxAmount,
  }) async {
    final item = await FirebaseService.createExpense({
      'name': name,
      'category': category,
      'amount': amount,
      if (date != null) 'date': date.toIso8601String(),
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (supplierName != null && supplierName.trim().isNotEmpty)
        'supplierName': supplierName.trim(),
      if (supplierId != null && supplierId.trim().isNotEmpty)
        'supplierId': supplierId.trim(),
      if (receiptNumber != null && receiptNumber.trim().isNotEmpty)
        'receiptNumber': receiptNumber.trim(),
      if (paymentMethod != null && paymentMethod.trim().isNotEmpty)
        'paymentMethod': paymentMethod.trim(),
      if (paymentStatus != null && paymentStatus.trim().isNotEmpty)
        'paymentStatus': paymentStatus.trim(),
      if (taxAmount != null && taxAmount > 0) 'taxAmount': taxAmount,
    });
    return {'data': item};
  }

  /// Auto-posts a recorded inventory purchase to finance expenses. Idempotent:
  /// if the receipt was already posted, the existing expense is returned.
  static Future<Map<String, dynamic>> postInventoryPurchaseExpense({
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
    String? createdBy,
  }) async {
    final item = await FirebaseService.createExpenseFromPurchase(
      purchaseReceiptId: purchaseReceiptId,
      receiptNumber: receiptNumber,
      total: total,
      date: date,
      supplierName: supplierName,
      supplierId: supplierId,
      notes: notes,
      category: category,
      paymentStatus: paymentStatus,
      paymentMethod: paymentMethod,
      createdBy: createdBy,
    );
    return {'data': item};
  }

  static Future<Map<String, dynamic>?> findLinkedPurchaseExpense(
    String purchaseReceiptId,
  ) {
    return FirebaseService.findExpenseByLinkedPurchase(purchaseReceiptId);
  }

  static Future<Map<String, dynamic>> postPayrollPayoutExpense({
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
    final item = await FirebaseService.createExpenseFromPayrollPayout(
      payoutId: payoutId,
      weekStart: weekStart,
      staffUid: staffUid,
      staffName: staffName,
      amount: amount,
      paidAt: paidAt,
      paidByName: paidByName,
      periodEnd: periodEnd,
      daysPaid: daysPaid,
    );
    return {'data': item};
  }

  static Future<Map<String, dynamic>> deleteExpense(String id) async {
    await FirebaseService.deleteExpense(id);
    return {'success': true};
  }

  static Future<Map<String, dynamic>> getPayables() async {
    final items = await FirebaseService.getPayables();
    return {'data': items};
  }

  static Future<Map<String, dynamic>> createPayable({
    required String name,
    required double amount,
    required String frequency,
    DateTime? dueDate,
    String? notes,
    String? vendor,
    int? dueDay,
    List<int>? dueDays,
    int? dueMonth,
    bool isVariable = false,
    double? estimateAmount,
  }) async {
    final item = await FirebaseService.createPayable({
      'name': name,
      'amount': amount,
      'frequency': frequency,
      if (dueDate != null) 'dueDate': dueDate.toIso8601String(),
      if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim(),
      if (vendor != null && vendor.trim().isNotEmpty) 'vendor': vendor.trim(),
      if (dueDay != null) 'dueDay': dueDay,
      if (dueDays != null) 'dueDays': dueDays,
      if (dueMonth != null) 'dueMonth': dueMonth,
      'isVariable': isVariable,
      if (isVariable && estimateAmount != null && estimateAmount > 0)
        'estimateAmount': estimateAmount,
    });
    return {'data': item};
  }

  static Future<Map<String, dynamic>> updatePayableStatus(
    String id, {
    required String status,
  }) async {
    await FirebaseService.updatePayableStatus(id, status: status);
    return {'success': true};
  }

  static Future<Map<String, dynamic>> updatePayable(
    String id, {
    required String name,
    required double amount,
    required String frequency,
    DateTime? dueDate,
    String? notes,
    String? vendor,
    int? dueDay,
    List<int>? dueDays,
    int? dueMonth,
    bool isVariable = false,
    double? estimateAmount,
  }) async {
    final item = await FirebaseService.updatePayable(id, {
      'name': name,
      'amount': amount,
      'frequency': frequency,
      if (dueDate != null) 'dueDate': dueDate.toIso8601String(),
      if (notes != null) 'notes': notes.trim(),
      if (vendor != null && vendor.trim().isNotEmpty) 'vendor': vendor.trim(),
      if (dueDay != null) 'dueDay': dueDay,
      if (dueDays != null) 'dueDays': dueDays,
      if (dueMonth != null) 'dueMonth': dueMonth,
      'isVariable': isVariable,
      'estimateAmount':
          (isVariable && estimateAmount != null && estimateAmount > 0)
              ? estimateAmount
              : FieldValue.delete(),
    });
    return {'data': item};
  }

  /// Records an actual payment for a payable, mirroring it into expenses and
  /// updating the bill's rolling amount history. Admin-only on the backend.
  static Future<Map<String, dynamic>> recordPayablePayment({
    required Map<String, dynamic> payable,
    required double amount,
    String category = 'Bills',
    DateTime? date,
  }) async {
    final expense = await FirebaseService.recordPayablePayment(
      payable: payable,
      amount: amount,
      category: category,
      date: date,
    );
    return {'data': expense};
  }

  /// Removes the expense mirrored when a payable was marked paid.
  static Future<Map<String, dynamic>> removePayablePaymentExpense(
    String payableId,
  ) async {
    await FirebaseService.removePayablePaymentExpense(payableId);
    return {'success': true};
  }

  static Future<Map<String, dynamic>?> findLinkedPayableExpense(
    String payableId,
  ) {
    return FirebaseService.findExpenseByLinkedPayable(payableId);
  }

  static Future<Map<String, dynamic>> deletePayable(String id) async {
    await FirebaseService.deletePayable(id);
    return {'success': true};
  }

  // Staff meal endpoints
  static Future<Map<String, dynamic>> createStaffMealOrder(
      Map<String, dynamic> data) async {
    final order = await FirebaseService.createStaffMealOrder(data);
    return {'data': order};
  }

  static Future<Map<String, dynamic>> getStaffMealOrders({
    String? eateryId,
    String? staffId,
    DateTime? startDate,
    DateTime? endDate,
  }) async {
    final orders = await FirebaseService.getStaffMealOrders(
      eateryId: eateryId,
      staffId: staffId,
      startDate: startDate,
      endDate: endDate,
    );
    return {'data': orders};
  }

  static Future<Map<String, dynamic>> updateStaffMealOrderStatus(
    String id, {
    required String eateryId,
    required String status,
  }) async {
    await FirebaseService.updateStaffMealOrderStatus(
      id,
      eateryId: eateryId,
      status: status,
    );
    return {'success': true};
  }

  static Future<Map<String, dynamic>> addItemsToOrder(
    String orderId,
    List<Map<String, dynamic>> items, {
    String? addRequestId,
  }) async {
    final result = await FirebaseService.addItemsToPendingOrder(
      orderId,
      items,
      addRequestId: resolveAddRequestId(addRequestId),
    );
    return {'success': true, 'data': result};
  }

  // Chatbot API Methods

  static Future<Map<String, dynamic>> sendChatMessage({
    required String message,
    List<Map<String, dynamic>>? history,
    String? context,
  }) async {
    // OPTIMIZATION: token refresh and the eatery lookup run concurrently.
    final results = await Future.wait<Object?>([
      _getAuthToken(),
      FirebaseService.getCurrentEateryId(),
    ]);
    final token = results[0] as String?;
    final eateryId = results[1] as String?;
    final Map<String, String> headers = {
      'Content-Type': 'application/json',
    };
    if (token != null) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (eateryId != null) {
      headers['x-eatery-id'] = eateryId;
    }

    late http.Response response;
    try {
      response = await http.post(
        Uri.parse('$_baseUrl/chatbot/chat'),
        headers: headers,
        body: jsonEncode({
          'message': message,
          'history': history ?? [],
          if (eateryId != null) 'eateryId': eateryId,
          if (context != null) 'context': context,
        }),
      );
    } on http.ClientException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    } on SocketException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    }

    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) payload = decoded;
    } catch (_) {
      // Keep a typed error even when the server or proxy returns non-JSON text.
    }

    if (response.statusCode == 200) {
      if (payload['response'] is! String ||
          (payload['response'] as String).trim().isEmpty) {
        throw const ChatApiException(
          code: 'empty_response',
          message: 'Sage returned an empty response.',
          statusCode: 502,
        );
      }
      return payload;
    }

    throw ChatApiException(
      code: (payload['code'] ?? payload['error'] ?? 'server_error').toString(),
      message: (payload['message'] ??
              payload['error'] ??
              'The Sage service returned an unexpected error.')
          .toString(),
      statusCode: response.statusCode,
    );
  }

  /// Streams Sage's reply token-by-token from `POST /chatbot/chat/stream`.
  ///
  /// Emits plain text deltas as they arrive so the UI can render progressively.
  /// Throws [ChatApiException] on transport or server errors.
  static Stream<String> sendChatMessageStream({
    required String message,
    List<Map<String, dynamic>>? history,
    String? context,
    void Function(Map<String, dynamic> health)? onHealth,
  }) async* {
    final results = await Future.wait<Object?>([
      _getAuthToken(),
      FirebaseService.getCurrentEateryId(),
    ]);
    final token = results[0] as String?;
    final eateryId = results[1] as String?;
    final Map<String, String> headers = {'Content-Type': 'application/json'};
    if (token != null) headers['Authorization'] = 'Bearer $token';
    if (eateryId != null) headers['x-eatery-id'] = eateryId;

    final request = http.Request(
      'POST',
      Uri.parse('$_baseUrl/chatbot/chat/stream'),
    );
    request.headers.addAll(headers);
    request.body = jsonEncode({
      'message': message,
      'history': history ?? [],
      if (eateryId != null) 'eateryId': eateryId,
      if (context != null) 'context': context,
    });

    http.StreamedResponse streamed;
    try {
      streamed = await _client.send(request);
    } on http.ClientException catch (error) {
      throw ChatApiException(
          code: 'network_unavailable', message: error.message);
    } on SocketException catch (error) {
      throw ChatApiException(
          code: 'network_unavailable', message: error.message);
    }

    if (streamed.statusCode != 200) {
      // Drain the body so the error message survives, then throw.
      final body = await streamed.stream.bytesToString();
      Map<String, dynamic> payload = {};
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map<String, dynamic>) payload = decoded;
      } catch (_) {}
      throw ChatApiException(
        code:
            (payload['code'] ?? payload['error'] ?? 'server_error').toString(),
        message: (payload['message'] ??
                payload['error'] ??
                'The Sage service returned an unexpected error.')
            .toString(),
        statusCode: streamed.statusCode,
      );
    }

    // Parse the SSE stream: events are `data: {json}\n\n`. Buffer partial
    // lines across chunk boundaries.
    var buffer = '';
    await for (final chunk in streamed.stream.transform(utf8.decoder)) {
      buffer += chunk;
      final lines = buffer.split('\n');
      buffer = lines.removeLast();
      for (final line in lines) {
        final trimmed = line.trim();
        if (!trimmed.startsWith('data:')) continue;
        final raw = trimmed.substring(5).trim();
        if (raw.isEmpty) continue;
        Map<String, dynamic> event;
        try {
          final decoded = jsonDecode(raw);
          if (decoded is! Map<String, dynamic>) continue;
          event = decoded;
        } catch (_) {
          continue;
        }
        final health = event['health'];
        if (health is Map<String, dynamic>) {
          onHealth?.call(health);
        }
        switch (event['type']) {
          case 'token':
            final text = event['text'];
            if (text is String && text.isNotEmpty) yield text;
            break;
          case 'error':
            throw ChatApiException(
              code: (event['error'] ?? 'server_error').toString(),
              message:
                  (event['message'] ?? 'Sage could not complete the request.')
                      .toString(),
            );
          case 'done':
            return;
        }
      }
    }
  }

  static Future<Map<String, dynamic>> getChatbotStatus() async {
    final results = await Future.wait<Object?>([
      _getAuthToken(),
      FirebaseService.getCurrentEateryId(),
    ]);
    final token = results[0] as String?;
    final eateryId = results[1] as String?;
    final Map<String, String> headers = {};
    if (token != null) headers['Authorization'] = 'Bearer $token';
    if (eateryId != null) headers['x-eatery-id'] = eateryId;

    late http.Response response;
    try {
      response = await http.get(
        Uri.parse('$_baseUrl/chatbot/status'),
        headers: headers,
      );
    } on http.ClientException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    } on SocketException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    }

    // Any JSON payload is useful: the backend reports online:false with a
    // Gemini reason code (gemini_invalid_key, gemini_quota, ...) on 503, which
    // is a *different* cause than the backend being unreachable.
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {
      // Non-JSON body — handled below as a typed error.
    }

    throw ChatApiException(
      code: 'status_unavailable',
      message: 'Backend status endpoint returned HTTP ${response.statusCode}.',
      statusCode: response.statusCode,
    );
  }

  static Future<Map<String, dynamic>> getAIInsights() async {
    final results = await Future.wait<Object?>([
      _getAuthToken(),
      FirebaseService.getCurrentEateryId(),
    ]);
    final token = results[0] as String?;
    final eateryId = results[1] as String?;
    final Map<String, String> headers = {};
    if (token != null) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (eateryId != null) {
      headers['x-eatery-id'] = eateryId;
    }

    late http.Response response;
    try {
      response = await http.get(
        Uri.parse('$_baseUrl/chatbot/insights'),
        headers: headers,
      );
    } on http.ClientException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    } on SocketException catch (error) {
      throw ChatApiException(
        code: 'network_unavailable',
        message: error.message,
      );
    }

    if (response.statusCode == 200) {
      return jsonDecode(response.body);
    }

    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) payload = decoded;
    } catch (_) {
      // Keep a typed error even when the body is not JSON.
    }

    throw ChatApiException(
      code: (payload['error'] ?? payload['code'] ?? 'server_error').toString(),
      message: (payload['message'] ??
              'The insights service returned an unexpected error.')
          .toString(),
      statusCode: response.statusCode,
    );
  }

  static const String defaultPrinterApiBaseUrl = String.fromEnvironment(
    'SMARTEAT_PRINTER_API_BASE_URL',
    defaultValue: 'http://192.168.1.37:3000/api',
  );

  static String normalizePrinterApiBaseUrl(String? value) {
    var url = (value ?? '').trim();
    if (url.isEmpty) url = defaultPrinterApiBaseUrl;
    while (url.endsWith('/')) {
      url = url.substring(0, url.length - 1);
    }
    if (!url.endsWith('/api')) url = '$url/api';
    return url;
  }

  static Future<Map<String, String>> _printerHeaders() async {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    final token = await _getAuthToken();
    if (token != null && token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  static Future<Map<String, dynamic>> printReceipt(
    Map<String, dynamic> receipt, {
    String? baseUrl,
    bool force = false,
    String? requestId,
  }) async {
    final url = '${normalizePrinterApiBaseUrl(baseUrl)}/print';
    final headers = await _printerHeaders();
    if (requestId != null && requestId.trim().isNotEmpty) {
      headers['x-idempotency-key'] = requestId.trim();
    }
    final payload = Map<String, dynamic>.from(receipt);
    if (force) payload['force'] = true;
    try {
      final response = await _client
          .post(Uri.parse(url), headers: headers, body: jsonEncode(payload))
          .timeout(const Duration(seconds: 25));
      dynamic decoded;
      try {
        decoded = jsonDecode(response.body);
      } catch (_) {
        decoded = null;
      }
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
      }
      final error =
          decoded is Map ? (decoded['error'] ?? decoded['message']) : null;
      throw Exception(
        (error ?? '').toString().trim().isNotEmpty
            ? error.toString()
            : 'Receipt printing failed (HTTP ${response.statusCode})',
      );
    } on SocketException {
      throw Exception(
        'USB receipt printer backend is unreachable at $url. Check the laptop, backend server, and Wi-Fi connection.',
      );
    } on http.ClientException catch (error) {
      throw Exception(
          'Could not reach the receipt printer backend: ${error.message}');
    }
  }

  static Future<Map<String, dynamic>> getPrinterStatus({
    String? baseUrl,
    String? printerName,
  }) async {
    final requestedPrinter = printerName?.trim() ?? '';
    final query = requestedPrinter.isEmpty
        ? ''
        : '?printerName=${Uri.encodeQueryComponent(requestedPrinter)}';
    final url = '${normalizePrinterApiBaseUrl(baseUrl)}/print/status$query';
    try {
      final response = await _client
          .get(Uri.parse(url), headers: await _printerHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) return decoded;
      }
      return <String, dynamic>{
        'available': false,
        'reason':
            'Receipt printer backend returned HTTP ${response.statusCode}.',
      };
    } catch (_) {
      return <String, dynamic>{
        'available': false,
        'reason':
            'USB receipt printer backend is unreachable. Check the laptop backend and Wi-Fi connection.',
      };
    }
  }
}
