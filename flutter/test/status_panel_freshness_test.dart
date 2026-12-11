// Probe freshness, restored order and layout. Split from status_panel_test.dart.

import 'package:flrone/widgets.dart';
import 'package:flrone/common/status_probe_machine.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'rapid route changes coalesce and bypass a previous IP failure cooldown',
    (tester) async {
      final dashboard = DashboardHarness()..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      dashboard.failIP = false;
      dashboard.changeRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Proxy', 'selected': 'New node'},
        ],
      });
      await tester.pump();
      expect(dashboard.ids, hasLength(1));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('203.0.113.9'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(dashboard.ids, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'restored group order and delays keep the IP but a different selection refreshes it',
    (tester) async {
      final dashboard = DashboardHarness();
      await dashboard.mount(tester);
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Proxy', 'selected': 'A'},
          {'tag': 'Auto', 'selected': 'B'},
        ],
      });
      await tester.pumpAndSettle();
      final queries = dashboard.ids.length;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {
            'tag': 'Auto',
            'selected': 'B',
            'items': [
              {'tag': 'B', 'delay': 30},
            ],
          },
          {'tag': 'Proxy', 'selected': 'A'},
        ],
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(queries));
      dashboard.ip = '198.51.100.2';
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Auto', 'selected': 'C'},
          {'tag': 'Proxy', 'selected': 'A'},
        ],
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(queries + 1));
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // ------------------------------------------------------------------ S7: route provenance

  group('ProbeFreshness', () {
    test('an answer from another route version is stale', () {
      expect((ProbeFreshness()..begin(3)).stale(4), isTrue);
      expect((ProbeFreshness()..begin(3)).stale(3), isFalse);
      // Unknown versions on either side cannot prove staleness.
      expect((ProbeFreshness()..begin(null)).stale(4), isFalse);
      expect((ProbeFreshness()..begin(3)).stale(null), isFalse);
    });

    test('the baseline only moves forward', () {
      final freshness = ProbeFreshness()..begin(3);
      // The discard raised it to 4 while the dashboard still says 3; a retry that begins from
      // the stale dashboard must keep 4, or it would discard its own answer forever.
      freshness.begin(4);
      freshness.begin(3);
      expect(freshness.stale(3), isTrue);
      expect(freshness.stale(4), isFalse);
    });

    test('one failure under a version is held; the second is painted', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(
        freshness.failure(5),
        isFalse,
        reason: 'the first attempt asks for a retry',
      );
      expect(freshness.failure(5), isTrue, reason: 'the retry confirms it');
    });

    test(
      'a failure under a different route version starts a fresh confirmation',
      () {
        final freshness = ProbeFreshness()..begin(5);
        expect(freshness.failure(5), isFalse);
        // The route moved before the retry: the old failure says nothing about this one.
        expect(freshness.failure(6), isFalse);
        expect(freshness.failure(6), isTrue);
      },
    );

    test('a timeout that spent its budget paints at once', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(freshness.failure(5, timeout: true), isTrue);
    });

    test('success clears an unconfirmed failure', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(freshness.failure(5), isFalse);
      freshness.success();
      expect(
        freshness.failure(5),
        isFalse,
        reason: 'the first failure after a success retries',
      );
      expect(freshness.failure(5), isTrue);
    });
  });

  testWidgets(
    'an answer stamped with a newer route version is discarded and re-probed',
    (tester) async {
      final dashboard = DashboardHarness()..holdIP = true;
      await dashboard.mount(tester);
      final old = dashboard.ids.single;
      dashboard.ip = '198.51.100.2';
      // The host moved the route while the request was in flight and stamped the answer
      // with the new version; its dashboard push has not reached the card yet.
      dashboard.routeVersion = 2;
      dashboard.pendingIP[old]!.complete(dashboard.ipInfo(old));
      // The retry is held too, so pump fixed frames instead of settling (the skeleton animates).
      await pumpStatusPanel(tester);
      expect(
        dashboard.ids,
        hasLength(2),
        reason: 'the stale answer asks for a new probe',
      );
      expect(find.text('203.0.113.9'), findsNothing);
      final current = dashboard.ids.last;
      dashboard.pendingIP[current]!.complete(dashboard.ipInfo(current));
      await tester.pumpAndSettle();
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a route-version push re-probes with no other route field changed',
    (tester) async {
      final dashboard = DashboardHarness();
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(1));
      dashboard.ip = '198.51.100.2';
      dashboard.routeVersion = 2;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started', 'mode': 'rule', 'routeVersion': 2},
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one failure under a route version is confirmed before it is painted',
    (tester) async {
      // The card opens onto a working answer, so the first probe under this
      // route is not a cold start: its failure is held back (S7) because a
      // painted answer exists that must not flicker.
      final dashboard = DashboardHarness();
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.9'), findsOneWidget);
      dashboard.failIP = true;
      dashboard.changeRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('Check failed'), findsNothing);
      // The confirmation retry runs about a second later; its failure is painted.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      expect(find.text('Check failed'), findsOneWidget);
      // A success replaces the painted failure immediately.
      dashboard.failIP = false;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Check failed'), findsNothing);
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the card\'s very first failure paints at once (P1-4)', (
    tester,
  ) async {
    // A cold open has never painted an answer: holding its first failure back
    // doubled the worst wait (8 s + 1 s + 8 s) with nothing to protect.
    final dashboard = DashboardHarness()..failIP = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(find.text('Check failed'), findsOneWidget);
    // No automatic confirmation retry for the cold-start paint.
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(dashboard.ids, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a timeout paints on the first attempt', (tester) async {
    final dashboard = DashboardHarness()
      ..failIP = true
      ..failIPMessage = 'Read timed out';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(find.text('Check failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(
      dashboard.ids,
      hasLength(1),
      reason: 'a measured timeout is not retried',
    );
    expect(tester.takeException(), isNull);
  });

  // The clock is the one value in this row that grows (`HH:MM:SS`, capped at
  // 999:00:00). The column used to be narrow enough that large text scales and
  // long uptimes ellipsised it, so the layout is pinned here: the run-time cell
  // must be wide enough for the widest time at the app's largest text scale.
  testWidgets('the run-time cell fits the widest clock at 1.4 scale', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..status = 'Started';
    await dashboard.mount(tester, scale: 1.4);
    await tester.pumpAndSettle();
    final cell = find
        .ancestor(of: find.text('Run time'), matching: find.byType(Column))
        .first;
    final width = tester.getSize(cell).width;
    // Measured at 360 dp with 1.4 scale: `100:00:00` needs about 81 dp.
    expect(width, greaterThan(84));
    expect(tester.takeException(), isNull);
  });
}
