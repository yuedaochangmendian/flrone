// Transport/action fakes and wire helpers shared by the box_* suites.

import 'dart:async';

import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flutter/services.dart';

/// A bulk feed's wire shape: one StandardMessageCodec message in a byte array
/// (`FlronePlatformBridge.emitBulk` / `BulkWire`).
Uint8List codecBytes(Object? value) {
  final data = const StandardMessageCodec().encodeMessage(value)!;
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

// Lets the bulk lane's queued decode run: `_enqueueBulk` chains on a Future, so the field
// is settled one event-loop turn after `handleEvent`, not inside it.
Future<void> bulkSettled() =>
    Future<void>.delayed(const Duration(milliseconds: 1));

/// A transport-level fake: [connect] is scriptable so the "engine still
/// booting" window can be simulated; events arrive through [emit].
class BoxFakeKernel implements KernelControl {
  BoxFakeKernel({this.remote = false});

  final _controller = StreamController<Map<String, dynamic>>.broadcast();
  Future<void> Function()? connectBehavior;

  /// How many times [connect] ran, so the startup warm-up's one retry is
  /// observable.
  int connectCalls = 0;

  /// How many times [startService] ran: attaching must never start the box.
  int startCalls = 0;

  /// The bus a successful connect publishes (the proxy's `attached`).
  ActionInvoker? attachedBus;

  void emit(Map<String, dynamic> event) => _controller.add(event);

  @override
  Future<void> connect({Duration timeout = Duration.zero}) async {
    connectCalls++;
    final behavior = connectBehavior;
    if (behavior != null) await behavior();
  }

  @override
  Future<void> initialize() async {}
  @override
  Future<void> startService() async {
    startCalls++;
    final behavior = startBehavior;
    if (behavior != null) await behavior();
  }

  /// Scriptable start failure, for the answered/unanswered split.
  Future<void> Function()? startBehavior;
  @override
  Future<void> stopService() async {}
  @override
  Future<void> setKernelLogsVisible(bool visible) async {}
  @override
  Future<void> reloadService({String reason = 'reload'}) async {}
  @override
  Future<void> stopCoreFromHost() async {}
  @override
  Future<void> updateWifiState() async {}

  /// The manual rule-set refetch a resource update asks for; a test scripts the
  /// answer (or throws) to drive the failure split.
  Future<Map<String, dynamic>> Function()? updateRuleSetsBehavior;
  int updateRuleSetsCalls = 0;
  @override
  Future<Map<String, dynamic>> updateRuleSets() async {
    updateRuleSetsCalls++;
    final behavior = updateRuleSetsBehavior;
    if (behavior != null) return behavior();
    return const {'updated': 0, 'error': ''};
  }

  /// Scriptable mode-switch failure, for the memory rollback split.
  Future<void> Function(String mode)? setModeBehavior;

  /// The modes [setMode] was asked for, in order.
  final List<String> modeCalls = [];
  @override
  Future<void> setMode(String mode) async {
    modeCalls.add(mode);
    final behavior = setModeBehavior;
    if (behavior != null) await behavior(mode);
  }

  int selectionCalls = 0;
  @override
  Future<void> onSelectionChanged() async {
    selectionCalls++;
  }

  @override
  bool get active => false;

  /// The slice a driver-attached fake publishes; empty by default so a fake
  /// that emits no dashboard leaves the channel authoritative.
  Map<String, dynamic> slice = const <String, dynamic>{};
  @override
  Map<String, dynamic> get dashboardSlice => slice;
  @override
  KernelPhase get kernelPhase => KernelPhase.idle;
  @override
  Duration? get uptime => null;
  @override
  bool get ffiMode => true;
  @override
  bool get driverReady => true;
  @override
  final bool remote;
  @override
  ActionInvoker? get attached => attachedBus;
  @override
  Stream<Map<String, dynamic>> get events => _controller.stream;
  @override
  void dispose() {
    unawaited(_controller.close());
  }
}

/// An action bus that answers one scripted reply and records what it was asked.
class BoxSelectionBus implements ActionInvoker {
  BoxSelectionBus(this.reply);

  Object? reply;
  final methods = <ActionMethod>[];
  final payloads = <Object?>[];

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    methods.add(method);
    payloads.add(data);
    return reply as T;
  }
}

/// An action bus that never answers: the caller classifies it as unanswered.
class BoxThrowingBus implements ActionInvoker {
  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async => throw StateError('the action bus is down');
}

/// An action bus that answers the native route object and nothing else.
class BoxFakeBus implements ActionInvoker {
  final calls = <ActionMethod>[];

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(method);
    final Object? answer = method == ActionMethod.getRouteObject
        ? <String, Object?>{
            'route': const <String, Object?>{},
            'version': 0,
            'etag': '',
          }
        : null;
    return answer as T;
  }
}
