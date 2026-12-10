// Exit-IP probe lifecycle on the panel: retries, route transitions, details.

import 'package:flrone/components/status_panel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'stopped IP failures can be retried without starting the service',
    (tester) async {
      final dashboard = DashboardHarness()
        ..status = 'Stopped'
        ..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      // The first failure is only confirmed after its retry fails too (S7).
      expect(find.text('Check failed'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Check failed'), findsOneWidget);
      dashboard.failIP = false;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.textContaining('London'), findsOneWidget);
      expect(find.text('Not running'), findsOneWidget);
      expect(
        dashboard.calls.where((call) => call.method == 'service.start'),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('start and stop ignore late answers and refresh the new exit', (
    tester,
  ) async {
    final dashboard = DashboardHarness()
      ..status = 'Stopped'
      ..holdIP = true
      ..lateOnClose = true;
    await dashboard.mount(tester);
    expect(dashboard.ids, hasLength(1));
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Starting'},
    });
    await pumpStatusPanel(tester);
    // The held answer belongs to the old route; completing it late must not
    // paint under the new one.
    dashboard.settleHeldIP();
    await pumpStatusPanel(tester);
    expect(find.text('203.0.113.9'), findsNothing);

    dashboard.ip = '198.51.100.2';
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Started'},
    });
    await pumpStatusPanel(tester);
    expect(dashboard.ids, hasLength(2));
    dashboard.settleHeldIP();
    await pumpStatusPanel(tester);
    expect(find.text('198.51.100.2'), findsOneWidget);
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Stopping'},
    });
    await pumpStatusPanel(tester);
    dashboard.settleHeldIP();
    await pumpStatusPanel(tester);
    expect(find.text('198.51.100.2'), findsNothing);

    dashboard.ip = '192.0.2.3';
    dashboard.holdIP = false;
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Stopped'},
    });
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(3));
    expect(find.text('192.0.2.3'), findsOneWidget);
    expect(find.text('203.0.113.9'), findsNothing);
    expect(find.text('198.51.100.2'), findsNothing);
    expect(find.text('Not running'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('remote dashboards do not show the device exit IP', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..remote = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(dashboard.ids, isEmpty);
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Stopped'},
    });
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.9'), findsOneWidget);
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Stopped',
        'remote': 'Remote server',
        'remoteConnected': true,
      },
    });
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(find.text('203.0.113.9'), findsNothing);
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a running tunnel can stop after its selected profile disappears',
    (tester) async {
      final dashboard = DashboardHarness();
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop'));
      await tester.pumpAndSettle();
      expect(
        dashboard.calls.where((call) => call.method == 'service.stop'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final (locale, scale) in [('en', 1.0), ('zh', 1.4)]) {
    testWidgets('IP paints and open details show the source: $locale', (
      tester,
    ) async {
      final dashboard = DashboardHarness();
      await dashboard.mount(tester, locale: locale, scale: scale);
      expect(find.text('203.0.113.9'), findsOneWidget);
      await tester.tap(find.text('203.0.113.9'));
      await pumpStatusPanel(tester);
      expect(find.byType(EgressDetails), findsOneWidget);
      final details = find.byType(EgressDetails);
      expect(
        find.descendant(of: details, matching: find.text('www.cloudflare.com')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '类型未知' : 'Unknown type'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '检测来源' : 'IP source'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('IP details use the arrival time of a refreshed egress answer', (
    tester,
  ) async {
    final dashboard = DashboardHarness();
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final calls = dashboard.calls
        .where((call) => call.method == 'dashboard.egress')
        .length;
    final before = DateTime.now().millisecondsSinceEpoch;
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.egress'),
      hasLength(calls + 1),
    );
    await tester.tap(find.text('203.0.113.9'));
    await tester.pumpAndSettle();
    final details = tester.widget<EgressDetails>(find.byType(EgressDetails));
    expect(
      (details.info['checkedAt'] as num).toInt(),
      greaterThanOrEqualTo(before),
    );
    expect(tester.takeException(), isNull);
  });
}