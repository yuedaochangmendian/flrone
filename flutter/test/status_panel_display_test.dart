// P1-2: the status card's display subscriptions and visibility.
//
// Two groups of proofs:
//
//  1. Probe gating — a card whose page is not active (covered tab / tickers
//     muted) must not start a probe, and returning to the page must issue
//     exactly one catch-up, never a burst.
//  2. Narrow rebuilds — the card watches one structural record
//     (`statusCardProvider`), so a traffic-only tick and an unrelated
//     `systemProxy` change must not rebuild it, while a real field change must.

import 'dart:async';
import 'dart:convert';

import 'package:flrone/components/status_panel.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/test_app.dart';

/// The card mounted on its own, so the test can toggle the page-activity /
/// ticker ancestors while keeping the card's [State] alive across pumps.
Widget _frame(BoxController box, {required bool active}) => ProviderScope(
  overrides: [boxControllerProvider.overrideWithValue(box)],
  child: BoxScope(
    controller: box,
    child: TestApp(
      locale: const Locale('en'),
      child: Builder(
        builder: (context) => MeasureScope(
          measure: Measure.of(context, 1),
          child: ViewScope(
            size: const Size(360, 800),
            isMobile: true,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(
                textScaler: TextScaler.linear(1),
                disableAnimations: true,
              ),
              child: TickerMode(
                enabled: active,
                child: PageActivityScope(
                  isActive: active,
                  child: Align(
                    alignment: Alignment.topCenter,
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: const StatusPanel(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

class _Harness {
  final channel = const MethodChannel('test.status-display');
  final events = StreamController<dynamic>.broadcast();
  final egressIds = <String>[];
  String ip = '203.0.113.9';
  int routeVersion = 1;

  /// Fields the host's egress answer carries beyond the default shape, so a
  /// test can hand the card a partial or mistyped payload.
  Map<String, Object?> egressExtra = const {};

  /// When set, a quality probe waits for this before answering, so the test can
  /// observe the card with an IP/country but no quality yet.
  Completer<void>? qualityGate;

  late BoxController box;

  Map<String, Object?> _ipInfo() => {
    'ip': ip,
    'country': 'GB',
    'city': 'London',
    'direct': false,
    'ipSource': 'www.cloudflare.com',
    'checkedAt': DateTime.now().millisecondsSinceEpoch,
    'routeVersion': routeVersion,
    ...egressExtra,
  };

  Map<String, Object?> _dashboard() => {
    'status': 'Stopped',
    'mode': 'rule',
    'selectedProfileId': 1,
    'startedAt': 1,
    'routeVersion': routeVersion,
  };

  /// An ident.me-shaped answer the quality parser accepts (declared type, so it
  /// completes the lookup instead of landing as an inferred fallback).
  Map<String, Object?> _qualityAnswer() => {
    'status': 200,
    'body': jsonEncode({
      'ip': ip,
      'type': 'business',
      'aso': 'Example Business',
      'asn': 64500,
    }),
  };

  Future<void> mount(WidgetTester tester, {required bool active}) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = json(call.arguments);
      switch (call.method) {
        case 'dashboard.egress':
          egressIds.add(args['id'] as String? ?? '');
          return _ipInfo();
        case 'dashboard.probe.get':
          if (qualityGate != null) await qualityGate!.future;
          return _qualityAnswer();
        case 'dashboard.qualityCache.get':
          // No cache: force the async quality lookup the card paints over.
          return null;
        case 'dashboard.probe.open':
        case 'dashboard.probe.close':
          return null;
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      box.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    box = BoxController(channel: channel, events: events.stream)
      ..dashboard = _dashboard()
      ..configurations = [
        {'id': 1, 'name': 'Profile'},
      ]
      ..groups = []
      ..lan = {
        'addresses': ['192.168.1.2'],
        'stamp': 'wifi:1',
      };
    await _pump(tester, active: active);
  }

  Future<void> _pump(WidgetTester tester, {required bool active}) async {
    await tester.pumpWidget(_frame(box, active: active));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Rebuilds the same card with a different page-activity/ticker state, the way
  /// switching tabs does (the card's State is preserved).
  Future<void> setActive(WidgetTester tester, {required bool active}) async {
    await tester.pumpWidget(_frame(box, active: active));
    await tester.pump();
  }

  /// A dashboard push that moves the host's route stamp and nothing else.
  void moveRoute() {
    routeVersion = 2;
    box.handleEvent({'type': 'dashboard', 'value': _dashboard()});
  }
}

/// The card view record the panel watches, counted the way a
/// [ConsumerWidget] counts its own build (a parent wrapper cannot see it).
class _CardViewConsumer extends ConsumerWidget {
  const _CardViewConsumer({required this.stats});
  final Map<String, int> stats;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    stats['card'] = (stats['card'] ?? 0) + 1;
    final view = ref.watch(statusCardProvider);
    return Text(
      'card:${view.status}/${view.running}',
      textDirection: TextDirection.ltr,
    );
  }
}

/// The old shape: watch the whole dashboard map.
class _BroadDashboardConsumer extends ConsumerWidget {
  const _BroadDashboardConsumer({required this.stats});
  final Map<String, int> stats;
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    stats['broad'] = (stats['broad'] ?? 0) + 1;
    final dash = ref.watch(dashboardProvider);
    return Text(
      'broad:${dash['connections']}',
      textDirection: TextDirection.ltr,
    );
  }
}

void main() {
  group('probe gating', () {
    testWidgets('a card mounted on an inactive page starts no probe', (
      tester,
    ) async {
      final harness = _Harness();
      await harness.mount(tester, active: false);
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        harness.egressIds,
        isEmpty,
        reason: 'a page that is not visible must not start a probe',
      );
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('becoming visible starts exactly one catch-up probe', (
      tester,
    ) async {
      final harness = _Harness();
      await harness.mount(tester, active: false);
      expect(harness.egressIds, isEmpty);

      await harness.setActive(tester, active: true);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.pumpAndSettle();

      expect(
        harness.egressIds,
        hasLength(1),
        reason: 'returning to the page issues one catch-up, not a burst',
      );
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a route change while hidden does not probe; becoming visible issues one',
      (tester) async {
        final harness = _Harness();
        await harness.mount(tester, active: true);
        await tester.pumpAndSettle();
        expect(harness.egressIds, hasLength(1));

        // Switch away, then move the route: the covered card must not probe.
        await harness.setActive(tester, active: false);
        harness
          ..ip = '198.51.100.2'
          ..moveRoute();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        expect(
          harness.egressIds,
          hasLength(1),
          reason: 'a route change on a hidden page must not start a probe',
        );

        // Back on the page: one catch-up for the route that moved while away.
        await harness.setActive(tester, active: true);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        await tester.pumpAndSettle();
        expect(
          harness.egressIds,
          hasLength(2),
          reason: 'the catch-up must be a single probe',
        );
        expect(find.text('198.51.100.2'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  testWidgets('IP and country paint before the quality chip resolves', (
    tester,
  ) async {
    final harness = _Harness()..qualityGate = Completer<void>();
    await harness.mount(tester, active: true);

    // The egress answer landed; the quality lookup is still gated.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('203.0.113.9'), findsOneWidget);
    // The exit region (country + city) paints from the egress answer.
    expect(find.text('GB London'), findsOneWidget);
    expect(find.text('Business'), findsNothing);
    expect(
      find.byType(SkeletonPill),
      findsWidgets,
      reason: 'the quality chips stand in as skeletons until quality arrives',
    );

    // Quality resolves: the skeleton chips are replaced asynchronously.
    harness.qualityGate!.complete();
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.text('GB London'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(find.byType(SkeletonPill), findsNothing);
    expect(tester.takeException(), isNull);
  });

  group('partial egress payloads', () {
    // An older or partial host answer can carry a numeric `type`/`quality`;
    // the chips used to throw on the cast while the card was building.
    testWidgets('a mistyped type and quality fall back instead of throwing', (
      tester,
    ) async {
      final harness = _Harness()
        ..qualityGate = Completer<void>()
        ..egressExtra = {'type': 42, 'quality': 7};
      await harness.mount(tester, active: true);

      // The egress answer landed with numeric fields and quality is still in
      // flight: the chips must stand in, not throw.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
      expect(find.byType(SkeletonPill), findsWidgets);

      // A real answer replaces the mistyped fields with strings.
      harness.qualityGate!.complete();
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Business'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('narrow rebuilds', () {
    testWidgets(
      'a traffic tick and a systemProxy change do not rebuild the card view',
      (tester) async {
        reportFlutterErrors();
        final events = StreamController<dynamic>.broadcast();
        addTearDown(events.close);
        const channel = MethodChannel('test.status-display-narrow');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'ready'
              ? {
                  'version': 'test',
                  'coreVersion': 'test',
                  'dashboard': {
                    'status': 'Stopped',
                    'connections': 0,
                    'startedAt': 1,
                    'mode': 'rule',
                    'routeVersion': 1,
                  },
                }
              : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final box = BoxController(channel: channel, events: events.stream);
        addTearDown(box.dispose);
        await box.initialize();

        final stats = <String, int>{};
        await tester.pumpWidget(
          ProviderScope(
            overrides: [boxControllerProvider.overrideWithValue(box)],
            child: Directionality(
              textDirection: TextDirection.ltr,
              child: Column(
                children: [
                  _BroadDashboardConsumer(stats: stats),
                  _CardViewConsumer(stats: stats),
                ],
              ),
            ),
          ),
        );
        expect(stats['broad'], 1);
        expect(stats['card'], 1);

        // A ~1 Hz traffic push: counters moved, none of the card's fields did.
        box.handleEvent({
          'type': 'dashboard',
          'value': {
            'status': 'Stopped',
            'connections': 0,
            'startedAt': 1,
            'mode': 'rule',
            'routeVersion': 1,
            'rates': {'upload': 1024, 'download': 2048},
          },
        });
        await tester.pump();
        expect(stats['broad'], 2, reason: 'the whole map watcher must see it');
        expect(
          stats['card'],
          1,
          reason: 'the card record is unchanged, so the card must not rebuild',
        );

        // A systemProxy toggle belongs to the network-takeover row, not the card.
        box.handleEvent({
          'type': 'dashboard',
          'value': {
            'status': 'Stopped',
            'connections': 0,
            'startedAt': 1,
            'mode': 'rule',
            'routeVersion': 1,
            'systemProxy': true,
          },
        });
        await tester.pump();
        expect(stats['broad'], 3);
        expect(
          stats['card'],
          1,
          reason: 'a field the card never paints must not rebuild it',
        );

        // A real status change must still reach the card.
        box.handleEvent({
          'type': 'dashboard',
          'value': {
            'status': 'Started',
            'connections': 0,
            'startedAt': 1,
            'mode': 'rule',
            'routeVersion': 1,
          },
        });
        await tester.pump();
        expect(stats['broad'], 4);
        expect(
          stats['card'],
          2,
          reason: 'a field the card paints must rebuild it',
        );
        expect(find.text('card:Started/true'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
