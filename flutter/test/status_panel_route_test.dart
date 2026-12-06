// Route changes, retries and throttling. Split from status_panel_test.dart; assertions are unchanged.


import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'route changes cancel IP requests and ignore their late answers',
    (tester) async {
      final dashboard = DashboardHarness()
        ..holdIP = true
        ..lateOnClose = true;
      await dashboard.mount(tester);
      final old = dashboard.ids.single;
      dashboard.ip = '198.51.100.2';
      dashboard.autoQuality = true;
      dashboard.changeRoute();
      await pumpStatusPanel(tester);
      expect(dashboard.ids, hasLength(2));
      expect(dashboard.closed, contains(old));
      final current = dashboard.ids.last;
      dashboard.pendingIP[current]!.complete(dashboard.ipInfo(current));
      await tester.pumpAndSettle();
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(find.textContaining('London'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final change in ['mode', 'network', 'stopped network']) {
    testWidgets(
      '$change changes cancel quality requests and ignore stale quality',
      (tester) async {
        final dashboard = DashboardHarness()
          ..lateOnClose = true
          ..status = change == 'stopped network' ? 'Stopped' : 'Started';
        await dashboard.mount(tester);
        final old = dashboard.ids.single;
        dashboard.ip = '198.51.100.2';
        dashboard.autoQuality = true;
        dashboard.changeRoute(network: change != 'mode');
        await tester.pumpAndSettle();
        expect(dashboard.closed, contains(old));
        expect(find.text('198.51.100.2'), findsOneWidget);
        expect(find.text('203.0.113.9'), findsNothing);
        expect(find.text('Business'), findsOneWidget);
        expect(find.text('Data center'), findsNothing);
        final writes = dashboard.calls.where(
          (call) => call.method == 'dashboard.qualityCache.put',
        );
        expect(writes, hasLength(1));
        expect((writes.single.arguments as Map)['ip'], '198.51.100.2');
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final status in ['Stopped', 'Started']) {
    testWidgets(
      'returning with an unchanged route keeps the successful IP and quality: $status',
      (tester) async {
        final dashboard = DashboardHarness()
          ..status = status
          ..autoQuality = true;
        await dashboard.mount(tester);
        await tester.pumpAndSettle();
        final qualityCalls = dashboard.calls
            .where((call) => call.method == 'dashboard.probe.get')
            .length;
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
          dashboard.events.add({
            'type': 'dashboard',
            'value': {
              'status': status,
              'mode': 'rule',
              'routeVersion': dashboard.routeVersion,
            },
          });
          dashboard.events.add({
            'type': 'lan',
            'value': {
              'addresses': ['192.168.1.2'],
              'stamp': 'wifi:1',
            },
          });
          await tester.pump();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(dashboard.ids, hasLength(1));
          expect(
            dashboard.calls.where(
              (call) => call.method == 'dashboard.probe.get',
            ),
            hasLength(qualityCalls),
          );
          expect(find.text('203.0.113.9'), findsOneWidget);
          expect(find.textContaining('London'), findsOneWidget);
        }
        // A long stay in the background also keeps a successful result.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(minutes: 10));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(dashboard.ids, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'background network changes cancel stale work and refresh on return: $status',
      (tester) async {
        final dashboard = DashboardHarness()..status = status;
        await dashboard.mount(tester);
        final old = dashboard.ids.single;
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(dashboard.closed, isNot(contains(old)));
        dashboard.ip = '198.51.100.2';
        dashboard.autoQuality = true;
        dashboard.changeRoute(network: true);
        await pumpStatusPanel(tester);
        expect(dashboard.closed, contains(old));
        expect(dashboard.ids, hasLength(1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(dashboard.ids, hasLength(2));
        expect(find.text('198.51.100.2'), findsOneWidget);
        expect(find.textContaining('London'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final phase in ['IP', 'quality']) {
    for (final finishHidden in [false, true]) {
      testWidgets(
        'in-flight $phase is reused on return: completes in background=$finishHidden',
        (tester) async {
          final dashboard = DashboardHarness()
            ..holdIP = phase == 'IP'
            ..autoQuality = phase == 'IP';
          await dashboard.mount(tester);
          final id = dashboard.ids.single;
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(dashboard.closed, isEmpty);
          void answer() {
            if (phase == 'IP') {
              dashboard.pendingIP[id]!.complete(dashboard.ipInfo(id));
            } else {
              dashboard.answerQuality(id);
            }
          }

          if (finishHidden) {
            answer();
            await tester.pump();
          }
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await pumpStatusPanel(tester);
          expect(dashboard.ids, hasLength(1));
          if (!finishHidden) {
            expect(dashboard.closed, isEmpty);
            answer();
          }
          await tester.pumpAndSettle();
          expect(dashboard.ids, hasLength(1));
          expect(find.text('203.0.113.9'), findsOneWidget);
          expect(find.textContaining('London'), findsOneWidget);
          expect(find.text('Business'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('failed IP checks retry on return with a five-second throttle', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..failIP = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    // S7 confirmation: the retry a second later paints the failure.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(2));
    expect(find.text('Check failed'), findsOneWidget);
    // Returning inside the five-second throttle must not fire another probe.
    for (var i = 0; i < 3; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }
    expect(dashboard.ids, hasLength(2));
    // The cooldown expires and the return retries once.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(3));
    // A failed retry does not turn into an endless polling loop.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(dashboard.ids, hasLength(3));
    dashboard.failIP = false;
    dashboard.autoQuality = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(4));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a throttled retry waits in the background and manual refresh bypasses it',
    (tester) async {
      final dashboard = DashboardHarness()
        ..status = 'Stopped'
        ..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(dashboard.ids, hasLength(1));
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 6));
      expect(dashboard.ids, hasLength(2));
      dashboard.failIP = false;
      dashboard.autoQuality = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(dashboard.ids, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a quality failure does not invalidate the successful IP on return',
    (tester) async {
      final dashboard = DashboardHarness()..failQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final qualityCalls = dashboard.calls
          .where((call) => call.method == 'dashboard.probe.get')
          .length;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(1));
      expect(
        dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
        hasLength(qualityCalls),
      );
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Unknown type'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('expired quality stays until a manual refresh', (tester) async {
    final dashboard = DashboardHarness()
      ..status = 'Stopped'
      ..autoQuality = true
      ..cachedQualityAt = DateTime.now()
          .subtract(const Duration(days: 3))
          .add(const Duration(seconds: 10));
    await dashboard.mount(tester);
    await tester.pump();
    // The cached quality is still painted (its type chip); only its age expired.
    expect(find.text('Business'), findsOneWidget);
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      isEmpty,
    );
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 20));
    expect(dashboard.opened, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    // The cache age has passed, but an unchanged IP is not re-graded
    // automatically: the card keeps the last quality until the user asks.
    expect(dashboard.ids, hasLength(1));
    expect(dashboard.opened, isEmpty);
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(2));
    expect(dashboard.opened, hasLength(1));
    expect(dashboard.closed, contains(dashboard.opened.single));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.textContaining('London'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a route change that keeps the IP does not regrade quality', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final qualityCalls = dashboard.calls
        .where((call) => call.method == 'dashboard.probe.get')
        .length;
    expect(qualityCalls, greaterThan(0));

    dashboard.changeRoute();
    await tester.pumpAndSettle();

    expect(dashboard.ids, hasLength(2));
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      hasLength(qualityCalls),
      reason: 'the same exit address keeps its measured quality',
    );
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.text('Quality Good'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
