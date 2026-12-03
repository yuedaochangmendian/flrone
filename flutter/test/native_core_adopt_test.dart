import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flrone/core/kernel_worker.dart';
import 'package:flrone/core/native_core_bridge.dart';
import 'package:flrone/core/platform_value.dart';
import 'package:flrone/core/throne_ffi.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

// --- minimal CABI fakes (no libthrone.so on the test host) -------------------
//
// ThroneFFI looks symbols up by name. These four functions cover the only
// crossings an adopted worker makes: log sink (setup), alive (heartbeat) and
// status snapshot. Close is never called for an unowned handle; the close
// counter below proves it.

final _closeCalls = <int>[];
final _releaseCalls = <int>[];
int _aliveHandle = 0;
String _statusJson = '';

void _logSink() {}
int _alive(int handle) => handle == _aliveHandle ? 1 : 0;
int _needWifi(int handle) => 0;
Pointer<Utf8> _status(int handle) =>
    handle == _aliveHandle ? _statusJson.toNativeUtf8() : nullptr.cast<Utf8>();
void _close(int handle) => _closeCalls.add(handle);
void _release(int handle) => _releaseCalls.add(handle);
Pointer<Utf8> _noError() => nullptr.cast<Utf8>();
void _free(Pointer<Utf8> p) => malloc.free(p);

ThroneFFI _fakeFfi() =>
    ThroneFFI.fromLookup(<T extends NativeType>(String name) {
      // The lookup is generic over NativeFunction<...>; cast the concrete
      // fromFunction pointer through Object so Dart accepts the runtime type.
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
        'throne_Instance_close' => Pointer.fromFunction<Void Function(Int64)>(
          _close,
        ),
        'throne_handle_release' => Pointer.fromFunction<Void Function(Int64)>(
          _release,
        ),
        'throne_last_error' =>
          Pointer.fromFunction<Pointer<Utf8> Function()>(_noError),
        'throne_free' =>
          Pointer.fromFunction<Void Function(Pointer<Utf8>)>(_free),
        _ => throw StateError('unexpected FFI symbol: $name'),
      };
      return pointer as Pointer<T>;
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _closeCalls.clear();
    _releaseCalls.clear();
    _aliveHandle = 0;
    _statusJson = '';
  });

  group('KernelWorker.adopt', () {
    test(
      'an unowned handle is used but never started, closed or released',
      () async {
        _aliveHandle = 77;
        _statusJson = '{"memory":42}';
        final worker = await KernelWorker.adopt(
          77,
          ownsHandle: false,
          ffiFactory: _fakeFfi,
        );
        addTearDown(() => worker.dispose());
        // Status and heartbeat read through the normal wrappers.
        expect(await worker.needWifiState(), isFalse);
        await worker.start();
        // start() on an adopted box is a clock-arm only: no new start crossing.
        await worker.setHeartbeat(true);
        expect(_closeCalls, isEmpty);
        await worker.stop();
        await worker.dispose();
        expect(
          _closeCalls,
          isEmpty,
          reason: 'the process owner still holds the handle',
        );
      },
    );

    test('zero and negative handles are rejected', () async {
      await expectLater(
        KernelWorker.adopt(0, ownsHandle: false, ffiFactory: _fakeFfi),
        throwsArgumentError,
      );
      await expectLater(
        KernelWorker.adopt(-1, ownsHandle: false, ffiFactory: _fakeFfi),
        throwsArgumentError,
      );
      expect(_closeCalls, isEmpty);
    });

    test(
      'ownsHandle:true is honoured — stop closes and releases the handle',
      () async {
        _aliveHandle = 77;
        _statusJson = '{"memory":42}';
        final worker = await KernelWorker.adopt(
          77,
          ownsHandle: true,
          ffiFactory: _fakeFfi,
        );
        addTearDown(() => worker.dispose());
        // The box is already started; start() only arms the heartbeat clock. The
        // fake has no throne_Instance_start symbol, so a start crossing would
        // throw on the lookup.
        await worker.start();
        await worker.setHeartbeat(true);
        expect(_closeCalls, isEmpty);
        await worker.stop();
        expect(_closeCalls, [77], reason: 'an owned handle is closed on stop');
        expect(_releaseCalls, contains(77));
      },
    );

    test('dispose releases an owned adopted handle', () async {
      _aliveHandle = 78;
      final worker = await KernelWorker.adopt(
        78,
        ownsHandle: true,
        ffiFactory: _fakeFfi,
      );
      await worker.dispose();
      expect(_closeCalls, [78]);
      expect(_releaseCalls, contains(78));
    });
  });

  group('KernelWorker.adoptHandle', () {
    test(
      'an existing worker keeps its FFI and never closes an adopted handle',
      () async {
        final logSinkCalls = <int>[];
        final worker = await KernelWorker.spawn(
          ffiFactory: () {
            logSinkCalls.add(1);
            return _fakeFfi();
          },
        );
        addTearDown(() => worker.dispose());

        _aliveHandle = 55;
        _statusJson = '{"memory":7}';
        await worker.adoptHandle(55, ownsHandle: false);

        // The already-open FFI was reused: no second log-sink registration.
        expect(logSinkCalls.length, 1);
        // Status and heartbeat read through the normal wrappers.
        expect(await worker.needWifiState(), isFalse);

        await worker.start(); // clock-arm only for an adopted handle
        await worker.setHeartbeat(true);
        await worker.stop();
        await worker.dispose();
        expect(
          _closeCalls,
          isEmpty,
          reason: 'stop/dispose must never close a process-owned handle',
        );
      },
    );

    test(
      'a start on an adopted handle does not call throne_Instance_start',
      () async {
        // The fake FFI here has no throne_Instance_start symbol at all: a real
        // start crossing would throw on the lookup, so reaching here proves the
        // adopted path never starts the instance.
        final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
        addTearDown(() => worker.dispose());
        _aliveHandle = 66;
        await worker.adoptHandle(66, ownsHandle: false);
        await worker.start();
        expect(_closeCalls, isEmpty);
      },
    );

    test('re-attaching the same unowned handle is idempotent', () async {
      final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
      addTearDown(() => worker.dispose());
      await worker.adoptHandle(12, ownsHandle: false);
      await worker.adoptHandle(12, ownsHandle: false);
      expect(_closeCalls, isEmpty);
    });

    test('a conflicting second handle is rejected', () async {
      final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
      addTearDown(() => worker.dispose());
      await worker.adoptHandle(12, ownsHandle: false);
      await expectLater(
        worker.adoptHandle(13, ownsHandle: false),
        throwsStateError,
      );
    });

    test(
      'ownsHandle:true is honoured — an owned re-attached handle closes on stop',
      () async {
        final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
        addTearDown(() => worker.dispose());
        _aliveHandle = 12;
        await worker.adoptHandle(12, ownsHandle: true);
        await worker.start(); // clock-arm only: the box is already started
        await worker.stop();
        expect(_closeCalls, [12], reason: 'the worker took the handle over');
        expect(_releaseCalls, contains(12));
      },
    );

    test('re-attaching the same handle with another ownership is rejected',
        () async {
      final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
      addTearDown(() => worker.dispose());
      await worker.adoptHandle(12, ownsHandle: false);
      await expectLater(
        worker.adoptHandle(12, ownsHandle: true),
        throwsStateError,
      );
      expect(_closeCalls, isEmpty);
    });

    test('a non-positive handle is rejected', () async {
      final worker = await KernelWorker.spawn(ffiFactory: _fakeFfi);
      addTearDown(() => worker.dispose());
      await expectLater(
        worker.adoptHandle(0, ownsHandle: false),
        throwsArgumentError,
      );
    });
  });

  group('NativeCoreBridge', () {
    const channel = MethodChannel('io.flrone/native_core');
    late List<MethodCall> calls;

    setUp(() {
      calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            switch (call.method) {
              case 'core.nativeStart':
                return <String, dynamic>{'handle': 88, 'alreadyRunning': false};
              case 'core.nativeStatus':
                return <String, dynamic>{
                  'handle': 88,
                  'alive': true,
                  'running': true,
                  'snapshot': '{"memory":3}',
                };
              case 'core.nativeHandle':
                return <String, dynamic>{'handle': 88, 'ok': true};
              case 'core.nativeClose':
                return <String, dynamic>{'closed': true};
              default:
                return null;
            }
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('start/status/handle/close use the dedicated channel', () async {
      final bridge = NativeCoreBridge();
      final started = await bridge.nativeStart(
        coreConfig: '{"inbounds":[]}',
        identity: 'p=1|r=default',
      );
      expect(started.handle, 88);
      expect(started.alreadyRunning, isFalse);
      expect(calls.single.method, 'core.nativeStart');
      expect((calls.single.arguments as Map)['coreConfig'], '{"inbounds":[]}');
      final status = await bridge.nativeStatus();
      expect(status.handle, 88);
      expect(status.alive, isTrue);
      expect(status.snapshot, '{"memory":3}');
      expect(await bridge.nativeHandle(), 88);
      expect(await bridge.nativeClose(), isTrue);
      expect(calls.map((c) => c.method), <String>[
        'core.nativeStart',
        'core.nativeStatus',
        'core.nativeHandle',
        'core.nativeClose',
      ]);
    });

    test(
      'empty config or identity is rejected before the channel is touched',
      () async {
        final bridge = NativeCoreBridge();
        await expectLater(
          bridge.nativeStart(coreConfig: '', identity: 'p=1'),
          throwsArgumentError,
        );
        await expectLater(
          bridge.nativeStart(coreConfig: '{}', identity: ''),
          throwsArgumentError,
        );
        expect(calls, isEmpty);
      },
    );
  });

  group('normalizePlatformValue', () {
    test('normalizes untyped platform maps for native status', () {
      final raw = <Object?, Object?>{
        'handle': 88,
        'alive': true,
        'running': true,
        'snapshot': '{}',
      };
      final status = NativeCoreStatus.fromMap(asStringKeyedMap(raw));
      expect(status.handle, 88);
      expect(status.alive, isTrue);
    });

    test('typed data passes through untouched', () {
      final bytes = Uint8List.fromList(<int>[1, 2, 3]);
      expect(normalizePlatformValue(bytes), same(bytes));
    });
  });
}
