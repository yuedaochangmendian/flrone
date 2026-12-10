import 'dart:async';

import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/data/box_lifecycle.dart';
import 'package:flutter_test/flutter_test.dart';

/// The smallest kernel that still has a real broadcast event stream, a
/// connect counter and an observable `attached` bus — everything the lifecycle
/// unit reads. Everything else is a no-op.
class _FakeKernel implements KernelControl {
  final _events = StreamController<Map<String, dynamic>>.broadcast();

  Future<void> Function()? connectBehavior;
  int connectCalls = 0;
  int connectTimeoutMs = -1;
  ActionInvoker? attachedBus;
  bool ffi = true;
  bool disposed = false;

  void emit(Map<String, dynamic> event) => _events.add(event);

  @override
  Future<void> connect({Duration timeout = Duration.zero}) async {
    connectCalls++;
    connectTimeoutMs = timeout.inMilliseconds;
    final behavior = connectBehavior;
    if (behavior != null) await behavior();
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<void> startService() async {}
  @override
  Future<void> stopService() async {}
  @override
  Future<void> reloadService({String reason = 'reload'}) async {}
  @override
  Future<void> stopCoreFromHost() async {}
  @override
  Future<void> updateWifiState() async {}
  @override
  Future<Map<String, dynamic>> updateRuleSets() async => {};
  @override
  Future<void> setMode(String mode) async {}
  @override
  Future<void> onSelectionChanged() async {}
  @override
  bool get active => false;
  @override
  Map<String, dynamic> get dashboardSlice => const <String, dynamic>{};
  @override
  KernelPhase get kernelPhase => KernelPhase.idle;
  @override
  Duration? get uptime => null;
  @override
  bool get ffiMode => ffi;
  @override
  bool get driverReady => true;
  @override
  bool get remote => _remote;
  bool _remote = false;
  @override
  ActionInvoker? get attached => attachedBus;
  @override
  Stream<Map<String, dynamic>> get events => _events.stream;
  @override
  Future<void> setKernelLogsVisible(bool visible) async {}
  @override
  void dispose() {
    disposed = true;
    unawaited(_events.close());
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late StreamController<dynamic> events;
  late _FakeKernel kernel;
  final eventsReceived = <dynamic>[];
  final kernelEventsReceived = <Map<String, dynamic>>[];
  final errors = <Object>[];
  var connectFailures = 0;
  var rearmCalls = 0;
  final calls = <({String method, Object? args})>[];
  var disposedFlag = false;
  late BoxLifecycle unit;

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    kernel = _FakeKernel();
    eventsReceived.clear();
    kernelEventsReceived.clear();
    errors.clear();
    connectFailures = 0;
    rearmCalls = 0;
    calls.clear();
    disposedFlag = false;
    unit = BoxLifecycle(
      events: events.stream,
      kernel: () => kernel,
      isDisposed: () => disposedFlag,
      onEvent: eventsReceived.add,
      onKernelEvent: kernelEventsReceived.add,
      onError: errors.add,
      onConnectFailed: () => connectFailures++,
      rearmConnections: () async {
        rearmCalls++;
      },
      call: (method, [args]) async {
        calls.add((method: method, args: args));
        return null;
      },
    );
  });

  tearDown(() async {
    unit.dispose();
    await events.close();
    kernel.dispose();
  });

  test('start installs the listener before a failing connect and reports the failure', () async {
    kernel.connectBehavior = () async => throw StateError('not up yet');

    await unit.start();

    expect(connectFailures, 1);
    expect(errors, isEmpty);
    expect(unit.eventsAttached, isTrue);

    kernel.emit({'type': 'rates'});
    await pumpEventQueue();
    expect(kernelEventsReceived, [
      {'type': 'rates'},
    ]);
  });

  test('start rebuilds both subscriptions on a second call', () async {
    await unit.start();
    events.add({'type': 'dashboard'});
    await pumpEventQueue();
    expect(eventsReceived, hasLength(1));

    await unit.start();
    // The old subscription is cancelled; only the new one remains.
    events.add({'type': 'dashboard'});
    await pumpEventQueue();
    expect(eventsReceived, hasLength(2));

    kernel.emit({'type': 'rates'});
    await pumpEventQueue();
    expect(kernelEventsReceived, hasLength(1));
  });

  test('attach re-arms the feed unawaited and never blocks on it', () async {
    final rearmGate = Completer<void>();
    unit = BoxLifecycle(
      events: events.stream,
      kernel: () => kernel,
      isDisposed: () => disposedFlag,
      onEvent: eventsReceived.add,
      onKernelEvent: kernelEventsReceived.add,
      onError: errors.add,
      onConnectFailed: () => connectFailures++,
      rearmConnections: () => rearmGate.future,
      call: (method, [args]) async => null,
    );

    await unit.attach(timeout: BoxLifecycle.attachTimeout);

    expect(kernel.connectCalls, 1);
    expect(kernel.connectTimeoutMs, BoxLifecycle.attachTimeout.inMilliseconds);
    expect(unit.eventsAttached, isTrue);
    expect(rearmGate.isCompleted, isFalse, reason: 'rearm is fire-and-forget');
    rearmGate.complete();
    await pumpEventQueue();
  });

  test('reconnect is a no-op when attached, otherwise attaches and swallows errors', () async {
    await unit.start();
    expect(kernel.connectCalls, 1);

    // ffiMode true + listener installed: nothing to do.
    await unit.reconnect();
    expect(kernel.connectCalls, 1);

    // No listener: reconnect attaches.
    unit.dispose();
    // `dispose` cancels the kernel subscription; a fresh unit with the same
    // kernel starts with no listener and a failing connect that must be swallowed.
    unit = BoxLifecycle(
      events: events.stream,
      kernel: () => kernel,
      isDisposed: () => disposedFlag,
      onEvent: eventsReceived.add,
      onKernelEvent: kernelEventsReceived.add,
      onError: errors.add,
      onConnectFailed: () => connectFailures++,
      rearmConnections: () async {
        rearmCalls++;
      },
      call: (method, [args]) async => null,
    );
    kernel.connectBehavior = () async => throw StateError('still booting');
    await unit.reconnect();
    expect(kernel.connectCalls, 2);
    expect(connectFailures, 0, reason: 'reconnect failures are silent');
    expect(rearmCalls, 0, reason: 'a failed attach never re-arms the feed');
  });

  test('warm-up retries once and only for a remote kernel', () async {
    BoxLifecycle.attachRetryDelay = Duration.zero;
    addTearDown(
      () => BoxLifecycle.attachRetryDelay = const Duration(seconds: 3),
    );
    kernel._remote = true;
    kernel.connectBehavior = () async {
      if (kernel.connectCalls > 1) kernel.attachedBus = _FakeBus();
    };

    await unit.start();
    expect(kernel.connectCalls, 1);
    expect(kernel.attachedBus, isNull);

    await pumpEventQueue();
    expect(kernel.connectCalls, 2, reason: 'exactly one background retry');
    expect(kernel.attachedBus, isNotNull);
  });

  test('a second start shares the in-flight warm-up instead of stacking one', () async {
    BoxLifecycle.attachRetryDelay = const Duration(milliseconds: 20);
    addTearDown(
      () => BoxLifecycle.attachRetryDelay = const Duration(seconds: 3),
    );
    kernel._remote = true;
    kernel.connectBehavior = () async {
      if (kernel.connectCalls > 2) kernel.attachedBus = _FakeBus();
    };

    await unit.start();
    await unit.start();
    // Wait past the delay so the shared retry actually runs.
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await pumpEventQueue();

    // Two initial connects + exactly one shared retry. A second start while
    // the first warm-up is pending joins it instead of stacking another chain.
    expect(kernel.connectCalls, 3);
    expect(kernel.attachedBus, isNotNull);
  });

  test('dispose cancels subscriptions and drops later events', () async {
    await unit.start();
    unit.dispose();
    expect(unit.eventsAttached, isFalse);

    events.add({'type': 'dashboard'});
    kernel.emit({'type': 'rates'});
    await pumpEventQueue();

    expect(eventsReceived, isEmpty);
    expect(kernelEventsReceived, isEmpty);

    // Idempotent.
    unit.dispose();
  });

  test('warm-up checks disposal across the delay', () async {
    BoxLifecycle.attachRetryDelay = const Duration(milliseconds: 20);
    addTearDown(
      () => BoxLifecycle.attachRetryDelay = const Duration(seconds: 3),
    );
    kernel._remote = true;

    await unit.start();
    expect(kernel.connectCalls, 1);
    disposedFlag = true;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(kernel.connectCalls, 1, reason: 'no attach after disposal');
  });

  test(
    'setUiVisible is a fire-and-forget call with the right payload',
    () async {
      final gate = Completer<void>();
      unit = BoxLifecycle(
        events: events.stream,
        kernel: () => kernel,
        isDisposed: () => disposedFlag,
        onEvent: eventsReceived.add,
        onKernelEvent: kernelEventsReceived.add,
        onError: errors.add,
        onConnectFailed: () => connectFailures++,
        rearmConnections: () async {},
        call: (method, [args]) {
          calls.add((method: method, args: args));
          return gate.future;
        },
      );

      unit.setUiVisible(false);
      expect(calls, hasLength(1));
      expect(calls.single.method, 'ui.visible');
      expect(calls.single.args, equals({'visible': false}));
      gate.completeError(StateError('channel down'));
      await pumpEventQueue();
      expect(errors, isEmpty, reason: 'visibility errors are swallowed');
    },
  );
}

class _FakeBus implements ActionInvoker {
  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async => null as T;
}
