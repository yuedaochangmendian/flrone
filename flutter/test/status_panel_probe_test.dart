// IP/quality probe lifecycle on the panel. Split from status_panel_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/components/status_panel.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'a fresh-IP quality lookup opens its probe session before the first get',
    (tester) async {
      final dashboard = DashboardHarness()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final gets = dashboard.calls
          .where((call) => call.method == 'dashboard.probe.get')
          .toList();
      expect(gets, isNotEmpty);
      // Every session that gets must have been opened, and opened before its first get:
      // a get without a session used to fail the whole quality lookup with
      // "No probe session is open" on the native side.
      for (final get in gets) {
        final id = json(get.arguments)['id'] as String;
        expect(
          dashboard.opened,
          contains(id),
          reason: 'session $id issued a get without ever being opened',
        );
        expect(
          dashboard.calls.indexWhere(
            (call) =>
                call.method == 'dashboard.probe.open' &&
                json(call.arguments)['id'] == id,
          ),
          lessThan(dashboard.calls.indexOf(get)),
          reason: 'session $id got before it was opened',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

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
      dashboard.autoQuality = true;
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

  for (final phase in ['IP', 'quality']) {
    testWidgets('start and stop cancel stale $phase and refresh the new exit', (
      tester,
    ) async {
      final dashboard = DashboardHarness()
        ..status = 'Stopped'
        ..holdIP = phase == 'IP'
        ..lateOnClose = true;
      await dashboard.mount(tester);
      final direct = dashboard.ids.single;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Starting'},
      });
      await pumpStatusPanel(tester);
      expect(dashboard.closed, contains(direct));
      expect(dashboard.ids, hasLength(1));
      expect(find.text('203.0.113.9'), findsNothing);

      dashboard.ip = '198.51.100.2';
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started'},
      });
      await pumpStatusPanel(tester);
      expect(dashboard.ids, hasLength(2));
      final routed = dashboard.ids.last;
      if (phase == 'quality') expect(find.text('198.51.100.2'), findsOneWidget);
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopping'},
      });
      await pumpStatusPanel(tester);
      expect(dashboard.closed, contains(routed));
      expect(dashboard.ids, hasLength(2));
      expect(find.text('198.51.100.2'), findsNothing);

      dashboard.ip = '192.0.2.3';
      dashboard.holdIP = false;
      dashboard.autoQuality = true;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped'},
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      expect(find.text('192.0.2.3'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(find.text('198.51.100.2'), findsNothing);
      expect(find.text('Business'), findsOneWidget);
      expect(find.text('Data center'), findsNothing);
      expect(find.text('Not running'), findsOneWidget);
      final writes = dashboard.calls.where(
        (call) => call.method == 'dashboard.qualityCache.put',
      );
      expect(writes, hasLength(1));
      expect((writes.single.arguments as Map)['ip'], '192.0.2.3');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('remote dashboards do not show the device exit IP', (
    tester,
  ) async {
    final dashboard = DashboardHarness()
      ..remote = true
      ..autoQuality = true;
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
      final dashboard = DashboardHarness()..autoQuality = true;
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
    testWidgets('IP appears before quality and open details update: $locale', (
      tester,
    ) async {
      final dashboard = DashboardHarness();
      await dashboard.mount(tester, locale: locale, scale: scale);
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.textContaining('Example Business'), findsNothing);
      expect(find.byType(SkeletonPill), findsWidgets);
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
      dashboard.answerQuality(dashboard.ids.single);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: details,
          matching: find.textContaining('Example Business'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.text('AS64500')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.text('ident.me')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '商业' : 'Business'),
        ),
        findsOneWidget,
      );
      // The Bettbox on-demand block is gone, and the two source rows are one:
      // only the source that answered is shown.
      expect(
        find.descendant(of: details, matching: find.text('IP details & risk')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '检测来源' : 'IP source'),
        ),
        findsOneWidget,
      );
      expect(
        dashboard.calls.where(
          (call) => call.method == 'dashboard.qualityCache.put',
        ),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'IP details show the newest check even when a quality answer is older',
    (tester) async {
      final dashboard = DashboardHarness()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final checkedAt = DateTime(2026, 11, 9, 12, 30);
      final qualityAt = checkedAt.subtract(const Duration(hours: 2));
      unawaited(
        openPage(
          tester.element(find.byType(HomePage)),
          EgressDetails(
            info: {
              'ip': '203.0.113.9',
              'country': 'GB',
              'organization': 'Example Business',
              'type': 'business',
              'quality': 'Good',
              'source': 'ident.me',
              'checkedAt': checkedAt.millisecondsSinceEpoch,
              'qualityCheckedAt': qualityAt.millisecondsSinceEpoch,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(localDate(checkedAt.millisecondsSinceEpoch)),
        findsOneWidget,
      );
      expect(
        find.text(localDate(qualityAt.millisecondsSinceEpoch)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('IP details use the arrival time of a refreshed egress answer', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..autoQuality = true;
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

  testWidgets(
    'quality failure retains the IP and the badge retries immediately',
    (tester) async {
      final dashboard = DashboardHarness()..failQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Check failed'), findsNothing);
      expect(find.text('Unknown type'), findsOneWidget);
      await tester.tap(find.text('203.0.113.9'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('IP quality unavailable'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(EgressDetails),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('IP quality unavailable'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(EgressDetails), findsNothing);

      dashboard.failQuality = false;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pump();
      await tester.pump();
      expect(dashboard.ids, hasLength(2));
      dashboard.answerQuality(dashboard.ids.last);
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Business'), findsOneWidget);
      expect(
        dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
        hasLength(9),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
