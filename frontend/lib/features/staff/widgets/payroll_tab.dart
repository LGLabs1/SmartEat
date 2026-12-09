part of 'package:smarteat/screens/staff_management_screen.dart';

enum _PayrollView { unpaid, history }

class _PayrollTab extends StatefulWidget {
  const _PayrollTab({
    required this.eateryId,
    required this.usersByUid,
    required this.onRecordPayout,
    required this.onSaveRates,
  });

  final String eateryId;
  final Map<String, Map<String, dynamic>> usersByUid;
  final Future<void> Function(
    String uid,
    String userLabel,
    double amount,
    double dailyRate,
    List<String> paidDates,
    String periodStart,
    String periodEnd,
  ) onRecordPayout;
  final Future<void> Function(
    String uid,
    String userLabel,
    double dailyRate,
  ) onSaveRates;

  @override
  State<_PayrollTab> createState() => _PayrollTabState();
}

class _PayrollTabState extends State<_PayrollTab> {
  Stream<QuerySnapshot<Map<String, dynamic>>>? _profilesStream;
  String _profilesStreamKey = '';
  Stream<QuerySnapshot<Map<String, dynamic>>>? _attendanceStream;
  String _attendanceStreamKey = '';
  Stream<QuerySnapshot<Map<String, dynamic>>>? _payoutsStream;
  String _payoutsStreamKey = '';

  _PayrollView _view = _PayrollView.unpaid;
  String _historyStaffUid = 'all';
  String _historyMonth = 'all';

  Stream<QuerySnapshot<Map<String, dynamic>>> _profilesFor(String eateryId) {
    if (_profilesStream == null || _profilesStreamKey != eateryId) {
      _profilesStreamKey = eateryId;
      _profilesStream = StaffService.staffProfilesStream(eateryId);
    }
    return _profilesStream!;
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _attendanceFor(
    String eateryId,
    String startKey,
    String endKey,
  ) {
    final key = '$eateryId|$startKey|$endKey';
    if (_attendanceStream == null || _attendanceStreamKey != key) {
      _attendanceStreamKey = key;
      _attendanceStream = StaffService.attendanceStream(
        eateryId,
        startKey: startKey,
        endKey: endKey,
      );
    }
    return _attendanceStream!;
  }

  Stream<QuerySnapshot<Map<String, dynamic>>> _payoutsFor(String eateryId) {
    if (_payoutsStream == null || _payoutsStreamKey != eateryId) {
      _payoutsStreamKey = eateryId;
      _payoutsStream = StaffService.allPayrollPayoutsStream(eateryId);
    }
    return _payoutsStream!;
  }

  String _fmtDate(DateTime d) => attendanceYmd(d);

  String _fmtMoney(double v) => '₱${v.toStringAsFixed(2)}';

  String _displayName(Map<String, dynamic> data, String uid) =>
      staffDisplayName(data, uid);

  DateTime? _asDate(dynamic value) {
    if (value is Timestamp) return value.toDate();
    if (value is DateTime) return value;
    if (value is String) return DateTime.tryParse(value.trim());
    return null;
  }

  DateTime? _dateKeyToDate(dynamic value) {
    final raw = (value ?? '').toString().trim();
    if (raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  DateTime? _paidThrough(Map<String, dynamic> payout) {
    final periodEnd = _dateKeyToDate(payout['periodEnd']);
    if (periodEnd != null) return attendanceDateOnly(periodEnd);
    final weekStart = _dateKeyToDate(payout['weekStart']);
    if (weekStart != null) {
      return attendanceDateOnly(weekStart).add(const Duration(days: 6));
    }
    final paidAt = _asDate(payout['paidAt'] ?? payout['createdAt']);
    return paidAt == null ? null : attendanceDateOnly(paidAt);
  }

  bool _isPayout(Map<String, dynamic> payout) {
    final type = (payout['type'] ?? 'weekly').toString().trim().toLowerCase();
    return type != 'advance';
  }

  Map<String, List<Map<String, dynamic>>> _payoutsByUid(
    QuerySnapshot<Map<String, dynamic>>? snapshot,
  ) {
    final result = <String, List<Map<String, dynamic>>>{};
    for (final doc in snapshot?.docs ?? const []) {
      final payout = <String, dynamic>{'id': doc.id, ...doc.data()};
      if (!_isPayout(payout)) continue;
      final uid = (payout['uid'] ?? '').toString().trim();
      if (uid.isEmpty) continue;
      (result[uid] ??= []).add(payout);
    }
    return result;
  }

  DateTime? _lastPaidThrough(List<Map<String, dynamic>> payouts) {
    DateTime? latest;
    for (final payout in payouts) {
      final paid = _paidThrough(payout);
      if (paid == null) continue;
      if (latest == null || paid.isAfter(latest)) latest = paid;
    }
    return latest;
  }

  Future<void> _editRates(
    BuildContext context,
    String uid,
    String label,
    double dailyRate,
  ) async {
    final dailyController = TextEditingController(
      text: dailyRate > 0 ? dailyRate.toStringAsFixed(2) : '',
    );
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Daily rate: $label'),
        content: TextField(
          controller: dailyController,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(
            labelText: 'Daily rate (₱)',
            prefixIcon: Icon(Icons.attach_money),
            helperText: 'Paid per full-day shift.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    final nextDaily = _StaffManagementScreenState._asDouble(
      dailyController.text,
      fallback: dailyRate,
    );
    dailyController.dispose();
    if (saved != true || nextDaily < 0) return;
    await widget.onSaveRates(uid, label, nextDaily);
  }

  List<Map<String, dynamic>> _unpaidRows({
    required QuerySnapshot<Map<String, dynamic>>? attendanceSnap,
    required Map<String, List<Map<String, dynamic>>> payoutsByUid,
    required Map<String, Map<String, dynamic>> profilesByUid,
  }) {
    final today = attendanceDateOnly(DateTime.now());
    final windowStart = today.subtract(const Duration(days: 90));
    final recordsByUid = <String, List<Map<String, dynamic>>>{};
    for (final doc in attendanceSnap?.docs ?? const []) {
      final record = <String, dynamic>{'id': doc.id, ...doc.data()};
      final uid = (record['uid'] ?? '').toString().trim();
      final date = _dateKeyToDate(record['date']);
      if (uid.isEmpty || date == null) continue;
      (recordsByUid[uid] ??= []).add(record);
    }

    final uids = widget.usersByUid.entries
        .where((e) => !isAdminUser(e.value))
        .map((e) => e.key)
        .toList()
      ..sort();

    return uids.map((uid) {
      final profile = profilesByUid[uid] ?? const <String, dynamic>{};
      final userData = widget.usersByUid[uid] ?? const <String, dynamic>{};
      final label = _displayName(userData, uid);
      final rawRate = profile['dailyRate'];
      final rate = rawRate is num ? rawRate.toDouble() : 0.0;
      final payouts = payoutsByUid[uid] ?? const <Map<String, dynamic>>[];
      final paidThrough = _lastPaidThrough(payouts);

      final createdAt = _asDate(profile['createdAt']);
      var cutoff = paidThrough;
      if (cutoff == null) {
        final profileStart =
            createdAt == null ? windowStart : attendanceDateOnly(createdAt);
        cutoff = profileStart.isAfter(windowStart) ? profileStart : windowStart;
      }

      final paidDates = <String>[];
      final records = [...(recordsByUid[uid] ?? const <Map<String, dynamic>>[])]
        ..sort((a, b) => (a['date'] ?? '').toString().compareTo(
              (b['date'] ?? '').toString(),
            ));
      for (final record in records) {
        final date = _dateKeyToDate(record['date']);
        if (date == null) continue;
        final day = attendanceDateOnly(date);
        if (day.isAfter(today) || !day.isAfter(cutoff)) continue;
        if (attendancePayrollWorkUnit(record) < 1.0) continue;
        if (attendanceIsOpen(record)) continue;
        paidDates.add(_fmtDate(day));
      }

      final gross = rate * paidDates.length;
      return {
        'uid': uid,
        'label': label,
        'days': paidDates.length,
        'rate': rate,
        'gross': gross,
        'paidDates': paidDates,
        'lastPaid': paidThrough,
        'fullDayHours': profile['fullDayHours'],
      };
    }).toList();
  }

  Widget _buildUnpaidView(
    QuerySnapshot<Map<String, dynamic>>? attendanceSnap,
    Map<String, List<Map<String, dynamic>>> payoutsByUid,
    Map<String, Map<String, dynamic>> profilesByUid,
  ) {
    final rows = _unpaidRows(
      attendanceSnap: attendanceSnap,
      payoutsByUid: payoutsByUid,
      profilesByUid: profilesByUid,
    );
    final grandTotal = rows.fold<double>(
      0,
      (total, row) => total + (row['gross'] as double),
    );

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          elevation: 0,
          color: AppTheme.sagePanel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Unpaid full days',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  _fmtMoney(grandTotal),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        ...rows.map((row) {
          final uid = row['uid'] as String;
          final label = row['label'] as String;
          final days = row['days'] as int;
          final rate = row['rate'] as double;
          final gross = row['gross'] as double;
          final paidDates = row['paidDates'] as List<String>;
          final lastPaid = row['lastPaid'] as DateTime?;
          final fullDayHours = row['fullDayHours'];

          return Card(
            elevation: 0,
            color: AppTheme.sagePanel,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final editRateAction = IconButton(
                    key: Key('payroll-edit-rates-$uid'),
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    tooltip: 'Edit daily rate',
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _editRates(context, uid, label, rate),
                  );
                  final markPaidAction = FilledButton.tonal(
                    key: Key('payroll-mark-paid-$uid'),
                    onPressed: days == 0 || gross <= 0
                        ? null
                        : () => widget.onRecordPayout(
                              uid,
                              label,
                              gross,
                              rate,
                              paidDates,
                              paidDates.first,
                              paidDates.last,
                            ),
                    child: Text(days == 0 ? 'Paid up' : 'Mark paid'),
                  );
                  final details = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '$days unpaid ${days == 1 ? 'day' : 'days'} · '
                        '${_fmtMoney(rate)}/day',
                        key: Key('payroll-unpaid-days-$uid'),
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.8),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        lastPaid == null
                            ? 'No previous payout'
                            : 'Last paid through ${_fmtDate(lastPaid)}',
                      ),
                      Text(
                        fullDayHours is num
                            ? 'Full-time target: ${fullDayHours}h/day'
                            : 'Full-time target: global setting',
                      ),
                      Text('Unpaid: ${_fmtMoney(gross)}'),
                    ],
                  );
                  final name = Text(
                    label,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  );

                  if (constraints.maxWidth < 520) {
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: name),
                            editRateAction,
                          ],
                        ),
                        details,
                        Align(
                          alignment: Alignment.centerRight,
                          child: markPaidAction,
                        ),
                      ],
                    );
                  }

                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(child: name),
                                editRateAction,
                              ],
                            ),
                            details,
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      markPaidAction,
                    ],
                  );
                },
              ),
            ),
          );
        }),
      ],
    );
  }

  String _historyMonthKey(Map<String, dynamic> payout) {
    final date = _asDate(payout['paidAt'] ?? payout['createdAt']);
    if (date == null) return '';
    return '${date.year}-${date.month.toString().padLeft(2, '0')}';
  }

  Widget _buildHistoryView(
    QuerySnapshot<Map<String, dynamic>>? payoutSnap,
    Map<String, Map<String, dynamic>> profilesByUid,
  ) {
    final payouts = <Map<String, dynamic>>[];
    for (final doc in payoutSnap?.docs ?? const []) {
      final payout = <String, dynamic>{'id': doc.id, ...doc.data()};
      if (!_isPayout(payout)) continue;
      payouts.add(payout);
    }
    payouts.sort((a, b) {
      final aDate = _asDate(a['paidAt'] ?? a['createdAt']);
      final bDate = _asDate(b['paidAt'] ?? b['createdAt']);
      if (aDate == null && bDate == null) return 0;
      if (aDate == null) return 1;
      if (bDate == null) return -1;
      return bDate.compareTo(aDate);
    });

    final staffOptions = <String, String>{};
    for (final entry in widget.usersByUid.entries) {
      if (isAdminUser(entry.value)) continue;
      staffOptions[entry.key] = _displayName(entry.value, entry.key);
    }
    for (final payout in payouts) {
      final uid = (payout['uid'] ?? '').toString().trim();
      if (uid.isEmpty || staffOptions.containsKey(uid)) continue;
      staffOptions[uid] =
          (payout['staffName'] ?? payout['staffUid'] ?? uid).toString();
    }

    final months = <String>{};
    for (final payout in payouts) {
      final month = _historyMonthKey(payout);
      if (month.isNotEmpty) months.add(month);
    }
    final monthOptions = months.toList()..sort((a, b) => b.compareTo(a));

    final filtered = payouts.where((payout) {
      final uid = (payout['uid'] ?? '').toString().trim();
      if (_historyStaffUid != 'all' && uid != _historyStaffUid) return false;
      if (_historyMonth != 'all' && _historyMonthKey(payout) != _historyMonth) {
        return false;
      }
      return true;
    }).toList();

    final total = filtered.fold<double>(
      0,
      (sum, payout) =>
          sum +
          ((payout['amount'] is num)
              ? (payout['amount'] as num).toDouble()
              : 0.0),
    );

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Card(
          elevation: 0,
          color: AppTheme.sagePanel,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
          ),
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Payout history total',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.7),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                Text(
                  _fmtMoney(total),
                  style: const TextStyle(
                    fontWeight: FontWeight.w900,
                    fontSize: 16,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            DropdownButton<String>(
              value: _historyStaffUid,
              items: [
                const DropdownMenuItem(
                  value: 'all',
                  child: Text('All staff'),
                ),
                for (final entry in staffOptions.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(entry.value),
                  ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _historyStaffUid = value);
              },
            ),
            DropdownButton<String>(
              value: _historyMonth,
              items: [
                const DropdownMenuItem(
                  value: 'all',
                  child: Text('All months'),
                ),
                for (final month in monthOptions)
                  DropdownMenuItem(value: month, child: Text(month)),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _historyMonth = value);
              },
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (filtered.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: Text('No payouts match this filter.')),
          )
        else
          ...filtered.map((payout) {
            final uid = (payout['uid'] ?? '').toString().trim();
            final profile = profilesByUid[uid] ?? const <String, dynamic>{};
            final userData =
                widget.usersByUid[uid] ?? const <String, dynamic>{};
            final label = (payout['staffName'] ??
                    (widget.usersByUid.containsKey(uid)
                        ? _displayName(userData, uid)
                        : profile['name'] ?? uid))
                .toString();
            final amount = (payout['amount'] is num)
                ? (payout['amount'] as num).toDouble()
                : 0.0;
            final days = payout['daysPaid'] is num
                ? (payout['daysPaid'] as num).toInt()
                : null;
            final periodStart =
                (payout['periodStart'] ?? payout['weekStart'] ?? '')
                    .toString()
                    .trim();
            final periodEnd = (payout['periodEnd'] ?? '').toString().trim();
            final paidBy = (payout['paidByName'] ?? '').toString().trim();
            final paidAt = _asDate(payout['paidAt'] ?? payout['createdAt']);
            final type = (payout['type'] ?? 'weekly').toString().toLowerCase();
            final typeLabel =
                type == 'daily' ? 'Daily payout' : 'Weekly payout';
            final periodLabel = days != null
                ? '$days ${days == 1 ? 'day' : 'days'}'
                    '${periodStart.isEmpty ? '' : ' · $periodStart'}'
                    '${periodEnd.isEmpty || periodEnd == periodStart ? '' : ' to $periodEnd'}'
                : periodStart.isEmpty
                    ? 'Unknown period'
                    : 'Week of $periodStart';

            return Card(
              key: Key('payroll-history-${payout['id']}'),
              elevation: 0,
              color: AppTheme.sagePanel,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.1)),
              ),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$label · $typeLabel',
                            style: const TextStyle(fontWeight: FontWeight.w700),
                          ),
                          Text(periodLabel),
                          Text(
                            [
                              if (paidBy.isNotEmpty) 'by $paidBy',
                              if (paidAt != null) _fmtDate(paidAt),
                            ].join(' · '),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _fmtMoney(amount),
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        color: AppTheme.sageSuccess,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final today = attendanceDateOnly(DateTime.now());
    final windowStart = today.subtract(const Duration(days: 90));
    final startKey = _fmtDate(windowStart);
    final endKey = _fmtDate(today);

    final profilesStream = _profilesFor(widget.eateryId);
    final payoutsStream = _payoutsFor(widget.eateryId);
    final attendanceStream = _attendanceFor(widget.eateryId, startKey, endKey);

    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: profilesStream,
      builder: (context, profSnap) {
        final profilesByUid = <String, Map<String, dynamic>>{};
        if (profSnap.hasData) {
          for (final doc in profSnap.data!.docs) {
            final profile = doc.data();
            final uid = (profile['uid'] ?? doc.id).toString().trim();
            if (uid.isEmpty) continue;
            profilesByUid[uid] = profile;
          }
        }

        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: payoutsStream,
          builder: (context, paySnap) {
            if (paySnap.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text('Failed to load payouts: ${paySnap.error}'),
                ),
              );
            }
            final payoutsByUid = _payoutsByUid(paySnap.data);

            final header = Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: const Text('Unpaid'),
                    selected: _view == _PayrollView.unpaid,
                    onSelected: (_) =>
                        setState(() => _view = _PayrollView.unpaid),
                  ),
                  ChoiceChip(
                    label: const Text('History'),
                    selected: _view == _PayrollView.history,
                    onSelected: (_) =>
                        setState(() => _view = _PayrollView.history),
                  ),
                ],
              ),
            );

            if (_view == _PayrollView.history) {
              return Column(
                children: [
                  header,
                  Expanded(
                    child: _buildHistoryView(paySnap.data, profilesByUid),
                  ),
                ],
              );
            }

            return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: attendanceStream,
              builder: (context, attSnap) {
                if (attSnap.hasError) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Text(
                        'Failed to load attendance: ${attSnap.error}',
                      ),
                    ),
                  );
                }
                return Column(
                  children: [
                    header,
                    Expanded(
                      child: _buildUnpaidView(
                        attSnap.data,
                        payoutsByUid,
                        profilesByUid,
                      ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
