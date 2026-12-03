import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flrone/core/throne_ffi.dart';
import 'package:flutter_test/flutter_test.dart';

// Dart-side halves of the CORE-14 / CORE-15 lifecycle rules:
//
//  * a degraded status snapshot ({"alive":1,"degraded":1}) must stay parseable
//    but must not read as a healthy beat;
//  * a crossing that created a result handle before the error channel throws
//    must release that handle instead of leaking it (the Go side answers a
//    failed crossing with 0, so a handle plus a stale error is the leak case).

int _resultHandle = 0;
String _lastError = '';
String _statusJson = '';
final _released = <int>[];

Pointer<Utf8> _status(int handle) => _statusJson.toNativeUtf8();
Pointer<Utf8> _lastErrorC() => _lastError.toNativeUtf8();
void _free(Pointer<Utf8> p) => malloc.free(p);
void _release(int handle) => _released.add(handle);
int _updateRuleSets(int handle) => _resultHandle;

ThroneFFI _fakeFfi() => ThroneFFI.fromLookup(<T extends NativeType>(
  String name,
) {
  Object pointer = switch (name) {
    'throne_status_snapshot' =>
      Pointer.fromFunction<Pointer<Utf8> Function(Int64)>(_status),
    'throne_last_error' => Pointer.fromFunction<Pointer<Utf8> Function()>(
      _lastErrorC,
    ),
    'throne_free' => Pointer.fromFunction<Void Function(Pointer<Utf8>)>(_free),
    'throne_handle_release' => Pointer.fromFunction<Void Function(Int64)>(
      _release,
    ),
    'throne_Instance_updateRuleSets' =>
      Pointer.fromFunction<Int64 Function(Int64)>(_updateRuleSets, 0),
    _ => throw StateError('unexpected FFI symbol: $name'),
  };
  return pointer as Pointer<T>;
});

void main() {
  setUp(() {
    _resultHandle = 0;
    _lastError = '';
    _statusJson = '';
    _released.clear();
  });

  group('status snapshot degradation (CORE-14)', () {
    test('a degraded marker is parseable but not a readable beat', () {
      _statusJson = '{"alive":1,"degraded":1}';
      final snapshot = throneStatusSnapshot(_fakeFfi(), 7);
      expect(
        snapshot,
        isNotNull,
        reason: 'the degraded answer must stay parseable for diagnostics',
      );
      expect(
        statusSnapshotCountersAvailable(snapshot!),
        isFalse,
        reason: 'the heartbeat must not count a panicked read as a beat',
      );
    });

    test('a healthy snapshot is readable and carries no marker', () {
      _statusJson = '{"memory":42,"trafficAvailable":1}';
      final snapshot = throneStatusSnapshot(_fakeFfi(), 7);
      expect(snapshot, isNotNull);
      expect(statusSnapshotCountersAvailable(snapshot!), isTrue);
    });

    test('an empty or unparseable answer stays unreadable', () {
      _statusJson = '';
      expect(throneStatusSnapshot(_fakeFfi(), 7), isNull);
      _statusJson = 'not json';
      expect(throneStatusSnapshot(_fakeFfi(), 7), isNull);
    });
  });

  group('result handle ownership (CORE-15)', () {
    test('a stale error releases the handle the crossing already created', () {
      _resultHandle = 33;
      _lastError = 'stale failure from an unchecked crossing';
      final instance = ThroneInstance(_fakeFfi(), 7);
      expect(() => instance.updateRuleSets(), throwsA(isA<StateError>()));
      expect(
        _released,
        contains(33),
        reason: 'the caller never receives the wrapper, so it must not leak',
      );
    });

    test('a clean crossing returns the wrapper the caller releases', () {
      _resultHandle = 44;
      final instance = ThroneInstance(_fakeFfi(), 7);
      final result = instance.updateRuleSets();
      expect(result, isNotNull);
      expect(result!.handle, 44);
      result.release();
      expect(_released, contains(44));
    });
  });
}
