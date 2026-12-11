// Route changes, retries and throttling. Split from status_panel_test.dart.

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
      dashboard.changeRoute();
      await pumpStatusPanel(tester);
      expect(dashboard.ids, hasLength(2));
      // The old request's late answer must not paint under the new route.
      dashboard.pendingIP[old]!.complete(dashboard.ipInfo(old));
      await pumpStatusPanel(tester);
      expect(find.text('203.0.113.9'), findsNothing);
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
    testWidgets('$change changes refresh the exit address', (tester) async {
      final dashboard = DashboardHarness()
        ..status = change == 'stopped network' ? 'Stopped' : 'Started';
      await dashboard.mount(tester);
      dashboard.ip = '198.51.100.2';
      dashboard.changeRoute(network: change != 'mode');
      await tester.pumpAndSettle();
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final status in ['Stopped', 'Started']) {
    testWidgets(
      'returning with an unchanged route keeps the successful IP: $status',
      (tester) async {
        final dashboard = DashboardHarness()..status = status;
        await dashboard.mount(tester);
        await tester.pumpAndSettle();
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
        await tester.pumpAndSettle();
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        dashboard.ip = '198.51.100.2';
        dashboard.changeRoute(network: true);
        await pumpStatusPanel(tester);
        // The paused card does not start the catch-up probe yet.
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

  for (final finishHidden in [false, true]) {
    testWidgets(
      'an in-flight IP probe is reused on return: completes in background=$finishHidden',
      (tester) async {
        final dashboard = DashboardHarness()..holdIP = true;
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
        if (finishHidden) {
          dashboard.pendingIP[id]!.complete(dashboard.ipInfo(id));
          await tester.pump();
        }
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await pumpStatusPanel(tester);
        expect(dashboard.ids, hasLength(1));
        if (!finishHidden) {
          dashboard.pendingIP[id]!.complete(dashboard.ipInfo(id));
        }
        await tester.pumpAndSettle();
        expect(dashboard.ids, hasLength(1));
        expect(find.text('203.0.113.9'), findsOneWidget);
        expect(find.textContaining('London'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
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
    // The card's very first probe paints its failure at once (P1-4): there is
    // no covered answer to flicker, so S7 confirmation starts with the second
    // probe under this route.
    expect(dashboard.ids, hasLength(1));
    expect(find.text('Check failed'), findsOneWidget);
    // Returning inside the five-second throttle must not fire another probe.
    for (var i = 0; i < 3; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }
    expect(dashboard.ids, hasLength(1));
    // The cooldown expires and the return retries once. Its failure is the
    // first unconfirmed one under this route version, so S7 holds it back and
    // the confirmation retry a second later paints it.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(3));
    expect(find.text('Check failed'), findsOneWidget);
    // A failed retry does not turn into an endless polling loop.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(dashboard.ids, hasLength(3));
    dashboard.failIP = false;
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
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(dashboard.ids, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );
}