// Controller startup, hand-off and queued imports. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_fakes.dart';
import 'support/box_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = boxTestChannel;
  final harness = BoxHarness();
  late BoxController box;
  late StreamController<dynamic> events;
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    harness.start();
    box = harness.box;
    events = harness.events;
    messenger = harness.messenger;
  });
  tearDown(harness.stop);

  test('native startup failure is recoverable', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'startup', message: 'configuration error');
    });
    await box.initialize();
    expect(box.ready, false);
    expect(box.startupError, 'configuration error');
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    await box.initialize();
    expect(box.ready, true);
    expect(box.startupError, null);
  });

  test('service state comes from the active core', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    await box.initialize();
    expect(box.running, false);
    events.add({
      'type': 'dashboard',
      'value': {
        'remote': 'server',
        'remoteConnected': true,
        'status': 'Stopped',
        'modes': ['rule'],
      },
    });
    await Future<void>.delayed(Duration.zero);
    expect(box.running, true);
    expect(box.dashboard['modes'], ['rule']);
    events.add({
      'type': 'dashboard',
      'value': {'status': 'Stopped', 'modes': []},
    });
    await Future<void>.delayed(Duration.zero);
    expect(box.running, false);
    expect(box.dashboard['modes'], isEmpty);
  });

  // t13/T7-06: the service hands an automatic start it cannot build itself to the UI engine. The
  // three paths the hand-off must serve: the UI is online (it starts the core), the UI's start
  // fails (the failure is reported, never thrown into the event loop), and there is no UI-side
  // request at all (an unknown/older event leaves the core alone).

  test('a serviceStartWanted event runs the UI engine own start', () async {
    final kernel = BoxFakeKernel();
    final live = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(live.dispose);

    live.handleEvent({'type': 'serviceStartWanted', 'value': true});
    await pumpEventQueue();

    expect(
      kernel.startCalls,
      1,
      reason: 'the hand-off is answered by KernelControl.startService',
    );
  });

  test('a failed hand-off start is reported, not thrown', () async {
    final kernel = BoxFakeKernel();
    kernel.startBehavior = () async => throw StateError('no usable config');
    final live = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(live.dispose);
    final messages = <String>[];
    final subscription = live.messageEvents.listen(
      (event) => messages.add(event.text),
    );
    addTearDown(subscription.cancel);

    live.handleEvent({'type': 'serviceStartWanted', 'value': true});
    await pumpEventQueue();

    expect(kernel.startCalls, 1);
    expect(
      messages.join('\n'),
      contains('no usable config'),
      reason: 'the service is waiting on this start; silence would leave it to fail closed',
    );
  });

  test('an unrelated event does not start the core', () async {
    final kernel = BoxFakeKernel();
    final live = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(live.dispose);

    // An older host has no start channel; its reload event must not turn into a start, and an
    // unknown type is ignored rather than parsed as one.
    live.handleEvent({'type': 'serviceReload', 'value': true});
    live.handleEvent({'type': 'serviceStartAccepted', 'value': true});
    await pumpEventQueue();

    expect(kernel.startCalls, 0);
  });

  test('ruleSets event sets state and notifies watchers', () {
    var notified = 0;
    box.addListener(() => notified++);

    box.handleEvent({
      'type': 'ruleSets',
      'value': {'updated': 5, 'error': '', 'at': 1700000000000},
    });
    expect(box.ruleSetsStatus['updated'], 5);
    expect(box.ruleSetsStatus['error'], '');
    expect(box.ruleSetsStatus['at'], 1700000000000);
    expect(notified, 1, reason: 'a ruleSets event dispatches its own aspect');

    // A later attempt replaces the whole status, including the error text.
    box.handleEvent({
      'type': 'ruleSets',
      'value': {'updated': 2, 'error': 'timeout', 'at': 1700000060000},
    });
    expect(box.ruleSetsStatus['updated'], 2);
    expect(box.ruleSetsStatus['error'], 'timeout');
    expect(notified, 2);
  });

  test('imports received before the home route mounts stay queued', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'intent.take'
          ? 'sing-box://import-remote-profile?url=https%3A%2F%2Fexample.org%2Fconfig.json'
          : {
              'version': 'test',
              'coreVersion': 'test',
              'dashboard': {'status': 'Stopped'},
            },
    );
    await box.initialize();
    events.add({'type': 'intentAvailable', 'value': true});
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    expect(box.pendingIntents.single, startsWith('sing-box://'));
  });
}
