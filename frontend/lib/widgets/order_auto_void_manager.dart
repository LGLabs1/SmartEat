import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

import '../services/firebase_service.dart';
import '../services/pos_settings_service.dart';
import '../utils/error_messages.dart';
import '../utils/order_auto_void.dart';

class OrderAutoVoidManager extends StatefulWidget {
  const OrderAutoVoidManager({super.key});

  @override
  State<OrderAutoVoidManager> createState() => _OrderAutoVoidManagerState();
}

class _AutoVoidTimerEntry {
  const _AutoVoidTimerEntry(this.deadline, this.timer);

  final DateTime deadline;
  final Timer timer;
}

class _OrderAutoVoidManagerState extends State<OrderAutoVoidManager> {
  StreamSubscription<List<Map<String, dynamic>>>? _ordersSubscription;
  StreamSubscription<PosSettings>? _settingsSubscription;
  final Map<String, _AutoVoidTimerEntry> _timers = {};
  final Set<String> _reportedOrderErrors = {};
  List<Map<String, dynamic>> _activeOrders = const [];
  PosSettings _settings = const PosSettings();
  bool _loadingSettings = true;

  @override
  void initState() {
    super.initState();
    _ordersSubscription = FirebaseService.getActiveOrdersStream().listen(
      (orders) {
        if (!mounted) return;
        _activeOrders = orders;
        _syncTimers();
      },
      onError: (Object error) {
        if (mounted) {
          ErrorMessageHelper.showSnackBar(
            context,
            error,
            operationContext: 'order',
          );
        }
      },
    );
    _settingsSubscription = PosSettingsService.watch().listen(
      (settings) {
        if (!mounted) return;
        _settings = settings;
        _loadingSettings = false;
        _syncTimers();
      },
      onError: (Object error) {
        if (!mounted) return;
        _loadingSettings = false;
        ErrorMessageHelper.showSnackBar(
          context,
          error,
          operationContext: 'settings',
        );
        _syncTimers();
      },
    );
  }

  @override
  void dispose() {
    _ordersSubscription?.cancel();
    _settingsSubscription?.cancel();
    for (final entry in _timers.values) {
      entry.timer.cancel();
    }
    super.dispose();
  }

  void _syncTimers() {
    if (!mounted || _loadingSettings) return;

    final deadlines = <String, DateTime>{};
    for (final order in _activeOrders) {
      final orderId = (order['id'] ?? '').toString().trim();
      if (orderId.isEmpty ||
          !FirebaseService.isActiveOrderStatus(
            (order['status'] ?? '').toString(),
          )) {
        continue;
      }
      final deadline = OrderAutoVoidPolicy.deadline(
        _createdAt(order),
        _settings.orderAutoVoidAfterHours,
      );
      if (deadline != null) deadlines[orderId] = deadline;
    }

    for (final entry in _timers.entries.toList()) {
      if (deadlines[entry.key] != entry.value.deadline) {
        entry.value.timer.cancel();
        _timers.remove(entry.key);
      }
    }

    _reportedOrderErrors
        .removeWhere((orderId) => !deadlines.containsKey(orderId));
    for (final entry in deadlines.entries) {
      if (!_timers.containsKey(entry.key)) {
        _scheduleTimer(entry.key, entry.value);
      }
    }
  }

  void _scheduleTimer(String orderId, DateTime deadline, {bool retry = false}) {
    final delay = retry
        ? const Duration(seconds: 30)
        : deadline.difference(DateTime.now());
    final timer = Timer(
      delay.isNegative ? Duration.zero : delay,
      () => unawaited(_voidAtDeadline(orderId, deadline)),
    );
    _timers[orderId] = _AutoVoidTimerEntry(deadline, timer);
  }

  Future<void> _voidAtDeadline(String orderId, DateTime deadline) async {
    final timer = _timers[orderId];
    if (timer == null || timer.deadline != deadline) return;
    _timers.remove(orderId);
    if (!mounted) return;

    final order = _activeOrders.firstWhere(
      (candidate) => (candidate['id'] ?? '').toString().trim() == orderId,
      orElse: () => const <String, dynamic>{},
    );
    if (order.isEmpty) return;
    if (_loadingSettings) {
      _scheduleTimer(orderId, deadline, retry: true);
      return;
    }
    if (!OrderAutoVoidPolicy.isExpired(
      createdAt: _createdAt(order),
      afterHours: _settings.orderAutoVoidAfterHours,
    )) {
      _syncTimers();
      return;
    }

    try {
      final result = await FirebaseService.voidOrder(
        orderId,
        reason:
            'Automatically voided after ${_settings.orderAutoVoidAfterHours} hours.',
        autoVoidAfterHours: _settings.orderAutoVoidAfterHours,
      );
      if (!mounted) return;
      if (result == null) {
        _scheduleTimer(orderId, deadline, retry: true);
      } else {
        _reportedOrderErrors.remove(orderId);
      }
    } catch (error) {
      if (!mounted) return;
      if (_reportedOrderErrors.add(orderId)) {
        ErrorMessageHelper.showSnackBar(
          context,
          error,
          operationContext: 'order',
        );
      }
      _scheduleTimer(orderId, deadline, retry: true);
    }
  }

  static DateTime? _createdAt(Map<String, dynamic> order) {
    final value = order['createdAt'];
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    return DateTime.tryParse(value?.toString() ?? '');
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
