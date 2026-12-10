import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/components/page_switcher.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('test.state_updates');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late StreamController<dynamic> events;
  late BoxController box;

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: channel, events: events.stream);
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'ready'
          ? {
              'version': 'test',
              'coreVersion': 'test',
              'dashboard': {'status': 'Stopped'},
            }
          : null,
    );
  });

  tearDown(() async {
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
    'telemetry rebuilds only its own provider, never the state readers',
    (tester) async {
      await box.initialize();
      final builds = <String, int>{};
      var routeUpdates = 0;
      box.stateChanges.addListener(() => routeUpdates++);
      Widget witness(String label, Object? Function(WidgetRef ref) read) =>
          Consumer(
            builder: (context, ref, _) {
              builds[label] = (builds[label] ?? 0) + 1;
              read(ref);
              return Text(label, textDirection: TextDirection.ltr);
            },
          );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [boxControllerProvider.overrideWithValue(box)],
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Column(
              children: [
                witness('traffic', (ref) => ref.watch(trafficProvider)),
                witness('memory', (ref) => ref.watch(memoryProvider)),
                witness('logs', (ref) => ref.watch(logsProvider)),
                witness('connections', (ref) => ref.watch(connectionsProvider)),
                witness('status', (ref) => ref.watch(dashboardStatusProvider)),
              ],
            ),
          ),
        ),
      );
      // A list event coalesces its notification over a short window, so the
      // clock has to pass it before the provider is invalidated.
      Future<void> settle() async {
        await tester.pumpAndSettle();
        await tester.pump(
          BoxController.batchWindow + const Duration(milliseconds: 50),
        );
      }

      for (final (type, value, rebuilt) in <(String, Object, String)>[
        ('rates', {'upload': 42, 'download': 84}, 'traffic'),
        ('memory', {'total': 100}, 'memory'),
        ('logs', {'entries': [], 'defaultLogLevel': 'Warn'}, 'logs'),
        ('connections', [], 'connections'),
      ]) {
        final before = Map.of(builds);
        events.add({'type': type, 'value': value});
        await settle();
        for (final label in builds.keys) {
          expect(
            builds[label],
            before[label]! + (label == rebuilt ? 1 : 0),
            reason: '$type -> $label',
          );
        }
        expect(routeUpdates, 0);
      }
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Started', 'mode': 'rule'},
      });
      await tester.pumpAndSettle();
      expect(routeUpdates, 1);
      expect(
        builds['status'],
        2,
        reason: 'the status reader is the one the state move reaches',
      );
      expect(
        builds['traffic'],
        3,
        reason: 'initial + the rates sample + the dashboard push',
      );
      await tester.pumpWidget(const SizedBox());
      box.dispose();
    },
  );

  testWidgets(
    'the application root survives telemetry and responds to appearance changes',
    (tester) async {
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      final app = tester.widget<PrismApp>(find.byType(PrismApp));
      for (final (type, value) in <(String, Object)>[
        ('rates', {'upload': 1024, 'download': 2048}),
        ('memory', {'total': 100}),
        ('logs', {'entries': [], 'defaultLogLevel': 'Info'}),
        ('connections', []),
        (
          'dashboard',
          {...box.dashboard, 'uploadTotal': '2 MB', 'memory': '20 MB'},
        ),
        ('settings', {'allowBypass': true}),
      ]) {
        events.add({'type': type, 'value': value});
        await tester.pumpAndSettle();
        // Let the coalesced list events deliver too, so the check is not trivially true.
        await tester.pump(
          BoxController.batchWindow + const Duration(milliseconds: 50),
        );
        expect(
          identical(app, tester.widget<PrismApp>(find.byType(PrismApp))),
          isTrue,
          reason: type,
        );
      }
      events.add({
        'type': 'preferences',
        'value': {'theme': 'dark'},
      });
      await tester.pumpAndSettle();
      expect(
        tester.widget<PrismApp>(find.byType(PrismApp)).themeMode,
        ThemeMode.dark,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a status event does not rebuild the shell', (tester) async {
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    final switcher = tester.widget<PageSwitcher>(find.byType(PageSwitcher));

    events.add({
      'type': 'dashboard',
      'value': {'status': 'Started', 'mode': 'rule'},
    });
    await tester.pumpAndSettle();

    expect(
      identical(
        switcher,
        tester.widget<PageSwitcher>(find.byType(PageSwitcher)),
      ),
      isTrue,
      reason:
          'the status card owns this event; navigation and page hosting do not',
    );

    events.add({
      'type': 'preferences',
      'value': {'logLevel': 'trace'},
    });
    await tester.pumpAndSettle();
    expect(
      identical(
        switcher,
        tester.widget<PageSwitcher>(find.byType(PageSwitcher)),
      ),
      isTrue,
      reason: 'unrelated preferences must not rebuild the shell',
    );

    events.add({
      'type': 'preferences',
      'value': {'logLevel': 'trace', 'floatingNavigation': false},
    });
    await tester.pumpAndSettle();
    expect(
      identical(
        switcher,
        tester.widget<PageSwitcher>(find.byType(PageSwitcher)),
      ),
      isFalse,
      reason: 'the shell still rebuilds when a value it renders changes',
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('a groups snapshot notifies the state aspect exactly once', () async {
    // Both paths reach the groups helper: the map frame through the event
    // switch, the encoded bulk frame through the decoder callback. The helper
    // dispatches, so the switch must not dispatch again.
    await box.initialize();
    var notifications = 0;
    box.stateChanges.addListener(() => notifications++);
    events.add({
      'type': 'groups',
      'value': [
        {
          'id': 1,
          'tag': 'G',
          'selectedId': 2,
          'selected': 2,
          'items': <Object>[],
        },
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(notifications, 1);
    box.dispose();
  });

  test('log deltas retain existing records, evict old entries and keep pause snapshots intact', () async {
    await box.initialize();
    Json record(int id) => {
      'id': id,
      'level': 'Debug',
      'message': 'record $id',
    };
    Future<void> emit(Json value) async {
      events.add({'type': 'logs', 'value': value});
      await Future<void>.delayed(Duration.zero);
    }

    await emit({
      'reset': true,
      'firstId': 1,
      'defaultLogLevel': 'Info',
      'entries': [record(1), record(2)],
    });
    final paused = List<Json>.of(box.logs);
    await emit({
      'reset': false,
      'firstId': 2,
      'defaultLogLevel': 'Warn',
      'entries': [record(3)],
    });
    expect(box.logs.map((entry) => entry['id']), [2, 3]);
    expect(identical(box.logs.first, paused.last), isTrue);
    expect(paused.map((entry) => entry['id']), [1, 2]);
    expect(box.defaultLogLevel, 'Warn');
    await emit({
      'reset': false,
      'firstId': 2,
      'defaultLogLevel': 'Error',
      'entries': [],
    });
    expect(box.logs.map((entry) => entry['id']), [2, 3]);
    await emit({
      'reset': true,
      'firstId': null,
      'defaultLogLevel': null,
      'entries': [],
    });
    expect(box.logs, isEmpty);
    await emit({
      'reset': true,
      'firstId': 1,
      'defaultLogLevel': 'Trace',
      'entries': [record(1)],
    });
    expect(box.logs.single['id'], 1);
    expect(box.defaultLogLevel, 'Trace');
    box.dispose();
  });

  test('channel log deltas are not compared against kernel log ids', () async {
    await box.initialize();
    Json channel(int id) => {
      'id': id,
      'level': 'Info',
      'message': 'channel $id',
    };
    Future<void> emit(Json value) async {
      events.add({'type': 'logs', 'value': value});
      await Future<void>.delayed(Duration.zero);
    }

    // Lines from the FFI port (see BoxController._kernelLogIdBase), already in the list. The
    // controller owns the feed, so the seed arrives as one channel batch; the high ids are what
    // mark the rows as kernel-side, which is the property under test.
    await emit({
      'reset': true,
      'firstId': 1,
      'defaultLogLevel': 'Info',
      'entries': [
        for (var i = 0; i < 3; i++)
          {'id': 0x10000000 + i, 'level': 'Info', 'message': 'kernel $i'},
      ],
    });

    await emit({
      'reset': false,
      'firstId': 1,
      'defaultLogLevel': 'Info',
      'entries': [channel(1)],
    });
    // The kernel's high ids must not make the channel's own entry look older than the tail.
    expect(box.logs.map((entry) => entry['message']), [
      'channel 1',
      'kernel 0',
      'kernel 1',
      'kernel 2',
    ]);

    await emit({
      'reset': false,
      'firstId': 1,
      'defaultLogLevel': 'Info',
      'entries': [channel(2)],
    });
    expect(box.logs.map((entry) => entry['message']), contains('channel 2'));

    // A channel-side reset replaces the channel's window, not the kernel's lines.
    await emit({
      'reset': true,
      'firstId': 1,
      'defaultLogLevel': 'Info',
      'entries': [channel(1)],
    });
    expect(
      box.logs.where(
        (entry) => (entry['message'] as String).startsWith('kernel'),
      ),
      hasLength(3),
    );
    expect(
      box.logs.where(
        (entry) => (entry['message'] as String).startsWith('channel'),
      ),
      hasLength(1),
    );
    box.dispose();
  });

  test('the traffic window takes one sample a second and empties when the session ends', () async {
    await box.initialize();
    Future<void> emit(String type, Object value) async {
      events.add({'type': type, 'value': value});
      await Future<void>.delayed(Duration.zero);
    }

    await emit('dashboard', {'status': 'Started'});
    await emit('rates', {'upload': 100, 'download': 200});
    expect(box.uploadHistory, [100.0]);
    expect(box.downloadHistory, [200.0]);
    expect(box.sampleRevision, 1);
    // The channel's tick and the FFI status feed can both report the same second; that is one
    // sample, not two, or the half-minute window would only span fifteen seconds.
    await emit('rates', {'upload': 110, 'download': 210});
    expect(box.uploadHistory, [100.0]);
    expect(box.sampleRevision, 1);
    // The live figure still follows every push, even when the window does not grow.
    expect(box.rates['upload'], 110);
    await Future<void>.delayed(BoxController.trafficSampleGap);
    await emit('rates', {'upload': 120, 'download': 220});
    expect(box.uploadHistory, [100.0, 120.0]);
    expect(box.downloadHistory, [200.0, 220.0]);
    // Bettbox clears the window and the totals with the session, so the next start draws its own curve.
    await emit('dashboard', {
      ...box.dashboard,
      'status': 'Stopped',
      'uploadTotal': 0,
      'downloadTotal': 0,
    });
    expect(box.uploadHistory, isEmpty);
    expect(box.downloadHistory, isEmpty);
    expect(box.rates, isEmpty);
    box.dispose();
  });
}
