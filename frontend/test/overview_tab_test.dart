import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smarteat/features/finance/data/finance_format.dart';
import 'package:smarteat/features/finance/data/report_period.dart';
import 'package:smarteat/features/finance/presentation/widgets/overview_tab.dart';

void main() {
  testWidgets('overview exposes the shared period navigator', (tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final selection = ReportPeriodSelection(month: ReportPeriod.month(DateTime.now()));
    final changes = <ReportPeriodSelection>[];

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: FinanceOverviewTab(
          expenses: const [],
          payables: const [],
          orders: const [],
          selection: selection,
          onSelectionChanged: changes.add,
          isAdmin: true,
          fmt: FinanceFormat('P'),
          onOpenExpenses: () {},
          onOpenPayables: () {},
          onAddExpense: () {},
          onAddPayable: () {},
          onOpenExpense: (_) {},
          onOpenPayable: (_) {},
        ),
      ),
    ));

    expect(find.byKey(const Key('period-navigator')), findsOneWidget);

    await tester.tap(find.byKey(const Key('period-navigator-next')));
    await tester.pump();

    expect(changes, hasLength(1));
    expect(changes.single.yearToDate, isTrue);
  });
}
