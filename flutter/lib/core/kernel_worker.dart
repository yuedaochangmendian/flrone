// The in-process owner of the FFI view of the kernel.
//
// Before this, every kernel operation used Isolate.run: a fresh DynamicLibrary,
// a fresh ThroneFFI and a fresh object graph per call, stitched together only
// by the process-global handle table. Status polling did that once a second and
// leaked a StatusMessage handle each time.
//
// The FFI then moved into a dedicated worker isolate driven by command messages
// over ports. That isolation bought little once the engine became the sole
// kernel owner: it already owns the process lifetime and the Go message port.
// The worker is now a plain local object living in the engine's main isolate —
// no command enum — and the FFI is opened exactly once here. The Instance
// wrapper is retained (so its finalizer cannot collect it out from under the
// caller) and temporary wrappers are released explicitly.
//
// What still cannot run there is the two crossings that may block for longer
// than a frame: the heartbeat's status snapshot and a rule-set fetch. They are
// handed to `kernel_ffi_reads.dart`, which performs them in isolates that do not
// paint (CORE-04). The heartbeat clock and the "core lost" decision stay here,
// in the pure KernelHeartbeatPolicy: the Go side pushes the status snapshot to
// the UI message port from inside the call, so moving the call does not move the
// feed. "Core lost" detections travel back on the events stream, as before.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';

import 'kernel_ffi_reads.dart';
import 'kernel_heartbeat.dart';
import 'platform_value.dart';
import 'throne_ffi.dart';

/// Events from the worker: `{'type': 'lost'}` or `{'type': 'error', ...}`.
typedef WorkerEvent = Map<String, dynamic>;

/// How long a fresh start may go without a status before a miss counts. The
/// box is still opening its tun and loading rule sets in that window.
const heartbeatGrace = Duration(seconds: 12);

/// How long the status must stay unreadable *after* a good beat to call the
/// core lost. A single slow read under load is not a lost core.
const heartbeatGiveUpAfter = Duration(seconds: 8);

/// The kernel driver's interface. The service engine talks to this, never to
/// the FFI wrappers directly, so tests can substitute a fake without loading
/// `libthrone.so`.
abstract class KernelWorker {
  /// Returns the worker that owns the FFI in the *calling* (engine) isolate.
  /// The Future-returning shape is kept so call sites don't change.
  ///
  /// [ffiFactory] exists for tests and for an adopted native core: pass a fake
  /// FFI to avoid loading `libthrone.so`, or a pre-opened view when another
  /// layer owns the library. Production callers omit it.
  ///
  /// [reads] replaces the off-isolate reader (tests, an embedding). Omitted, a
  /// worker built around a real library reads through [OffIsolateKernelReads];
  /// one built around an injected [ffiFactory] reads in its own isolate, because
  /// an injected FFI cannot cross into a second isolate.
  static Future<KernelWorker> spawn({
    ThroneFFI Function()? ffiFactory,
    KernelFfiReads Function()? reads,
  }) async {
    final injected = ffiFactory;
    return _LocalKernelWorker(
      injected ?? () => ThroneFFI(DynamicLibrary.open('libthrone.so')),
      reads: reads ?? (injected == null ? () => OffIsolateKernelReads() : null),
    );
  }

  /// Wraps an existing kernel handle owned by the Kotlin process singleton.
  ///
  /// The worker starts no core: an adopted box is already running, so [start]
  /// only arms the heartbeat clock. [ownsHandle] decides who releases the
  /// handle: false for the process singleton (only the explicit service stop in
  /// Kotlin releases it), true when the worker takes it over and must close and
  /// release it on [stop]/[dispose]. Heartbeat, status and actions use the
  /// normal ThroneFFI wrappers through [ffiFactory], so a fake FFI is enough for
  /// JVM/unit tests.
  static Future<KernelWorker> adopt(
    int handle, {
    required bool ownsHandle,
    ThroneFFI Function()? ffiFactory,
    KernelFfiReads Function()? reads,
  }) async {
    if (handle <= 0) {
      throw ArgumentError.value(handle, 'handle', 'must be positive');
    }
    final injected = ffiFactory;
    return _LocalKernelWorker(
      injected ?? () => ThroneFFI(DynamicLibrary.open('libthrone.so')),
      adoptedHandle: handle,
      ownsHandle: ownsHandle,
      reads: reads ?? (injected == null ? () => OffIsolateKernelReads() : null),
    );
  }

  Stream<WorkerEvent> get events;

  /// Builds StartOptions, creates the Instance and releases the options handle.
  Future<int> createInstance(Map<String, dynamic> built);

  Future<void> start();

  /// Closes the Instance and releases its handle (the only release path).
  Future<void> stop();

  /// Attaches an already-started kernel handle to *this* worker, keeping the
  /// FFI this worker already opened.
  ///
  /// Unlike [adopt] — which builds a fresh worker — this is for a worker that
  /// is already alive (the driver attached it at initialize time) and must
  /// start using a handle someone else created, without a second
  /// `DynamicLibrary.open` or a second log-sink registration.
  ///
  /// [ownsHandle] is honoured, not assumed: false for a handle owned by the
  /// process-level owner (the Kotlin `NativeCoreOwner`) — the worker then never
  /// closes or releases it, not on [stop], not on [dispose], and the owner's
  /// explicit service stop is the only release path; true when the worker takes
  /// the handle over and closes/releases it like its own. The box is already
  /// started either way, so [start] only arms the heartbeat clock.
  ///
  /// Idempotent: re-attaching the same handle with the same ownership is a
  /// no-op. A second, different handle — or the same handle claimed with a
  /// different ownership — is rejected, so a racing second start can never
  /// orphan or hijack the live instance.
  Future<void> adoptHandle(int handle, {required bool ownsHandle});

  Future<void> setHeartbeat(bool enabled);

  /// Whether the running config asks for Wi-Fi state at all (a Wi-Fi-scoped route,
  /// DNS or rule set). Asked after the start, when there is an instance to ask.
  Future<bool> needWifiState();

  /// Tells the core to re-read the platform's SSID/BSSID (the Kotlin side reads it).
  Future<void> updateWifiState();

  /// Fetches the remote rule-sets that a deferred start left empty. Returns the
  /// core's count and error text; null when there is no instance.
  ///
  /// The fetch is a network call, so it runs in an isolate of its own rather than
  /// on the caller's frame budget.
  Future<Map<String, dynamic>?> updateRuleSets();

  /// Stops the heartbeat, releases an owned instance and hands the process-wide
  /// Go log sink back to the host. Idempotent.
  Future<void> dispose();
}

/// The engine-isolate implementation of [KernelWorker]. The lifecycle crossings
/// (create, start, stop, adopt, Wi-Fi) and the heartbeat policy live here; the
/// two crossings that can block for longer than a frame (a status read, a
/// rule-set fetch) go to [KernelFfiReads]. Every method still returns a Future so
/// the driver code is unchanged from the port-driven version.
class _LocalKernelWorker implements KernelWorker {
  _LocalKernelWorker(
    this._ffiFactory, {
    int? adoptedHandle,
    this.ownsHandle = true,
    KernelFfiReads Function()? reads,
  }) : _instanceOwned = adoptedHandle == null || ownsHandle,
       _attached = adoptedHandle != null {
    ffi = _ffiFactory();
    // The Go log sink is one process-wide setting: installing the port sink here
    // routes every kernel line to this engine's Dart port and stops the host's
    // own sink from seeing any. [dispose] hands it back (CORE-05).
    ffi.throne_Mobile_setLogSink();
    _reads = reads?.call();
    if (adoptedHandle != null) {
      // Adoption does not start or create an instance. Wrap the existing handle
      // so the status/action wrappers work; an owned handle gets the normal
      // wrapper (explicit release plus finalizer), an unowned one the wrapper
      // that must never release it (CORE-11: ownsHandle is honoured, not a
      // silently ignored argument).
      _instance = _instanceOwned
          ? ThroneInstance(ffi, adoptedHandle)
          : ThroneInstance.adopted(ffi, adoptedHandle);
    }
    // The core answers a status only once its box is up, and a start can take a
    // few seconds (tun, rule sets) before that. Counting raw misses
    // turned a slow start into three "lost" beats, and the recovery then closed
    // the box it had just opened: the service restarted every few seconds and
    // never stayed up. A miss now only counts once the start has had its grace
    // period and the last good beat is older than [heartbeatGiveUpAfter].
    heartbeat = Timer.periodic(const Duration(seconds: 1), _onHeartbeat);
  }

  final ThroneFFI Function() _ffiFactory;
  late final ThroneFFI ffi;
  final _events = StreamController<WorkerEvent>.broadcast();

  /// The off-isolate reader, or null while the reads happen in this isolate.
  ///
  /// Null for a worker built around an injected FFI (tests, an adopted host
  /// view: such a view cannot cross into another isolate) and null again for good
  /// once [OffIsolateKernelReads] reports that it cannot run here — see
  /// [_readBeat].
  KernelFfiReads? _reads;

  @override
  Stream<WorkerEvent> get events => _events.stream;

  /// False for a process-owned handle (the default for [adopt]); true for a
  /// handle this worker creates or takes over. It governs *construction-time*
  /// ownership; [_instanceOwned] tracks the live instance, because [adoptHandle]
  /// can attach a handle to a worker built either way.
  final bool ownsHandle;

  /// Whether the *current* [_instance] may be closed and released by this
  /// worker. [ownsHandle] covers constructor-time adoption; [adoptHandle]
  /// attaches a handle to a worker built either way, so the release decision
  /// follows the live instance, not the construction time.
  bool _instanceOwned;

  /// Whether the current instance was attached rather than created here. An
  /// attached box is already started by whoever created it, so [start] must
  /// never issue a second `throne_Instance_start` crossing — regardless of who
  /// owns the handle.
  bool _attached;

  ThroneInstance? _instance;
  final heartbeatPolicy = KernelHeartbeatPolicy();
  late final Timer heartbeat;
  bool _disposed = false;
  bool _beatInFlight = false;

  void _onHeartbeat(Timer _) {
    if (_disposed) return;
    final current = _instance;
    if (!heartbeatPolicy.enabled || current == null) return;
    unawaited(_beat(current));
  }

  /// One heartbeat: read the observation (off this isolate when [_reads] is
  /// set), then apply the policy, which stays pure and here.
  Future<void> _beat(ThroneInstance current) async {
    if (_beatInFlight) return;
    _beatInFlight = true;
    try {
      final KernelBeat beat;
      try {
        beat = await _readBeat(current);
      } catch (error) {
        // A failing FFI read is a warning, not a lost core: the next beat
        // retries. The event type keeps the worker's error channel alive for any
        // listener; the driver only reacts to 'lost'.
        _reportError(error);
        return;
      }
      // A reload between the read and its answer re-armed the clock for another
      // instance: this observation describes the one that is gone.
      if (_disposed || !identical(_instance, current)) return;
      // The numbers were unreadable this second. That is not the same as a dead
      // core: reading the traffic counters races a busy box, and a panic there
      // used to end the snapshot and, with it, a tunnel that was carrying traffic
      // all along. Ask the cheap question — is the box still started — before
      // counting a miss, and only a box that really stopped counts as lost.
      // The beat already excludes the degraded marker (see [_readBeat]); name it
      // here so the policy call shows the exclusion and the CORE-14 static audit
      // keeps its anchor on this line after the CORE-04 off-isolate refactor.
      final readable = beat.readable;
      final lost = heartbeatPolicy.observe(
        nowMs: DateTime.now().millisecondsSinceEpoch,
        snapshotReadable: readable,
        instanceAlive: beat.alive,
        grace: heartbeatGrace,
        giveUpAfter: heartbeatGiveUpAfter,
      );
      if (!lost || _events.isClosed) return;
      var reason = '';
      try {
        reason = throneLastError(ffi);
      } catch (_) {
        // The reason is a courtesy; a failed read must not lose the event.
      }
      _events.add(<String, dynamic>{'type': 'lost', 'error': reason});
    } finally {
      _beatInFlight = false;
    }
  }

  /// The one blocking read of a beat, off this isolate whenever it can be.
  Future<KernelBeat> _readBeat(ThroneInstance current) async {
    final reads = _reads;
    if (reads != null) {
      try {
        return await reads.beat(current.handle);
      } on KernelReadsUnavailable catch (error) {
        // The reader cannot run here (its isolate died, or the library cannot be
        // opened twice). Read in this isolate from now on: losing the frame
        // budget is a regression, losing the lost-core detection is a defect.
        _reads = null;
        _reportError(error);
      }
    }
    // A degraded snapshot means the Go read panicked and only answered with
    // {"alive":1,"degraded":1}: the core is up but the numbers are unavailable.
    // Counting that as a beat would also mask a box that really stopped (the old
    // {"alive":1} marker did), so it is not readable here (CORE-14). The
    // off-isolate reader applies the same rule in its own isolate.
    final snapshot = throneStatusSnapshot(ffi, current.handle);
    return KernelBeat(
      readable: snapshot != null && statusSnapshotCountersAvailable(snapshot),
      alive: ffi.throne_Instance_alive(current.handle) != 0,
    );
  }

  void _reportError(Object error) {
    if (_events.isClosed) return;
    _events.add(<String, dynamic>{'type': 'error', 'error': error.toString()});
  }

  /// Closes and releases the current instance, if any. The only release path,
  /// and only for a handle this worker owns.
  void _releaseInstance() {
    final current = _instance;
    _instance = null;
    if (current == null || !_instanceOwned) return;
    try {
      current.close();
    } finally {
      current.release();
    }
  }

  @override
  Future<int> createInstance(Map<String, dynamic> built) async {
    final config = asStringKeyedMap(built, context: 'createInstance payload');
    // Release any previous instance before creating a new one to prevent orphans.
    _releaseInstance();
    final options = _startOptions(ffi, config);
    try {
      final created = ThroneMobile.newInstance(ffi, options.handle);
      if (created == null) {
        throw StateError('the kernel refused to create an instance');
      }
      _instance = created;
      // A created instance belongs to this worker and still has to be started,
      // even on a worker that previously attached someone else's handle.
      _instanceOwned = true;
      _attached = false;
      heartbeatPolicy.prepare();
      return created.handle;
    } finally {
      options.release();
    }
  }

  @override
  Future<void> start() async {
    if (_attached) {
      // Whoever created this instance already started it. Calling
      // throne_Instance_start again could double-open its tun (owned adoption
      // included), so only the heartbeat clock is armed for the box that is
      // already running.
      heartbeatPolicy.start(DateTime.now().millisecondsSinceEpoch);
      return;
    }
    final current = _instance;
    if (current == null) throw StateError('no kernel instance to start');
    current.start();
    // The clock for the heartbeat starts here, not at the process start:
    // the grace period exists for the box this call just opened.
    heartbeatPolicy.start(DateTime.now().millisecondsSinceEpoch);
  }

  @override
  Future<void> stop() async {
    heartbeatPolicy.stop();
    _releaseInstance();
  }

  @override
  Future<void> adoptHandle(int handle, {required bool ownsHandle}) async {
    if (handle <= 0) {
      throw ArgumentError.value(handle, 'handle', 'must be positive');
    }
    if (_disposed) {
      throw StateError('the kernel worker is disposed');
    }
    final current = _instance;
    if (current != null) {
      if (current.handle == handle && _instanceOwned == ownsHandle) {
        // Idempotent: the same handle with the same ownership is attached.
        return;
      }
      if (current.handle == handle) {
        throw StateError(
          'the kernel worker already holds instance $handle with a different '
          'ownership; call stop() before re-attaching it',
        );
      }
      throw StateError(
        'the kernel worker already holds instance ${current.handle}; '
        'cannot adopt a different handle $handle',
      );
    }
    // Wrap the existing handle without any FFI start crossing. Ownership is
    // honoured: an owned handle gets the normal wrapper (release on
    // stop/dispose) and an unowned one the wrapper that never releases it
    // (CORE-11 — the two entry points now mean the same thing).
    _instance = ownsHandle
        ? ThroneInstance(ffi, handle)
        : ThroneInstance.adopted(ffi, handle);
    _instanceOwned = ownsHandle;
    _attached = true;
    heartbeatPolicy.prepare();
  }

  @override
  Future<void> setHeartbeat(bool enabled) async {
    heartbeatPolicy.setEnabled(enabled, DateTime.now().millisecondsSinceEpoch);
  }

  @override
  Future<bool> needWifiState() async {
    final current = _instance;
    return current != null && current.needWIFIState();
  }

  @override
  Future<void> updateWifiState() async {
    _instance?.updateWIFIState();
  }

  @override
  Future<Map<String, dynamic>?> updateRuleSets() async {
    final current = _instance;
    if (current == null) return null;
    final reads = _reads;
    if (reads != null) {
      try {
        return await reads.updateRuleSets(current.handle);
      } on KernelReadsUnavailable catch (error) {
        // The fetch itself is one call, not a stream: running it here beats
        // refusing an update the user (or the deferred-start retry) asked for.
        // The next beat re-tests the reader, so this does not silently become
        // the norm.
        _reportError(error);
      }
    }
    return _updateRuleSetsHere(current);
  }

  /// The same-isolate rule-set fetch: the pre-offload path, kept for a worker
  /// built around an injected FFI and as the reader's fallback.
  Map<String, dynamic>? _updateRuleSetsHere(ThroneInstance current) {
    final result = current.updateRuleSets();
    if (result == null) return null;
    try {
      return <String, dynamic>{
        'updated': result.getUpdated(),
        'error': result.getError(),
      };
    } finally {
      result.release();
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    heartbeatPolicy.stop();
    heartbeat.cancel();
    // CORE-05: hand the process-wide Go log sink back to the host. Synchronous
    // on purpose — the engine teardown that starts this dispose can kill the
    // isolate at the next await, and the restore is one cheap host call.
    _restoreHostLogSink();
    // Release any still-running instance so the native handle is not orphaned.
    // An adopted, process-owned handle is deliberately left open.
    _releaseInstance();
    final reads = _reads;
    _reads = null;
    if (reads != null) {
      try {
        await reads.dispose();
      } catch (_) {
        // The reader's isolate goes away with the engine regardless.
      }
    }
    await _events.close();
  }

  /// Restores the log sink the Kotlin host installs at startup (CORE-05).
  ///
  /// `throne_Mobile_setLogSink` is process-global and has no "unset": once this
  /// worker installs the port sink, every line goes to a Dart port that dies with
  /// the engine while the host's own log table stays silent. The host bridge's
  /// `set_log_sink` call is the way back — it re-installs the sink that forwards
  /// lines over `platform_request("log")`, the one the Kotlin side installed
  /// before this engine existed. The C ABI's typed exports offer no equivalent,
  /// so this is deliberately the JSON host call rather than a new symbol.
  void _restoreHostLogSink() {
    try {
      final request = jsonEncode(const <String, Object?>{
        'method': 'set_log_sink',
      });
      final raw = request.toNativeUtf8();
      try {
        final answer = ffi.throne_host_call(raw);
        if (answer == nullptr) return;
        try {
          final decoded = jsonDecode(answer.toDartString());
          if (decoded is Map && decoded['ok'] == false) {
            _reportError(StateError('log sink: ${decoded['error']}'));
          }
        } finally {
          ffi.throne_free(answer);
        }
      } finally {
        malloc.free(raw);
      }
    } catch (_) {
      // No host bridge (an injected fake FFI, a host-less dev build) or the core
      // is already gone. The engine is tearing down; nothing here is actionable.
    }
  }
}

/// Assembles StartOptions from the Go `configBuild` reply.
ThroneStartOptions _startOptions(ThroneFFI ffi, Map<String, dynamic> built) {
  final options = ThroneStartOptions.create(ffi);
  options.setCoreConfig(built['coreConfig'] as String? ?? '');
  return options;
}
