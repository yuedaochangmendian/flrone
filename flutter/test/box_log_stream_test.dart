// Kernel log stream levels, bursts and bulk frames. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_fakes.dart';
import 'support/box_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = boxTestChannel;
  final harness = BoxHarness();
  late StreamController<dynamic> events;
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    harness.start();
    events = harness.events;
    messenger = harness.messenger;
  });
  tearDown(harness.stop);

  testWidgets('FFI kernel logs use sing-box levels and the recording floor', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
          'settings': {'logLevel': 'warn'},
        };
      }
      return <String, dynamic>{};
    });
    final kernel = BoxFakeKernel();
    final logBox = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(logBox.dispose);
    await logBox.initialize();

    kernel.emit({
      'type': 'kernelLog',
      'value': {'level': 5, 'message': 'debug line'},
    });
    kernel.emit({
      'type': 'kernelLog',
      'value': {'level': 2, 'message': 'error line'},
    });
    await tester.idle();
    await tester.pump(
      BoxController.kernelLogBatchWindow + const Duration(milliseconds: 1),
    );

    expect(logBox.logs, hasLength(1));
    expect(logBox.logs.single['level'], 'error');
    expect(logBox.logs.single['message'], 'error line');
    expect(logBox.logs.single['seq'], 1);
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 1),
    );
  });

  testWidgets('a kernel log burst is merged once and keeps the newest window', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
        };
      }
      return <String, dynamic>{};
    });
    final kernel = BoxFakeKernel();
    final logBox = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(logBox.dispose);
    await logBox.initialize();
    var notified = 0;
    logBox.addListener(() => notified++);

    final total = BoxController.maxLogLength + 50;
    for (var i = 0; i < total; i++) {
      kernel.emit({
        'type': 'kernelLog',
        'value': {'level': 2, 'message': 'line $i'},
      });
    }
    await tester.idle();
    await tester.pump(
      BoxController.kernelLogBatchWindow + const Duration(milliseconds: 1),
    );

    expect(logBox.logs, hasLength(BoxController.maxLogLength));
    expect(logBox.logs.first['message'], 'line 50');
    expect(logBox.logs.last['message'], 'line ${total - 1}');
    expect(
      logBox.logs.map((entry) => (entry['seq'] as num).toInt()),
      orderedEquals([
        for (var i = 0; i < BoxController.maxLogLength; i++) 51 + i,
      ]),
    );
    expect(
      notified,
      0,
      reason: 'the public notification still waits for its batch window',
    );

    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 1),
    );
    expect(notified, 1);
  });

  testWidgets('a batched kernel log event keeps every line in arrival order', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
          'settings': {'logLevel': 'warn'},
        };
      }
      return <String, dynamic>{};
    });
    final kernel = BoxFakeKernel();
    final logBox = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(logBox.dispose);
    await logBox.initialize();

    kernel.emit({
      'type': 'kernelLogs',
      'value': [
        {'level': 2, 'message': 'first'},
        {'level': 2, 'message': 'second'},
      ],
    });
    await tester.idle();
    await tester.pump(
      BoxController.kernelLogBatchWindow + const Duration(milliseconds: 1),
    );

    expect(
      logBox.logs.map((entry) => entry['message']),
      orderedEquals(['first', 'second']),
    );
    expect(
      logBox.logs.map((entry) => (entry['seq'] as num).toInt()),
      orderedEquals([1, 2]),
    );
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 1),
    );
  });

  testWidgets(
    'a byte payload decodes in one pass and a reset replaces the kernel tail',
    (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
            'settings': {'logLevel': 'warn'},
          };
        }
        return <String, dynamic>{};
      });
      final kernel = BoxFakeKernel();
      final logBox = BoxController(
        channel: channel,
        events: events.stream,
        kernelControl: kernel,
      );
      addTearDown(logBox.dispose);
      await logBox.initialize();

      // The service engine's wire: one string, `receivedAt \t level \t message` per line.
      kernel.emit({
        'type': 'kernelLogs',
        'value': {
          'payload': '1000\tinfo\tinfo is below the floor\n2000\terror\tfirst',
          'reset': false,
        },
      });
      await tester.idle();
      expect(logBox.logs.map((entry) => entry['message']), ['first']);
      // The worker's arrival instant rides the payload instead of being re-stamped here.
      expect(logBox.logs.single['receivedAt'], 2000);

      kernel.emit({
        'type': 'kernelLogs',
        'value': {'payload': '3000\terror\tsecond', 'reset': true},
      });
      await tester.idle();
      // A reset is the ring snapshot the service replays when the log screen opens.
      expect(logBox.logs.map((entry) => entry['message']), ['second']);
      await tester.pump(
        BoxController.batchWindow + const Duration(milliseconds: 1),
      );
    },
  );

  testWidgets('a bulk feed arrives encoded and lands in the same state', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
        };
      }
      return <String, dynamic>{};
    });
    final kernel = BoxFakeKernel();
    final bulkBox = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(bulkBox.dispose);
    await bulkBox.initialize();

    kernel.emit({
      'type': 'connections',
      'value': codecBytes([
        {'id': '1', 'network': 'tcp', 'uploadTotal': 10},
      ]),
    });
    kernel.emit({
      'type': 'logcat',
      'value': codecBytes({
        'entries': [
          {'id': 1, 'level': 'info', 'message': 'first'},
          {'id': 2, 'level': 'warn', 'message': 'second'},
        ],
        'reset': true,
      }),
    });
    await tester.pump();
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 1),
    );
    expect(bulkBox.connections.single['id'], '1');
    expect(bulkBox.logcat.map((entry) => entry['message']), [
      'first',
      'second',
    ]);
    expect(bulkBox.logcat.map((entry) => entry['seq']), [1, 2]);
  });
}
