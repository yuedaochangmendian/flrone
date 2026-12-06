// The kernel FFI reads that can block the isolate they run on, moved off the
// Flutter UI isolate.
//
// The single-engine cut-over made this engine the process's only kernel owner,
// so the FFI moved into the isolate that also paints. Two crossings there are
// long enough to cost frames:
//
//  * the heartbeat's status snapshot — one aggregate read a second, racing the
//    core's own traffic accounting under load;
//  * a rule-set update — a remote fetch of every rule set in the config, which
//    can take minutes on a slow network.
//
// This file owns the isolates that perform them:
//
//  * [OffIsolateKernelReads.beat] asks a long-lived *pump* isolate for one read
//    at a time. The pump opens the library once and does nothing else; the
//    heartbeat clock and every decision stay in the worker, so the "core lost"
//    rule remains the pure KernelHeartbeatPolicy running where the events are
//    consumed.
//  * [OffIsolateKernelReads.updateRuleSets] runs in a short-lived isolate of its
//    own: a slow fetch must not queue the beats behind it.
//
// Moving the snapshot call does not move the UI's status feed: the Go side
// pushes the same FLS1 status frame to the Dart message port from inside
// `throne_status_snapshot`, whoever calls it.

import 'dart:async';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import 'throne_ffi.dart';

/// The name the kernel library is opened by on every host; Android resolves it
/// from the app's native library directory.
const kernelLibraryName = 'libthrone.so';

/// One heartbeat observation: whether the status read answered, and whether the
/// cheap liveness probe still sees the instance.
class KernelBeat {
  const KernelBeat({required this.readable, required this.alive});

  /// True when the aggregate status snapshot came back non-empty.
  final bool readable;

  /// True when `throne_Instance_alive` still reports the handle live.
  final bool alive;
}

/// The blocking half of the kernel FFI, isolated so the worker can hand it to
/// another isolate — and so tests can replace it with a fake.
abstract class KernelFfiReads {
  /// One heartbeat observation of [handle], performed away from the caller's
  /// isolate.
  Future<KernelBeat> beat(int handle);

  /// Fetches the remote rule sets of [handle], away from the caller's isolate.
  /// Returns the core's count and error text; null when there is no instance.
  Future<Map<String, dynamic>?> updateRuleSets(int handle);

  /// Releases whatever isolate this reader owns. Safe to call twice.
  Future<void> dispose();
}

/// Thrown when a reader cannot run at all — its isolate died, it was disposed,
/// or the library cannot be opened from a second isolate.
///
/// The worker answers by reading in its own isolate instead: losing the
/// off-isolation is a frame-budget regression, losing the heartbeat would lose
/// the lost-core detection.
class KernelReadsUnavailable implements Exception {
  const KernelReadsUnavailable(this.reason);

  final String reason;

  @override
  String toString() => 'KernelReadsUnavailable: $reason';
}

/// Reads kernel state from isolates that do not paint.
///
/// The pump is started on the first beat (a disabled heartbeat costs nothing)
/// and is never restarted once it is gone: the worker falls back to same-isolate
/// reads and keeps them for the rest of that worker's life.
class OffIsolateKernelReads implements KernelFfiReads {
  OffIsolateKernelReads({this.libraryPath = kernelLibraryName});

  /// The library the pump and the one-shot fetch open for themselves. The
  /// spawn message carries a String, so the path (not a handle) is what crosses.
  final String libraryPath;

  Isolate? _pump;
  SendPort? _commands;
  ReceivePort? _replies;
  ReceivePort? _watcher;
  StreamSubscription<dynamic>? _watchSub;
  final Map<int, Completer<Map<String, Object?>>> _pending = {};
  int _nextId = 0;
  bool _unavailable = false;
  bool _disposed = false;

  @override
  Future<KernelBeat> beat(int handle) async {
    final reply = await _ask(<String, Object?>{'beat': handle});
    return KernelBeat(
      readable: reply['readable'] == true,
      alive: reply['alive'] == true,
    );
  }

  @override
  Future<Map<String, dynamic>?> updateRuleSets(int handle) async {
    if (_disposed) {
      throw const KernelReadsUnavailable('the kernel reader was disposed');
    }
    // A network fetch runs in its own short-lived isolate: the pump must stay
    // free to answer beats while it runs.
    return Isolate.run(() => _updateRuleSetsOnce(libraryPath, handle));
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    final commands = _commands;
    _commands = null;
    if (commands != null) {
      // Ask the pump to drop its port and exit; the kill below is the backstop
      // for a pump that is mid-read and cannot answer.
      try {
        commands.send(<String, Object?>{'dispose': true});
      } catch (_) {
        // The isolate is gone; the kill below has nothing left to do.
      }
    }
    _pump?.kill(priority: Isolate.beforeNextEvent);
    _pump = null;
    _failPending(
      const KernelReadsUnavailable('the kernel reader was disposed'),
    );
    await _watchSub?.cancel();
    _watchSub = null;
    _watcher?.close();
    _watcher = null;
    _replies?.close();
    _replies = null;
  }

  /// One request/reply with the pump, starting it on first use.
  Future<Map<String, Object?>> _ask(Map<String, Object?> request) async {
    if (_disposed) {
      throw const KernelReadsUnavailable('the kernel reader was disposed');
    }
    if (_unavailable) {
      throw const KernelReadsUnavailable('the kernel read isolate is gone');
    }
    final commands = await _start();
    if (_disposed) {
      throw const KernelReadsUnavailable('the kernel reader was disposed');
    }
    final id = _nextId++;
    final completer = Completer<Map<String, Object?>>();
    _pending[id] = completer;
    try {
      commands.send(<String, Object?>{...request, 'id': id});
    } catch (error) {
      _pending.remove(id);
      throw KernelReadsUnavailable(
        'cannot reach the kernel read isolate: $error',
      );
    }
    return completer.future.timeout(
      const Duration(seconds: 4),
      onTimeout: () {
        _pending.remove(id);
        // A single slow read is not a dead pump: the next beat retries, and a
        // pump that really died is reported by its exit port.
        throw TimeoutException(
          'the kernel read isolate did not answer',
          const Duration(seconds: 4),
        );
      },
    );
  }

  /// The pump's command port, spawning the isolate when this is the first call.
  Future<SendPort> _start() async {
    final existing = _commands;
    if (existing != null) return existing;
    final ready = ReceivePort();
    final replies = ReceivePort();
    final watch = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn(
        _pumpMain,
        <Object?>[ready.sendPort, replies.sendPort, libraryPath],
        onError: watch.sendPort,
        onExit: watch.sendPort,
        debugName: 'throne kernel reads',
      );
      final handshake = await ready.first.timeout(const Duration(seconds: 10));
      if (handshake is! Map) {
        throw KernelReadsUnavailable(
          'the kernel read isolate answered ${handshake.runtimeType}',
        );
      }
      final failure = handshake['error'];
      if (failure is String) {
        throw KernelReadsUnavailable(
          'cannot open $libraryPath in a kernel isolate: $failure',
        );
      }
      final commands = handshake['port'];
      if (commands is! SendPort) {
        throw const KernelReadsUnavailable(
          'the kernel read isolate answered no command port',
        );
      }
      if (_disposed) {
        // A dispose landed while the handshake was in flight: the isolate must
        // not survive it, or the pump would outlive the engine that asked for it.
        throw const KernelReadsUnavailable('the kernel reader was disposed');
      }
      _pump = isolate;
      _replies = replies;
      replies.listen(_onReply);
      _watcher = watch;
      _watchSub = watch.listen(_onPumpGone);
      _commands = commands;
      return commands;
    } catch (error) {
      isolate?.kill(priority: Isolate.beforeNextEvent);
      replies.close();
      watch.close();
      if (error is KernelReadsUnavailable) rethrow;
      throw KernelReadsUnavailable(
        'cannot start the kernel read isolate: $error',
      );
    } finally {
      ready.close();
    }
  }

  /// The pump exited or died with an uncaught error. Reads still waiting on it
  /// fail now instead of at their own timeout, and the worker falls back.
  void _onPumpGone(Object? _) {
    _unavailable = true;
    _pump = null;
    _commands = null;
    _failPending(
      const KernelReadsUnavailable('the kernel read isolate exited'),
    );
  }

  void _onReply(Object? message) {
    if (message is! Map) return;
    final id = message['id'];
    if (id is! int) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;
    final failure = message['error'];
    if (failure is String) {
      completer.completeError(
        StateError('the kernel read isolate failed: $failure'),
      );
      return;
    }
    completer.complete(Map<String, Object?>.from(message));
  }

  void _failPending(Object error) {
    final pending = List<Completer<Map<String, Object?>>>.of(_pending.values);
    _pending.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) completer.completeError(error);
    }
  }
}

/// The pump isolate: open the library once, answer one beat per request.
///
/// Request `{'id': int, 'beat': handle}`; reply `{'id': int, 'readable': bool,
/// 'alive': bool}` or `{'id': int, 'error': String}` when the read throws.
/// Request `{'dispose': true}` closes the inbox; the isolate then has no live
/// port and exits on its own.
void _pumpMain(List<Object?> init) {
  final ready = init[0] as SendPort;
  final replies = init[1] as SendPort;
  final libraryPath = init[2] as String;
  final ThroneFFI ffi;
  try {
    final library = DynamicLibrary.open(libraryPath);
    // Resolve the two crossings now: a library without them can never answer a
    // beat, and failing here reports "cannot read" instead of a dead core.
    library.lookup('throne_status_snapshot');
    library.lookup('throne_Instance_alive');
    ffi = ThroneFFI(library);
  } catch (error) {
    ready.send(<String, Object?>{'error': '$error'});
    return;
  }
  final inbox = ReceivePort();
  inbox.listen((raw) {
    if (raw is! Map) return;
    if (raw['dispose'] == true) {
      inbox.close();
      return;
    }
    final id = raw['id'];
    final handle = raw['beat'];
    if (id is! int || handle is! int) return;
    try {
      // The snapshot decodes the same JSON the Go side also pushes as an FLS1
      // frame; here only "did it answer, with counters" matters, and the push
      // already happened. A degraded marker ({"alive":1,"degraded":1}) means the
      // Go read panicked: the core is up but this is not a readable beat
      // (CORE-14), so the heartbeat policy must not count it.
      final snapshot = throneStatusSnapshot(ffi, handle);
      replies.send(<String, Object?>{
        'id': id,
        'readable':
            snapshot != null && statusSnapshotCountersAvailable(snapshot),
        'alive': ffi.throne_Instance_alive(handle) != 0,
      });
    } catch (error) {
      replies.send(<String, Object?>{'id': id, 'error': '$error'});
    }
  });
  ready.send(<String, Object?>{'port': inbox.sendPort});
}

/// The rule-set fetch as the one-shot isolate runs it.
///
/// Top level on purpose: `Isolate.run` sends the closure to a fresh isolate, so
/// it may capture only values that isolate can rebuild (a path and a handle).
Map<String, dynamic>? _updateRuleSetsOnce(String libraryPath, int handle) {
  final DynamicLibrary library;
  try {
    library = DynamicLibrary.open(libraryPath);
  } catch (error) {
    throw KernelReadsUnavailable(
      'cannot open $libraryPath in a kernel isolate: $error',
    );
  }
  final ffi = ThroneFFI(library);
  final updated = ffi.throne_Instance_updateRuleSets(handle);
  // Mirror the typed wrapper (`ThroneInstance.updateRuleSets`): the crossing's
  // error is read and cleared right after the call, on the thread that made it —
  // the Go channel is per calling thread, so this isolate's fetch can neither
  // read the UI isolate's failure nor lose its own to it. A refused call throws
  // instead of looking like "nothing to do".
  final refusal = throneLastError(ffi);
  if (refusal.isNotEmpty) throw StateError(refusal);
  if (updated == 0) return null;
  try {
    return <String, dynamic>{
      'updated': ffi.throne_RuleSetUpdateResult_getUpdated(updated),
      'error': _stringAndFree(
        ffi,
        ffi.throne_RuleSetUpdateResult_getError(updated),
      ),
    };
  } finally {
    // The result handle lives in the process-global table; nothing in the
    // caller's isolate may inherit the obligation to release it.
    ffi.throne_handle_release(updated);
  }
}

String _stringAndFree(ThroneFFI ffi, Pointer<Utf8> value) {
  if (value == nullptr) return '';
  try {
    return value.toDartString();
  } finally {
    ffi.throne_free(value);
  }
}
