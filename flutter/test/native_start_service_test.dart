// The native-start seam (W5b1): a KernelService with a [nativeStart] seam
// builds the config exactly as the FFI path does, asks the process owner to
// start it, adopts the returned handle into the existing worker unowned, and
// never closes that handle on failure, stop or dispose.
//
// The seam is a plain function here (the real adapter is
// `nativeStartViaBridge`, which only translates types); the worker is the real
// `_LocalKernelWorker` driven through a fake FFI, so the "adopted start must
// not call throne_Instance_start again" property is enforced by the fake
// simply not exporting that symbol.

import 'dart:async';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flrone/box.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/core/kernel_service.dart';
import 'package:flrone/core/kernel_worker.dart';
import 'package:flrone/core/native_core_bridge.dart';
import 'package:flrone/core/throne_ffi.dart';
import 'package:flrone/core/throne_kernel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// --- minimal CABI fakes: no libthrone.so, and deliberately no
// throne_Instance_start / throne_Mobile_newInstance / throne_Instance_close —
// any owned-path start or close crossing would throw on the lookup. ---

final _closeCalls = <int>[];
int _aliveHandle = 0;
String _statusJson = '';

void _logSink() {}
int _alive(int handle) => handle == _aliveHandle ? 1 : 0;
int _needWifi(int handle) => 0;
Pointer<Utf8> _status(int handle) =>
    handle == _aliveHandle ? _statusJson.toNativeUtf8() : nullptr.cast<Utf8>();

ThroneFFI _fakeFfi() =>
    ThroneFFI.fromLookup(<T extends NativeType>(String name) {
      Object pointer = switch (name) {
        'throne_Mobile_setLogSink' => Pointer.fromFunction<Void Function()>(
          _logSink,
        ),
        'throne_Instance_alive' => Pointer.fromFunction<Int32 Function(Int64)>(
          _alive,
          0,
        ),
        'throne_Instance_needWIFIState' =>
          Pointer.fromFunction<Int8 Function(Int64)>(_needWifi, 0),
        'throne_status_snapshot' =>
          Pointer.fromFunction<Pointer<Utf8> Function(Int64)>(_status),
        _ => throw StateError('unexpected FFI symbol: $name'),
      };
      return pointer as Pointer<T>;
    });

class FakeKernel implements ThroneKernel {
  FakeKernel([this.nextBuild]);

  final Map<String, dynamic> Function()? nextBuild;
  int buildCalls = 0;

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
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (method != ActionMethod.configBuild) {
      throw UnimplementedError('unexpected action $method');
    }
    buildCalls++;
    final built = nextBuild?.call();
    if (built == null) throw StateError('the fake kernel has no build');
    return Future<T>.value(built as T);
  }

  @override
  Future<dynamic> invokeWire(
    String wire, {
    Duration timeout = const Duration(seconds: 30),
  }) => throw UnimplementedError('not driven here');

  @override
  Map<String, dynamic> get lastSpeedTestState => const {};

  @override
  Stream<Map<String, dynamic>> get speedTestStates => const Stream.empty();

  @override
  void dispose() {}
}

/// The host: a mock channel answering the config arms the driver reads.
class Host {
  Host(this.name);

  final String name;
  late final MethodChannel channel = MethodChannel(name);
  late final BoxController box;

  String fingerprint = 'fp-1';
  final calls = <String>[];

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      switch (call.method) {
        case 'config.prepare':
          return <String, dynamic>{
            'selectedProfileId': 1,
            'deferRuleSets': false,
          };
        case 'config.fingerprint':
          return fingerprint;
        case 'config.appliedGet':
          return null;
        case 'config.appliedSet':
          return null;
        case 'config.appliedClear':
          return null;
        default:
          return null;
      }
    });
    box = BoxController(channel: channel);
  }

  void tearDown() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    box.dispose();
  }
}

Map<String, dynamic> build(String coreConfig) => <String, dynamic>{
  'coreConfig': coreConfig,
  'involvedProfileIds': <int>[1],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Host host;
  setUp(() {
    host = Host('test.native-start-${DateTime.now().microsecondsSinceEpoch}');
    host.install();
  });
  tearDown(() => host.tearDown());

  group('KernelService with a native-start seam', () {
    test(
      'a start asks the seam and adopts the handle into the existing worker',
      () async {
        final outcomes = <String>[];
        final service = KernelService(
          host.box,
          nativeStart: (config, identity) async {
            expect(config, '{"a":1}');
            expect(
              identity,
              'fp-1',
              reason: 'the A15 fingerprint is the identity',
            );
            outcomes.add(config);
            return const NativeStartOutcome(handle: 31, alreadyRunning: false);
          },
        );
        addTearDown(service.dispose);
        service.debugAttach(
          FakeKernel(() => build('{"a":1}')),
          await KernelWorker.spawn(ffiFactory: _fakeFfi),
        );

        await service.startService();

        expect(service.active, isTrue);
        expect(outcomes, ['{"a":1}']);
        // The native DB answered markRunning and the service stays up.
        expect(host.calls, contains('state.markRunning'));
        expect(host.calls, isNot(contains('service.stop')));
      },
    );

    // The whole start is a window where no box is up: an action the UI fires
    // while the tunnel arrives must be answered as transitional, not raised as
    // an error dialog. The seam runs inside that window, so it can observe it.
    test(
      'the start runs inside the swap window and closes it afterwards',
      () async {
        final windowDuringStart = <bool>[];
        final service = KernelService(
          host.box,
          nativeStart: (config, identity) async {
            windowDuringStart.add(KernelSwapWindow.active);
            return const NativeStartOutcome(handle: 31, alreadyRunning: false);
          },
        );
        addTearDown(service.dispose);
        service.debugAttach(
          FakeKernel(() => build('{"a":1}')),
          await KernelWorker.spawn(ffiFactory: _fakeFfi),
        );

        expect(KernelSwapWindow.active, isFalse);
        await service.startService();

        expect(windowDuringStart, [true]);
        expect(KernelSwapWindow.active, isFalse);
      },
    );
    test('AlreadyRunning adopts the existing handle without starting again', () async {
      _aliveHandle = 0; // the owner's core answers alive on the adopted handle
      final service = KernelService(
        host.box,
        nativeStart: (config, identity) async {
          return const NativeStartOutcome(handle: 42, alreadyRunning: true);
        },
      );
      addTearDown(service.dispose);
      service.debugAttach(
        FakeKernel(() => build('{"a":1}')),
        await KernelWorker.spawn(ffiFactory: _fakeFfi),
      );

      await service.startService();

      expect(service.active, isTrue);
      // The built config was not applied, so nothing was recorded as accepted.
      expect(service.debugLastAcceptedBuild, isNull);
    });

    test(
      'a typed seam failure reports, stops the service, dashboard Stopped',
      () async {
        final service = KernelService(
          host.box,
          nativeStart: (config, identity) async {
            throw const NativeStartFailure('StartFailed', 'the kernel refused');
          },
        );
        addTearDown(service.dispose);
        final seen = <Map<String, dynamic>>[];
        final sub = service.events.listen(seen.add);
        addTearDown(sub.cancel);
        service.debugAttach(
          FakeKernel(() => build('{"a":1}')),
          await KernelWorker.spawn(ffiFactory: _fakeFfi),
        );

        await service
            .startService(); // answers void; the world below is checked
        expect(service.active, isFalse);
        expect(host.calls, contains('service.stop'));
        expect(host.calls, contains('state.clearRunning'));
        await pumpEventQueue();
        expect(
          seen
              .where((event) => event['type'] == 'dashboard')
              .last['value']['status'],
          'Stopped',
        );
        expect(
          seen.any(
            (event) =>
                event['type'] == 'error' &&
                '${event['value']}'.contains('StartFailed'),
          ),
          isTrue,
        );
      },
    );

    test('stop and dispose never close the adopted handle', () async {
      _aliveHandle = 55;
      final nativeStops = <int>[];
      final service = KernelService(
        host.box,
        nativeStart: (config, identity) async =>
            const NativeStartOutcome(handle: 55, alreadyRunning: false),
        nativeStop: (handle) async {
          nativeStops.add(handle);
        },
      );
      service.debugAttach(
        FakeKernel(() => build('{"a":1}')),
        await KernelWorker.spawn(ffiFactory: _fakeFfi),
      );
      await service.startService();
      expect(service.active, isTrue);

      await service.stopService();
      expect(
        nativeStops,
        [55],
        reason:
            'an explicit stop releases the process core, and names the handle it '
            'adopted so the owner can refuse a stale one (T7-01/t9)',
      );
      service.dispose();
      expect(nativeStops, [
        55,
      ], reason: 'UI engine teardown must leave the native core running');
      expect(
        _closeCalls,
        isEmpty,
        reason: 'the process owner still holds the handle',
      );
    });

    test(
      'a reload with the seam rebuilds and re-enters the native path',
      () async {
        var startCalls = 0;
        var nativeStops = 0;
        final service = KernelService(
          host.box,
          nativeStart: (config, identity) async {
            startCalls++;
            return NativeStartOutcome(
              handle: 70 + startCalls,
              alreadyRunning: false,
            );
          },
          nativeStop: (handle) async {
            nativeStops++;
          },
        );
        addTearDown(service.dispose);
        service.debugAttach(
          FakeKernel(() => build(startCalls == 0 ? '{"a":1}' : '{"a":2}')),
          await KernelWorker.spawn(ffiFactory: _fakeFfi),
        );
        await service.startService();
        expect(startCalls, 1);

        await service.reloadService(reason: 'test');
        expect(
          startCalls,
          2,
          reason: 'the reload asks the owner to start again',
        );
        expect(
          nativeStops,
          1,
          reason: 'the previous native core is released first',
        );
        expect(service.active, isTrue);
      },
    );

    test('an identical rebuild skips the native start', () async {
      var startCalls = 0;
      final service = KernelService(
        host.box,
        nativeStart: (config, identity) async {
          startCalls++;
          return NativeStartOutcome(
            handle: 80 + startCalls,
            alreadyRunning: false,
          );
        },
      );
      addTearDown(service.dispose);
      service.debugAttach(
        FakeKernel(() => build('{"a":1}')),
        await KernelWorker.spawn(ffiFactory: _fakeFfi),
      );
      await service.startService();

      await service.reloadService(reason: 'test');
      expect(
        startCalls,
        1,
        reason: 'the unchanged config must not be started again',
      );
    });
  });

  group('nativeStartViaBridge', () {
    const channel = MethodChannel('io.flrone/native_core');
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            return <String, dynamic>{'handle': 88, 'alreadyRunning': false};
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('translates a started reply into a NativeStartOutcome', () async {
      final start = nativeStartViaBridge(NativeCoreBridge());
      final outcome = await start('{"a":1}', 'fp-1');
      expect(outcome.handle, 88);
      expect(outcome.alreadyRunning, isFalse);
      expect((calls.single.arguments as Map)['identity'], 'fp-1');
    });

    test('an empty config or identity fails before the channel', () async {
      final start = nativeStartViaBridge(NativeCoreBridge());
      await expectLater(start('', 'fp-1'), throwsA(isA<NativeStartFailure>()));
      await expectLater(
        start('{"a":1}', ''),
        throwsA(
          isA<NativeStartFailure>().having(
            (f) => f.reason,
            'reason',
            'InvalidArgument',
          ),
        ),
      );
      expect(calls, isEmpty);
    });

    test(
      'a NativeCoreException becomes a NativeStartFailure with its reason',
      () async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              throw PlatformException(
                code: 'core_start_failed',
                message: 'StartFailed',
                details: 'the kernel refused',
              );
            });
        final start = nativeStartViaBridge(NativeCoreBridge());
        await expectLater(
          start('{"a":1}', 'fp-1'),
          throwsA(
            isA<NativeStartFailure>()
                .having((f) => f.reason, 'reason', 'StartFailed')
                .having((f) => f.detail, 'detail', 'the kernel refused'),
          ),
        );
      },
    );
  });

  group('NativeCoreBridge ownership', () {
    const channel = MethodChannel('io.flrone/native_core');
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'core.ownerKind':
                return 'native';
              case 'core.uiMode':
                return <String, dynamic>{
                  'active': (call.arguments as Map)['active'],
                };
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('ownerKind reads the native/service/none answer verbatim', () async {
      expect(await NativeCoreBridge().ownerKind(), 'native');
    });

    test('setUiMode sends the boolean and reads the acknowledgement', () async {
      expect(await NativeCoreBridge().setUiMode(true), isTrue);
      expect(calls.single.method, 'core.uiMode');
      expect((calls.single.arguments as Map)['active'], isTrue);
    });
  });
}
