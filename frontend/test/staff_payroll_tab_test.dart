import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/features/staff/presentation/screens/my_payroll_screen.dart';

File _source(String relativePath) {
  final file = File(relativePath);
  if (file.existsSync()) return file;
  return File('frontend/$relativePath');
}

String _readSource(String relativePath) =>
    _source(relativePath).readAsStringSync().replaceAll('\r\n', '\n');

void main() {
  test('payroll screen supports standalone and embedded modes', () {
    const standalone = MyPayrollScreen();
    const embedded = MyPayrollScreen(showAppBar: false);

    expect(standalone.showAppBar, isTrue);
    expect(embedded.showAppBar, isFalse);

    final source = _readSource(
      'lib/features/staff/presentation/screens/my_payroll_screen.dart',
    );

    expect(source, contains('if (!widget.showAppBar) return content;'));
    expect(source, contains('showBackButton: true'));
    expect(source, contains('FeatureTabHeader('));
    expect(source, contains('SectionCard('));
    expect(source, contains('StaffService.myPayoutsStream'));
    expect(source, contains('staffPayoutSummary(payouts)'));
    expect(source, isNot(contains('Advances')));
    expect(source, isNot(contains("type == 'advance'")));
  });

  test('payroll tab records daily payouts with history filters', () {
    final tab = _readSource('lib/features/staff/widgets/payroll_tab.dart');
    final service = _readSource('lib/features/staff/data/staff_service.dart');
    final management = _readSource('lib/screens/staff_management_screen.dart');

    expect(tab, isNot(contains('Advance')));
    expect(tab, isNot(contains('computeNetPay')));
    expect(tab, contains("type != 'advance'"));
    expect(tab, contains('Unpaid full days'));
    expect(tab, contains('History'));
    expect(tab, contains('payroll-history-'));
    expect(service, contains("'type': 'daily'"));
    expect(service, contains('recordDailyPayout'));
    expect(management, contains('recordDailyPayout'));
    expect(management, isNot(contains('Record advance')));
  });

  test('dashboard mounts payroll as the fourth staff tab', () {
    final source = _readSource('lib/screens/dashboard_screen.dart');

    expect(source, contains('static const int _staffTabCount = 4'));
    expect(source, contains('static const int _staffPayrollTab = 3'));
    expect(
      source,
      matches(RegExp(r'_staffPayrollTab,\s*\(k\) => MyPayrollScreen\(')),
    );
    expect(
      source,
      matches(RegExp(r"label: 'My payroll',\s*index: _staffPayrollTab")),
    );
    expect(source, isNot(contains('builder: (_) => const MyPayrollScreen()')));
    expect(
      source,
      contains("case _staffPayrollTab:\n        return 'My payroll';"),
    );
    expect(
      source,
      contains("case _staffPayrollTab:\n        return 'payroll';"),
    );
    expect(source,
        contains("case 'payroll':\n          return _staffPayrollTab;"));
  });

  test('role shell keeps staff destinations and avoids stale tab widgets', () {
    final source = _readSource('lib/screens/dashboard_screen.dart');

    expect(source, contains("label: 'POS',"));
    expect(source, contains("label: 'Orders',"));
    expect(source, contains("label: 'Menu',"));
    expect(source, isNot(contains("label: 'Staff meal',")));
    expect(source, contains("label: 'My payroll',"));
    expect(source, isNot(contains('_tabWidgetCache')));
    expect(source, contains('isAdminUser(profile)'));
    expect(source, contains('isApprovedUser(profile)'));
    expect(source, contains("'Switch to Staff View'"));
  });

  test('missing staff profile can be repaired from the dashboard', () {
    final source = _readSource('lib/screens/dashboard_screen.dart');

    expect(source, contains('bool _profileSetupRequired'));
    expect(source, contains('FirebaseService.getUserProfile(uid)'));
    expect(source, contains('_completeMissingProfile'));
    expect(source, contains("'role': 'staff'"));
    expect(source, contains("'isAdmin': false"));
    expect(source, contains("'approved': false"));
    expect(source, contains("'eateryId': eateryId"));
    expect(source, contains('Finish your account setup'));
    expect(source, contains('Complete setup'));
  });

  test('staff removal clears membership and approval clears removal metadata',
      () {
    final removalSource =
        _readSource('lib/screens/staff_management_screen.dart');
    final serviceSource =
        _readSource('lib/features/staff/data/staff_service.dart');
    final rules = _readSource('../firestore.rules');

    expect(removalSource, contains("'eateryId': ''"));
    expect(removalSource, contains("'eateryName': ''"));
    expect(removalSource, contains("'removalMessage': message"));
    expect(removalSource, contains('rejoin later with the eatery code'));
    expect(removalSource, isNot(contains('STAFF_REMOVAL_DEBUG')));
    expect(removalSource, isNot(contains('Removal diagnostic:')));
    expect(removalSource, contains('bool suppressErrors'));
    expect(
      RegExp(r'_clearInlineError\(\);\s*try \{').hasMatch(removalSource),
      isTrue,
    );
    expect(removalSource, contains('suppressErrors: true'));
    expect(removalSource, contains('_showInlineError(e)'));
    expect(removalSource,
        contains('final authProvider = context.read<AuthProvider>();'));
    expect(removalSource, contains('authProvider: authProvider'));
    expect(removalSource, contains('final screenContext = context;'));
    expect(removalSource, contains('Navigator.of(dialogContext).pop();'));
    expect(removalSource,
        contains('await _removeStaff(\n                    screenContext'));
    expect(serviceSource, contains("'removalMessage': ''"));
    expect(serviceSource, contains("'removedByUid': null"));
    expect(rules, contains("'removedFromEateryName'"));
  });

  test('sidebar never flashes the email while the profile loads', () {
    final source = _readSource('lib/screens/dashboard_screen.dart');

    expect(source, contains('staffDisplayName(profile, uid)'));
    expect(source, contains('final authDisplayName'));
    expect(source, contains('final sidebarName'));
    expect(source, contains('_displayName.trim().isNotEmpty'));
    expect(
      source,
      contains("authDisplayName.isNotEmpty ? authDisplayName : 'Account'"),
    );
    expect(source, isNot(contains("email.isNotEmpty ? email : 'Account'")));
  });
}
