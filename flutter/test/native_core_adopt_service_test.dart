// Focused service-level adoption contract: an already-running handle is
// adopted without creating, starting or releasing it, and the UI's stop/dispose
// leaves the process-owned handle alone.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/core/kernel_service.dart';
import 'package:flrone/core/kernel_worker.dart';
import 'package:flrone/core/throne_ffi.dart';
import 'package:flrone/core/throne_kernel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKernel implements ThroneKernel {
  @override
  final Stream<BridgeEvent> events = const Stream.empty();

  @override
  Stream<BridgeEvent> get logs => const Stream.empty();

  @override
  ThroneFFI get ffi => throw UnimplementedError('no FFI in this test');

  @override
  ReplyPort openReply() =>
      throw UnimplementedError('no reply port in this test');

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = actionTimeout,
  }) async => throw UnimplementedError('no action in this test');

  @override
  Future<dynamic> invokeWire(String wire, {Duration timeout = actionTimeout}) =>
      throw UnimplementedError('no action in this test');

  @override
  Map<String, dynamic> get lastSpeedTestState => const {};

  @override
  Stream<Map<String, dynamic>> get speedTestStates => const Stream.empty();

  @override
  void dispose() {}
}

class _FakeWorker implements KernelWorker {
  _FakeWorker({required this.ownsHandle});

  // The interface has no ownsHandle member; this field only documents the
  // fake's role for the test.
  final bool ownsHandle;

  final calls = <String>[];
  final _events = StreamController<WorkerEvent>.broadcast();

  @override
  Stream<WorkerEvent> get events => _events.stream;

  @override
  Future<int> createInstance(Map<String, dynamic> built) async {
    calls.add('createInstance');
    return 1;
  }

  @override
  Future<void> start() async => calls.add('start');

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> adoptHandle(int handle, {required bool ownsHandle}) async =>
      calls.add('adoptHandle:$handle');

  @override
  Future<void> setHeartbeat(bool enabled) async =>
      calls.add('setHeartbeat:$enabled');

  @override
  Future<bool> needWifiState() async => false;

  @override
  Future<void> updateWifiState() async {}

  @override
  Future<Map<String, dynamic>?> updateRuleSets() async => null;

  @override
  Future<void> dispose() async => calls.add('dispose');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('KernelService.adopt keeps an unowned handle through stop and dispose', () async {
    const channel = MethodChannel('test.native-adopt');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async => null);

    final host = BoxController(channel: channel);
    final service = KernelService(host);
    final worker = _FakeWorker(ownsHandle: false);
    final adopted = await service.adopt(
      4242,
      ownsHandle: false,
      kernel: _FakeKernel(),
      worker: worker,
    );

    expect(adopted, isTrue);
    expect(service.ffiMode, isTrue);
    expect(service.active, isTrue);
    expect(worker.calls, contains('setHeartbeat:true'));
    expect(worker.calls, isNot(contains('createInstance')));
    // start() is an adopted no-op but still goes through the normal worker API.
    expect(worker.calls, contains('start'));

    await service.stopService();
    expect(service.active, isFalse);
    expect(worker.calls, contains('stop'));
    expect(worker.calls, isNot(contains('createInstance')));

    service.dispose();
    expect(worker.calls, contains('dispose'));
    // A second adopt after dispose is refused; no stale handle is revived.
    expect(
      await service.adopt(
        4242,
        ownsHandle: false,
        kernel: _FakeKernel(),
        worker: _FakeWorker(ownsHandle: false),
      ),
      isFalse,
    );
  });

  test(
    'KernelService.adopt refuses a reused driver without touching the worker',
    () async {
      const channel = MethodChannel('test.native-adopt-2');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      messenger.setMockMethodCallHandler(channel, (call) async => null);
      final service = KernelService(BoxController(channel: channel));
      final first = _FakeWorker(ownsHandle: false);
      expect(
        await service.adopt(
          1,
          ownsHandle: false,
          kernel: _FakeKernel(),
          worker: first,
        ),
        isTrue,
      );
      final second = _FakeWorker(ownsHandle: false);
      expect(
        await service.adopt(
          2,
          ownsHandle: false,
          kernel: _FakeKernel(),
          worker: second,
        ),
        isFalse,
      );
      expect(second.calls, isEmpty);
      service.dispose();
    },
  );
}
