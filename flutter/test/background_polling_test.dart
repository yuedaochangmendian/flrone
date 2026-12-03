// Background/visibility optimisation of the 1 Hz traffic consumers.
//
// The Kotlin bridge already stops its dashboard/rates tick while the UI is
// hidden (`ui.visible`); these tests pin the Dart half:
//  * a hidden app keeps the live rate but appends no sparkline point, and the
//    first visible tick fills the window again;
//  * the dashboard speed tile stops rebuilding while its tab is covered and
//    repaints once with the current revision when it comes back;
//  * the traffic ledger hears nothing while hidden but records the whole
//    cumulative delta on resume, so no traffic count is lost;
//  * `ready.lowRam` widens the sparkline sample gap.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/data/traffic_history.dart';
import 'package:flrone/services/traffic_stats.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

const _channel = MethodChannel('test.background-polling');

Map<String, dynamic> _ready({
  bool lowRam = false,
  Map<String, dynamic> preferences = const {'locale': 'en'},
}) => {
  'version': 'test',
  'coreVersion': 'test',
  'dashboard': {'status': 'Stopped'},
  'preferences': preferences,
  'lowRam': lowRam,
};

/// A controller backed by the mock channel: `ready` and `preferences.set` are
/// answered, everything else is a no-op the tests never assert on.
Future<(BoxController, StreamController<dynamic>)> makeBox({
  bool lowRam = false,
  Map<String, dynamic> preferences = const {'locale': 'en'},
  bool initialize = true,
}) async {
  final events = StreamController<dynamic>.broadcast();
  addTearDown(events.close);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    switch (call.method) {
      case 'ready':
        return _ready(lowRam: lowRam, preferences: preferences);
      case 'preferences.set':
        preferences.addAll(json((call.arguments as Map)['value']));
        return preferences;
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  final box = BoxController(channel: _channel, events: events.stream);
  addTearDown(box.dispose);
  if (initialize) await box.initialize();
  return (box, events);
}

Future<StreamController<dynamic>> mountApp(WidgetTester tester) async {
  reportFlutterErrors();
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  addTearDown(
    () => tester.binding.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    ),
  );
  final events = StreamController<dynamic>.broadcast();
  addTearDown(events.close);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(_channel, (call) async {
    if (call.method == 'ready') {
      return _ready();
    }
    return null;
  });
  addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
  await tester.pumpWidget(
    BoxApp(
      controller: BoxController(channel: _channel, events: events.stream),
    ),
  );
  await tester.pumpAndSettle();
  return events;
}

LineChart chartOf(WidgetTester tester) =>
    tester.widget<LineChart>(find.byType(LineChart, skipOffstage: false).first);

int totalOf(BoxController box, String key) =>
    (box.dashboard[key] as num?)?.toInt() ?? 0;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('low-RAM cadence', () {
    test('the sample gap follows lowRam and leaves the rates current', () {
      final history = TrafficHistory();
      final start = DateTime(2026, 1, 1, 12);
      expect(history.sample({'upload': 1}, now: start), isTrue);
      expect(
        history.sample({
          'upload': 2,
        }, now: start.add(const Duration(seconds: 1))),
        isTrue,
      );

      history.setLowRam(true);
      expect(history.sampleGap, TrafficHistory.defaultLowRamGap);
      final last = start.add(const Duration(seconds: 1));
      // 1 s after the last point: too soon on a low-RAM device.
      expect(
        history.sample({
          'upload': 3,
        }, now: last.add(const Duration(milliseconds: 1500))),
        isFalse,
      );
      expect(history.rates['upload'], 3);
      // The point lands once the widened gap has passed.
      expect(
        history.sample({
          'upload': 4,
        }, now: last.add(const Duration(seconds: 2))),
        isTrue,
      );
      expect(history.upload, [1.0, 2.0, 4.0]);
      expect(history.revision, 3);
    });

    test('ready.lowRam reaches the controller and the history', () async {
      final (box, _) = await makeBox(lowRam: true);
      expect(box.lowRam, isTrue);
      expect(box.traffic.lowRam, isTrue);
      expect(box.traffic.sampleGap, TrafficHistory.defaultLowRamGap);
    });

    test('a full-memory host keeps the normal cadence', () async {
      final (box, _) = await makeBox();
      expect(box.lowRam, isFalse);
      expect(box.traffic.lowRam, isFalse);
      expect(box.traffic.sampleGap, TrafficHistory.defaultGap);
    });
  });

  group('hidden UI', () {
    test(
      'a hidden app appends no sparkline point but keeps the live rate',
      () async {
        final (box, events) = await makeBox();
        box.suspendRefreshes();

        events.add({
          'type': 'rates',
          'value': {'upload': 1024, 'download': 2048},
        });
        await Future<void>.delayed(Duration.zero);
        expect(box.rates['upload'], 1024);
        expect(box.uploadHistory, isEmpty);
        expect(box.downloadHistory, isEmpty);
        expect(box.sampleRevision, 0);

        // The first tick after resume fills the window again.
        box.resumeRefreshes();
        events.add({
          'type': 'rates',
          'value': {'upload': 4096, 'download': 8192},
        });
        await Future<void>.delayed(Duration.zero);
        expect(box.uploadHistory, [4096.0]);
        expect(box.downloadHistory, [8192.0]);
        expect(box.sampleRevision, 1);
      },
    );

    test('hidden dashboard totals are recorded on resume, not lost', () async {
      final (box, events) = await makeBox();

      // The traffic ledger samples the cumulative counters on box changes.
      var lastUp = totalOf(box, 'uploadTotal');
      var recorded = 0;
      void recordDelta() {
        final up = totalOf(box, 'uploadTotal');
        recorded += up - lastUp;
        lastUp = up;
      }

      box.addListener(recordDelta);
      box.suspendRefreshes();
      for (final total in [100, 300]) {
        events.add({
          'type': 'dashboard',
          'value': {'status': 'Stopped', 'uploadTotal': total},
        });
        await Future<void>.delayed(Duration.zero);
      }
      // The counters landed while hidden even though the traffic aspect held
      // the rebuild back.
      expect(totalOf(box, 'uploadTotal'), 300);
      // A rare state notification may still land while hidden; what must never
      // happen is a traffic byte being counted twice or not at all.
      expect(recorded, lessThanOrEqualTo(300));

      box.resumeRefreshes();
      // Every byte of the hidden interval is accounted for exactly once.
      expect(recorded, 300);
      expect(box.dashboard['uploadTotal'], 300);
    });

    test(
      'the ledger store holds rebuilds while hidden and catches up once',
      () async {
        final (box, events) = await makeBox();
        final store = TrafficStatsStore.instance;
        addTearDown(() => store.enabled = false);
        store.attach(box);
        store.enabled = true;
        var notified = 0;
        void listener() => notified++;
        store.addListener(listener);
        addTearDown(() => store.removeListener(listener));
        await Future<void>.delayed(Duration.zero);
        notified = 0;

        box.suspendRefreshes();
        events.add({
          'type': 'trafficDeltas',
          'value': {'proxyUp': 10, 'proxyDown': 20},
        });
        // The bus is asynchronous: two turns deliver the event to the store.
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        // The attribution landed as data, but the hidden page is not rebuilt.
        expect(
          store.ledger.days.values.fold<int>(
            0,
            (sum, day) => sum + day.proxyUp,
          ),
          10,
        );
        expect(notified, 0);

        box.resumeRefreshes();
        expect(notified, 1);
      },
    );
  });

  group('dashboard speed tile', () {
    testWidgets('a paused app stops the 1 Hz rebuild and repaints on resume', (
      tester,
    ) async {
      final events = await mountApp(tester);
      final before = chartOf(tester);
      expect(boxOf(tester).sampleRevision, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      events.add({
        'type': 'rates',
        'value': {'upload': 1024, 'download': 2048},
      });
      await tester.pump();
      await tester.pump();

      // No point appended and no speed-tile rebuild while hidden.
      final box = boxOf(tester);
      expect(box.rates['upload'], 1024);
      expect(box.sampleRevision, 0);
      expect(identical(chartOf(tester), before), isTrue);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      // One catch-up rebuild with the current revision (still 0: no hidden point).
      expect(identical(chartOf(tester), before), isFalse);
      expect(chartOf(tester).revision, 0);

      events.add({
        'type': 'rates',
        'value': {'upload': 4096, 'download': 8192},
      });
      await tester.pump();
      await tester.pump();
      expect(box.sampleRevision, 1);
      expect(chartOf(tester).revision, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'a covered tab stops the 1 Hz rebuild and catches up on return',
      (tester) async {
        final events = await mountApp(tester);
        final box = boxOf(tester);

        // The Proxies tab is present because an empty capability manifest means
        // "the host answers everything".
        await tester.tap(find.text('Proxies').last);
        await tester.pumpAndSettle();
        final covered = chartOf(tester);
        expect(covered.revision, 0);

        events.add({
          'type': 'rates',
          'value': {'upload': 1024, 'download': 2048},
        });
        await tester.pump();
        await tester.pump();
        // The data kept flowing (the ledger samples it) but the covered tile did
        // not rebuild.
        expect(box.sampleRevision, 1);
        expect(identical(chartOf(tester), covered), isTrue);
        expect(chartOf(tester).revision, 0);

        await tester.tap(find.text('Dashboard').last);
        await tester.pumpAndSettle();
        // Coming back rebuilds once with the current revision.
        expect(chartOf(tester).revision, 1);
        expect(tester.takeException(), isNull);
      },
    );
  });
}

/// The mounted app's controller, read through the same scope the pages use.
BoxController boxOf(WidgetTester tester) =>
    (tester.widget<BoxApp>(find.byType(BoxApp))).controller;
