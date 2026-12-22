// Driver/service dashboard precedence and startup attach. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/services/boot_guard.dart';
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

  test('one producer per field: a channel frame carries no driver fields', () {
    final driver = <String, dynamic>{
      'status': 'Started',
      'startedAt': 1000,
      'uploadTotal': 4096,
      'downloadTotal': 8192,
      'connections': 7,
      'memory': 64,
      'goroutines': 12,
      'mode': 'rule',
      'selectedProfileName': 'A',
    };
    // In ffiMode the host omits the live fields: it has no service-side box to
    // measure them. A channel frame then writes only what it carries.
    final service = <String, dynamic>{
      'mode': 'global',
      'selectedProfileName': 'B',
    };
    final merged = BoxController.mergeDashboard(
      driver,
      service,
      fromDriver: false,
    );
    expect(merged['status'], 'Started');
    expect(merged['uploadTotal'], 4096);
    expect(merged['connections'], 7);
    // The channel still owns what it persists: the mode and the selected profile.
    expect(merged['mode'], 'global');
    expect(merged['selectedProfileName'], 'B');
    // A channel frame that does carry the live fields (bridge mode) lands
    // them; the keys it does not speak for keep the last driver word.
    final bridge = <String, dynamic>{
      'status': 'Stopped',
      'startedAt': 0,
      'mode': 'global',
    };
    final switched = BoxController.mergeDashboard(
      driver,
      bridge,
      fromDriver: false,
    );
    expect(switched['status'], 'Stopped');
    expect(switched['mode'], 'global');
    expect(switched['uploadTotal'], 4096, reason: 'not re-sent: keep');
  });

  test('the driver\'s own dashboard is never merged away', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    await box.initialize();
    box.debugDriverActive = true;

    box.handleEvent({
      'type': 'dashboard',
      'value': {'status': 'Started', 'uploadTotal': 4096, 'mode': 'rule'},
    }, fromDriver: true);
    expect(box.dashboard['status'], 'Started');
    expect(box.dashboard['uploadTotal'], 4096);

    // A second later the channel pushes a frame without the live fields (its
    // ffiMode wire). The driver's numbers must survive; the channel's own
    // fields still land.
    box.handleEvent({
      'type': 'dashboard',
      'value': {'mode': 'global'},
    });
    expect(box.dashboard['status'], 'Started');
    expect(box.dashboard['uploadTotal'], 4096);
    expect(box.dashboard['mode'], 'global');

    // The host emits no rates in ffiMode; a driver rate still lands.
    box.handleEvent({
      'type': 'rates',
      'value': {'upload': 1024, 'download': 2048},
    }, fromDriver: true);
    expect(box.rates['upload'], 1024);
  });

  test(
    'a driver dashboard event keeps the channel-owned selection and mode',
    () async {
      // The service engine's wire carries only its live fields (its host
      // snapshot is empty — ServiceBridgeClient.dashboard). Wholesale
      // replacement made selectedConfigurationId/mode flap between the two 1 Hz feeds:
      // the card's route stamp changed every other event and the egress probe
      // re-ran forever (the IP flicker).
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
        },
      );
      await box.initialize();
      box.debugDriverActive = true;

      box.handleEvent({
        'type': 'dashboard',
        'value': {
          'status': 'Stopped',
          'selectedProfileId': 7,
          'mode': 'global',
        },
      });
      box.handleEvent({
        'type': 'dashboard',
        'value': {'status': 'Started', 'startedAt': 1234, 'uploadTotal': 10},
      }, fromDriver: true);
      expect(box.dashboard['status'], 'Started');
      expect(box.dashboard['startedAt'], 1234);
      expect(box.dashboard['uploadTotal'], 10);
      expect(
        box.dashboard['selectedProfileId'],
        7,
        reason: 'the selection is channel-owned and must survive driver events',
      );
      expect(
        box.dashboard['mode'],
        'global',
        reason: 'the mode is channel-owned and must survive driver events',
      );
    },
  );

  test(
    'ready seeds the driver slice so the first frame has a status',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'version': 'test',
          'coreVersion': 'test',
          // The ffiMode wire: the channel carries none of the live fields.
          'dashboard': {'mode': 'rule', 'selectedProfileId': 7},
        },
      );
      final kernel = BoxFakeKernel()
        ..slice = {'status': 'Started', 'startedAt': 1234, 'uploadTotal': 4096};
      final seeded = BoxController(
        channel: channel,
        events: events.stream,
        kernelControl: kernel,
      );
      addTearDown(seeded.dispose);
      await seeded.initialize();
      expect(
        seeded.dashboard['status'],
        'Started',
        reason: 'the driver half comes from the driver, not the channel',
      );
      expect(seeded.dashboard['startedAt'], 1234);
      expect(seeded.dashboard['uploadTotal'], 4096);
      expect(seeded.dashboard['mode'], 'rule');
      expect(seeded.dashboard['selectedProfileId'], 7);
    },
  );

  test('a late kernel connect cannot leave driver events undelivered', () async {
    // The dead speed card: a connect that succeeded outside initialize (the
    // start call's own connect) left a live proxy with no event listener —
    // every driver event was dropped by the broadcast controller while
    // `active` still reported true. The listener must already exist when the
    // first connect fails, and attachKernel must deliver from any late connect.
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    final kernel = BoxFakeKernel()
      ..connectBehavior = () async =>
          throw StateError('the engine is still booting');
    final recovered = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(recovered.dispose);
    await recovered.initialize();
    expect(
      recovered.speedDiagnostics['eventsAttached'],
      isTrue,
      reason:
          'the listener must be installed even when the first connect fails',
    );

    // The start path connects later; every driver event must be delivered.
    kernel.connectBehavior = null;
    await recovered.attachKernel();
    kernel.emit({
      'type': 'rates',
      'value': {'upload': 1024, 'download': 2048},
    });
    await Future<void>.delayed(Duration.zero);
    expect(recovered.speedDiagnostics['events'], 1);
    expect(recovered.rates['upload'], 1024);
  });

  test('the startup attach retries once behind the engine prewarm window', () async {
    // A launch that beats the host's prewarm has no bus at initialize (the host
    // creates the engine 3 s after Application.onCreate). The background retry
    // attaches, so Routing normally opens onto a ready bus — and attaching is
    // not starting: nothing on this path may start the tunnel.
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    BoxController.kernelAttachRetryDelay = Duration.zero;
    addTearDown(
      () => BoxController.kernelAttachRetryDelay = const Duration(seconds: 3),
    );
    final bus = BoxFakeBus();
    final kernel = BoxFakeKernel(remote: true);
    kernel.connectBehavior = () async {
      // The prewarmed engine answers from the second attempt on.
      if (kernel.connectCalls > 1) kernel.attachedBus = bus;
    };
    final warm = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(warm.dispose);

    await warm.initialize();
    expect(
      kernel.attached,
      isNull,
      reason: 'the first attempt ran before the prewarm',
    );

    // The zero delay stands in for the real prewarm wait.
    await pumpEventQueue();

    expect(kernel.connectCalls, 2, reason: 'exactly one retry');
    expect(kernel.attached, same(bus));
    expect(
      kernel.startCalls,
      0,
      reason: 'attaching must never start the tunnel',
    );
  });

  test('an unanswered start rethrows; a refusal answers false', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
      },
    );
    final kernel = BoxFakeKernel();
    final box = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: kernel,
    );
    addTearDown(box.dispose);
    await box.initialize();

    // No answer: the start card keeps its optimistic shape and the heartbeat
    // recovery converges, so the failure must reach it as a throw.
    kernel.startBehavior = () async => throw const KernelProxyException(
      'the kernel service did not answer "start"',
      unanswered: true,
    );
    await expectLater(
      box.serviceStart(),
      throwsA(isA<KernelProxyException>()),
      reason: 'an unanswered start must not be flattened into a refusal',
    );

    // A refusal keeps the old contract: reported, answered false, rolled back.
    kernel.startBehavior = () async =>
        throw const KernelProxyException('the profile is gone');
    expect(await box.serviceStart(), isFalse);
  });

  test(
    'restartApp records the attempt before the host restarts the process',
    () async {
      final calls = <String>[];
      var preferences = <String, dynamic>{};
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        switch (call.method) {
          case 'ready':
            return {
              'version': 'test',
              'coreVersion': 'test',
              'dashboard': {'status': 'Running', 'selectedProfileId': 3},
              'preferences': Map<String, dynamic>.from(preferences),
            };
          case 'preferences.set':
            final value = (call.arguments as Map)['value'] as Map;
            preferences = {...preferences, ...Map<String, dynamic>.from(value)};
            return preferences;
          case 'app.restart':
            final record = BootRecord.fromJson(
              preferences[BootGuard.preferenceKey],
            );
            expect(
              record?.stage,
              BootStage.restarting,
              reason:
                  'the deliberate relaunch is recorded before the process dies',
            );
            expect(
              record?.profileId,
              3,
              reason: 'the running profile is the one to gate',
            );
            return true;
        }
        return null;
      });

      final box = BoxController(channel: channel, events: events.stream);
      addTearDown(box.dispose);
      await box.initialize();

      expect(await box.restartApp(), isTrue);
      expect(calls.last, 'app.restart');
      expect(
        BootRecord.fromJson(preferences[BootGuard.preferenceKey])?.stage,
        BootStage.restarting,
        reason: 'the marker stays until the next launch reports itself running',
      );
    },
  );
}
