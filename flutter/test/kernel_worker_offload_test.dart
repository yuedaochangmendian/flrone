// CORE-04/CORE-05: the two kernel crossings that can block for longer than a
// frame (the heartbeat's status snapshot and a rule-set fetch) run in isolates
// that do not paint, and the process-wide Go log sink goes back to the host when
// the worker that took it is disposed.
//
// The fake FFI split mirrors the production split: `_offloadOnlyFfi` deliberately
// has no kernel *read* symbol, so a worker that reads in its own isolate throws
// on the lookup and the test fails instead of passing quietly.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flrone/core/kernel_ffi_reads.dart';
import 'package:flrone/core/kernel_worker.dart';
import 'package:flrone/core/throne_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

const _adoptedHandle = 77;
const _resultHandle = 900;

final _logSinkCalls = <int>[];
final _hostCalls = <String>[];
final _releasedHandles = <int>[];
int _inlineStatusReads = 0;
int _inlineAliveReads = 0;
int _inlineRuleSetReads = 0;
bool _alive = false;

String _statusJson = '';

void _logSink() => _logSinkCalls.add(1);

Pointer<Utf8> _status(int handle) {
  _inlineStatusReads++;
  if (handle != _adoptedHandle) return nullptr.cast<Utf8>();
  return _statusJson.toNativeUtf8();
}

int _instanceAlive(int handle) {
  _inlineAliveReads++;
  return handle == _adoptedHandle && _alive ? 1 : 0;
}

Pointer<Utf8> _hostCall(Pointer<Utf8> request) {
  _hostCalls.add(request.toDartString());
  return jsonEncode(const <String, Object>{'ok': true}).toNativeUtf8();
}

void _free(Pointer<Utf8> value) => malloc.free(value);

/// The typed wrappers read the error channel after a crossing; an empty answer
/// means "no failure".
Pointer<Utf8> _noError() => nullptr.cast<Utf8>();

int _updateRuleSets(int handle) {
  _inlineRuleSetReads++;
  return _resultHandle;
}

int _updated(int handle) => 2;

Pointer<Utf8> _ruleSetError(int handle) => ''.toNativeUtf8();

void _releaseHandle(int handle) => _releasedHandles.add(handle);

/// A worker-side FFI that can install the log sink, restore it over the host
/// bridge and free Go strings — and nothing that reads the kernel.
ThroneFFI _offloadOnlyFfi() => ThroneFFI.fromLookup(<T extends NativeType>(
  String name,
) {
  final Object pointer = switch (name) {
    'throne_Mobile_setLogSink' => Pointer.fromFunction<Void Function()>(
      _logSink,
    ),
    'throne_host_call' =>
      Pointer.fromFunction<Pointer<Utf8> Function(Pointer<Utf8>)>(_hostCall),
    'throne_free' => Pointer.fromFunction<Void Function(Pointer<Utf8>)>(_free),
    final other => throw StateError('read in the caller isolate: $other'),
  };
  return pointer as Pointer<T>;
});

/// The same-isolate fake: every crossing the inline path can make.
ThroneFFI _inlineFfi() => ThroneFFI.fromLookup(<T extends NativeType>(
  String name,
) {
  final Object pointer = switch (name) {
    'throne_Mobile_setLogSink' => Pointer.fromFunction<Void Function()>(
      _logSink,
    ),
    'throne_Instance_alive' => Pointer.fromFunction<Int32 Function(Int64)>(
      _instanceAlive,
      0,
    ),
    'throne_status_snapshot' =>
      Pointer.fromFunction<Pointer<Utf8> Function(Int64)>(_status),
    'throne_Instance_updateRuleSets' =>
      Pointer.fromFunction<Int64 Function(Int64)>(_updateRuleSets, 0),
    'throne_RuleSetUpdateResult_getUpdated' =>
      Pointer.fromFunction<Int32 Function(Int64)>(_updated, 0),
    'throne_RuleSetUpdateResult_getError' =>
      Pointer.fromFunction<Pointer<Utf8> Function(Int64)>(_ruleSetError),
    'throne_last_error' => Pointer.fromFunction<Pointer<Utf8> Function()>(
      _noError,
    ),
    'throne_handle_release' => Pointer.fromFunction<Void Function(Int64)>(
      _releaseHandle,
    ),
    'throne_host_call' =>
      Pointer.fromFunction<Pointer<Utf8> Function(Pointer<Utf8>)>(_hostCall),
    'throne_free' => Pointer.fromFunction<Void Function(Pointer<Utf8>)>(_free),
    final other => throw StateError('unexpected FFI symbol: $other'),
  };
  return pointer as Pointer<T>;
});

class _FakeReads implements KernelFfiReads {
  _FakeReads({this.pendingBeat});

  /// The observation a beat answers with; overridden per test.
  KernelBeat nextBeat = const KernelBeat(readable: true, alive: true);
  Completer<KernelBeat>? pendingBeat;
  Object? beatError;
  Object? ruleSetError;
  int beatCalls = 0;
  int ruleSetCalls = 0;
  bool disposed = false;

  @override
  Future<KernelBeat> beat(int handle) async {
    beatCalls++;
    final error = beatError;
    if (error != null) throw error;
    final pending = pendingBeat;
    if (pending != null) return pending.future;
    return nextBeat;
  }

  @override
  Future<Map<String, dynamic>?> updateRuleSets(int handle) async {
    ruleSetCalls++;
    final error = ruleSetError;
    if (error != null) throw error;
    return <String, dynamic>{'updated': 3, 'error': ''};
  }

  @override
  Future<void> dispose() async => disposed = true;
}

class _UnavailableReads implements KernelFfiReads {
  int beatCalls = 0;
  int ruleSetCalls = 0;

  @override
  Future<KernelBeat> beat(int handle) async {
    beatCalls++;
    throw const KernelReadsUnavailable('the reader is gone');
  }

  @override
  Future<Map<String, dynamic>?> updateRuleSets(int handle) async {
    ruleSetCalls++;
    throw const KernelReadsUnavailable('the reader is gone');
  }

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    _logSinkCalls.clear();
    _hostCalls.clear();
    _releasedHandles.clear();
    _inlineStatusReads = 0;
    _inlineAliveReads = 0;
    _inlineRuleSetReads = 0;
    _alive = false;
    _statusJson = '{"memory":1}';
  });

  group('CORE-05 log sink ownership', () {
    test('dispose hands the process-wide sink back to the host', () async {
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
      );
      expect(
        _logSinkCalls,
        hasLength(1),
        reason: 'the worker installs the port sink exactly once',
      );
      expect(
        _hostCalls,
        isEmpty,
        reason: 'the engine owns the sink for as long as it runs',
      );
      await worker.dispose();
      expect(_hostCalls, hasLength(1));
      expect(jsonDecode(_hostCalls.single), <String, Object?>{
        'method': 'set_log_sink',
      });
    });

    test('a stop keeps the sink: the engine still shows logs', () async {
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
      );
      await worker.stop();
      expect(_hostCalls, isEmpty);
      await worker.dispose();
      expect(_hostCalls, hasLength(1));
    });

    test('dispose is idempotent: one restore, not one per call', () async {
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
      );
      await worker.dispose();
      await worker.dispose();
      expect(_hostCalls, hasLength(1));
    });
  });

  group('CORE-04 blocking reads', () {
    testWidgets('the heartbeat reads through the off-isolate reader', (
      tester,
    ) async {
      final reads = _FakeReads();
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
        reads: () => reads,
      );
      final events = <WorkerEvent>[];
      worker.events.listen(events.add);
      await worker.setHeartbeat(true);
      await worker.start();

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      expect(reads.beatCalls, 2);
      expect(
        _inlineStatusReads,
        0,
        reason: 'the status read must not run in the caller isolate',
      );
      expect(_inlineAliveReads, 0);
      expect(events, isEmpty);

      await worker.dispose();
      expect(reads.disposed, isTrue);
    });

    testWidgets('a rule-set fetch goes to the reader, not to this isolate', (
      tester,
    ) async {
      final reads = _FakeReads();
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
        reads: () => reads,
      );
      expect(await worker.updateRuleSets(), <String, dynamic>{
        'updated': 3,
        'error': '',
      });
      expect(reads.ruleSetCalls, 1);
      expect(_inlineRuleSetReads, 0);
      await worker.dispose();
    });

    testWidgets('a failing read is a warning, not a lost core', (tester) async {
      final reads = _FakeReads()
        ..beatError = StateError('the status read raced the box');
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
        reads: () => reads,
      );
      final events = <WorkerEvent>[];
      worker.events.listen(events.add);
      await worker.setHeartbeat(true);
      await worker.start();

      await tester.pump(const Duration(seconds: 1));
      await tester.pump();

      expect(events.map((event) => event['type']), <String>['error']);
      expect(events.single['error'], contains('the status read raced the box'));
      await worker.dispose();
    });

    testWidgets('one beat at a time: a slow read does not stack the timer', (
      tester,
    ) async {
      final reads = _FakeReads(pendingBeat: Completer<KernelBeat>());
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _offloadOnlyFfi,
        reads: () => reads,
      );
      await worker.setHeartbeat(true);
      await worker.start();

      await tester.pump(const Duration(seconds: 5));

      expect(
        reads.beatCalls,
        1,
        reason: 'a read still in flight must not be started again',
      );
      await worker.dispose();
    });

    testWidgets('a reader that cannot run falls back to this isolate', (
      tester,
    ) async {
      final reads = _UnavailableReads();
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _inlineFfi,
        reads: () => reads,
      );
      _alive = true;
      final events = <WorkerEvent>[];
      worker.events.listen(events.add);
      await worker.setHeartbeat(true);
      await worker.start();

      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();

      expect(
        reads.beatCalls,
        1,
        reason: 'a reader that cannot run is not asked again',
      );
      expect(
        _inlineStatusReads,
        greaterThanOrEqualTo(2),
        reason: 'the same-isolate read keeps the lost-core detection alive',
      );
      expect(events.where((event) => event['type'] == 'error'), hasLength(1));
      expect(events.where((event) => event['type'] == 'lost'), isEmpty);
      await worker.dispose();
    });

    testWidgets('the rule-set fetch falls back when the reader cannot run', (
      tester,
    ) async {
      final reads = _UnavailableReads();
      final worker = await KernelWorker.adopt(
        _adoptedHandle,
        ownsHandle: false,
        ffiFactory: _inlineFfi,
        reads: () => reads,
      );
      expect(await worker.updateRuleSets(), <String, dynamic>{
        'updated': 2,
        'error': '',
      });
      expect(reads.ruleSetCalls, 1);
      expect(_inlineRuleSetReads, 1);
      expect(_releasedHandles, <int>[
        _resultHandle,
      ], reason: 'the result handle is still released explicitly');
      await worker.dispose();
    });
  });

  group('OffIsolateKernelReads', () {
    test('a library that will not open is reported, not waited on', () async {
      final reads = OffIsolateKernelReads(
        libraryPath: 'libthrone-not-built-for-this-host.so',
      );
      addTearDown(reads.dispose);

      await expectLater(reads.beat(1), throwsA(isA<KernelReadsUnavailable>()));
      await expectLater(
        reads.updateRuleSets(1),
        throwsA(isA<KernelReadsUnavailable>()),
      );
    });

    test('a disposed reader refuses new reads', () async {
      final reads = OffIsolateKernelReads(
        libraryPath: 'libthrone-not-built-for-this-host.so',
      );
      await reads.dispose();
      await expectLater(reads.beat(1), throwsA(isA<KernelReadsUnavailable>()));
      await expectLater(
        reads.updateRuleSets(1),
        throwsA(isA<KernelReadsUnavailable>()),
      );
    });
  });
}
