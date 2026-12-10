// The kernel contract for the single Flutter engine.
//
// The production [KernelControl] is the in-process [KernelService] (the FFI
// driver) held by BoxController; a [KernelHost] adapts the Android side to
// that engine. Keeping the contract here — rather than in box.dart — lets the
// driver, the controller and their tests share one surface without importing
// each other's engine wiring.

import 'dart:async';

import 'action.dart';

/// The kernel's own text for a call that arrived with no running box
/// (`errInstanceNotRunning`, mobile/action.go). Kotlin pins the same string
/// (`UrlTestRunner.ERROR_NOT_RUNNING`); it is a contract, not a message to parse
/// for meaning beyond this one question.
const String kernelNotRunningText = 'instance is not running';

/// The box-swap window: true from the old instance going down to the new one
/// answering. [KernelService.reloadService] owns it; the kernel boundary reads it
/// where a refusal becomes an exception. Process-wide like [BridgeMetrics.enabled]
/// because there is one kernel per process, and a static keeps it off the
/// [ThroneKernel] surface that every test double implements.
abstract final class KernelSwapWindow {
  // A depth, not a bool: a start run inside a reload must not clear the outer
  // window when it finishes. Every enter is paired with a leave in a finally.
  static int _depth = 0;

  /// Whether the running box may be unavailable right now.
  static bool get active => _depth > 0;

  static void enter() => _depth++;

  static void leave() {
    if (_depth > 0) _depth--;
  }
}

/// A readable failure for a kernel call.
///
/// One shape for both kinds of failure on purpose; they are not interchangeable:
///
///  * [unanswered] — nothing answered: the driver is not ready yet or the
///    request timed out. Retry/diagnostic territory; the work may still be
///    running behind the silence.
///  * refused — the kernel answered with a non-zero `ActionResult` code. Final
///    for the call, safe to report to the user ([code] keeps the kernel's
///    number as `core_<n>`, [details] its payload).
class KernelProxyException implements Exception {
  const KernelProxyException(
    this.message, {
    this.unanswered = false,
    this.code,
    this.details,
  });

  /// A refusal built from the wire envelope.
  ///
  /// The code keeps the kernel's own error number, so a report can be matched
  /// to the Go handler; the message prefers the handler's text over a generic
  /// one, and the whole payload rides along for a diagnostic surface.
  /// [transitional] marks a refusal that describes a box swap rather than an
  /// answer the user can act on: see [ThroneKernel.rebuildInFlight].
  factory KernelProxyException.fromActionResult(
    ActionResult result, {
    bool transitional = false,
  }) {
    final data = result.data;
    final message = switch (data) {
      String text when text.isNotEmpty => text,
      Map map when map['message'] is String => map['message'] as String,
      Map map when map['error'] is String => map['error'] as String,
      null => 'the kernel refused ${result.method}',
      _ => '$data',
    };
    return KernelProxyException(
      message,
      code: 'core_${result.code}',
      details: data,
      unanswered: transitional,
    );
  }

  final String message;

  /// The request never produced an answer (a transport timeout, a dropped
  /// link, a link that is not up yet) rather than being refused. The start
  /// button keeps its optimistic state for these and lets the heartbeat
  /// recovery converge; a refusal rolls back.
  final bool unanswered;

  /// `core_<n>` when the kernel answered an error code; null when the failure
  /// happened before an answer existed (there is no code to report then).
  final String? code;

  /// The refusal payload (the ActionResult's `data`), when the kernel supplied
  /// one. Kept whole: handlers use it for an explanation, not just a string.
  final Object? details;

  /// The kernel answered and said no: a user-facing failure, not a transport
  /// accident. Mirrors FlClash's answered/`isUnansweredCoreError` split.
  bool get refused => !unanswered;

  @override
  String toString() => code == null
      ? 'KernelProxyException: $message'
      : 'KernelProxyException($code): $message';
}

/// The default budget for one action crossing the FFI bus.
const actionTimeout = Duration(seconds: 30);

/// Packs one Action JSON wire plus the caller's budget.
///
/// The `Action` JSON itself is untouched — the Go action contract has no
/// timeout field, so no handler's payload changes. The envelope is a second,
/// transport-level layer: `{action: '<wire>', timeoutMs: N}`. A bare string
/// from an older peer is still accepted (see [unpackActionEnvelope]).
Map<String, dynamic> packActionEnvelope(String wire, Duration timeout) =>
    <String, dynamic>{'action': wire, 'timeoutMs': timeout.inMilliseconds};

/// Reads an `action` payload into its wire and budget.
///
/// Accepts the legacy bare Action JSON string and the envelope from
/// [packActionEnvelope]. A malformed envelope fails loudly: guessing a wire
/// here would send garbage to the FFI bridge and hang the real caller.
({String wire, Duration timeout}) unpackActionEnvelope(Object? data) {
  if (data is String) return (wire: data, timeout: actionTimeout);
  if (data is Map) {
    final wire = data['action'];
    final raw = data['timeoutMs'];
    if (wire is String &&
        wire.isNotEmpty &&
        raw is num &&
        raw >= 0 &&
        raw.isFinite) {
      return (wire: wire, timeout: Duration(milliseconds: raw.toInt()));
    }
  }
  throw const FormatException('action data must be an Action wire envelope');
}

/// Whether [error] means "the kernel never answered" rather than "refused".
///
/// The distinction drives the start button: an unanswered start stays optimistic
/// (rolling back would show "stopped" while the tunnel is still coming up), an
/// explicit refusal rolls back and reports. One classifier for both boundaries:
/// the typed kernel error ([KernelProxyException]/[TimeoutException]) and the
/// in-process action bus ([ActionException] with `timedOut`).
bool isUnansweredCoreError(Object? error) => switch (error) {
  TimeoutException() => true,
  KernelProxyException(:final unanswered) => unanswered,
  ActionException(:final timedOut) => timedOut,
  _ => false,
};

/// Historical name for [isUnansweredCoreError], kept because the start/stop
/// paths read it as a domain question rather than an error-type test.
bool kernelUnanswered(Object error) => isUnansweredCoreError(error);

/// The error half of a kernel reply envelope, built from one thrown error:
/// exactly what [KernelProxyException] needs to reconstruct the failure, and
/// nothing a receiver could not decode.
///
///  * `error` — the message. A [KernelProxyException] contributes its own text
///    (the kernel handler's explanation) rather than a `toString` prefix.
///  * `kind: 'unanswered'` — only when [isUnansweredCoreError] says nothing
///    answered. The absence of `kind` therefore means a refusal, and an older
///    peer's `'failed'` reads the same way.
///  * `code` — the kernel's `core_<n>` when a refusal carried one. A call with
///    no answer has no code to report.
///  * `details` — the refusal payload, kept whole only when it is JSON-ish
///    ([_isIpcSafe]); a value that could choke a codec is dropped rather than
///    turning a diagnosable failure into a transport error.
///
/// One helper for the whole boundary: tests assert its map, and
/// [KernelProxyException] already knows how to read the result back.
Map<String, dynamic> coreErrorEnvelope(Object error) {
  final refusal = error is KernelProxyException ? error : null;
  final details = refusal?.details;
  final code = refusal?.code;
  return <String, dynamic>{
    'error': refusal?.message ?? '$error',
    if (isUnansweredCoreError(error)) 'kind': 'unanswered',
    // An empty code is no code: do not put it on the wire either.
    if (code != null && code.isNotEmpty) 'code': code,
    if (details != null && _isIpcSafe(details)) 'details': details,
  };
}

/// Whether [value] survives the port/JSON codec untouched: null, a scalar, or a
/// list/map of those. A `Map` whose keys are not strings is not JSON-ish, and a
/// custom object (a `DateTime`, a sealed result type) would either fail the
/// JSON encoder or lose its type; both are dropped rather than sent.
bool _isIpcSafe(Object? value) {
  if (value == null || value is String || value is bool || value is num) {
    return true;
  }
  if (value is List) return value.every(_isIpcSafe);
  if (value is Map) {
    return value.entries.every(
      (entry) => entry.key is String && _isIpcSafe(entry.value),
    );
  }
  return false;
}

/// The action-bus surface of the kernel, independent of where it runs.
///
/// [ThroneKernel] implements this over FFI; [KernelService] and test doubles
/// expose the same `Action` JSON invocation surface.
abstract class ActionInvoker {
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  });
}

/// Everything the kernel driver asks of its host process.
///
/// The implementation is `BoxController` itself: `call` is the platform channel
/// bridge and `dashboard`/`configurations` are its cached snapshots. Hosts in
/// tests inject a local recording implementation.
abstract class KernelHost {
  Future<dynamic> call(String method, [Map<String, dynamic>? args]);

  /// Display-only: the name shown on dashboard events for the selected group.
  Map<String, dynamic> get dashboard;

  /// Display-only: the group rows `dashboard['selectedProfileId']` indexes into.
  List<Map<String, dynamic>> get configurations;
}

/// A sink for the channel-shaped events (`{type, value}`) the kernel emits.
///
/// The kernel injects a sink that forwards channel-shaped events; tests inject
/// one that collects into a list. A [KernelService] with no sink keeps a local
/// broadcast stream so it can still be driven in-process (the default
/// `BoxController` path and the handshake tests).
typedef KernelEventSink = void Function(Map<String, dynamic> event);

/// Where the core is in its lifecycle, as one value.
///
/// `starting` and `stopping` are mutually exclusive by construction (the driver
/// serialises its lifecycle ops), which the old pair of booleans only stated in
/// comments. `lost` is an instance fact that can coexist with `starting`: a
/// restart is in flight but the previous instance is still gone.
enum KernelPhase {
  /// No instance and no transition in flight.
  idle,

  /// The host is creating or booting the native core: a prewarm/first-start
  /// wait that is distinct from an actual core [starting].
  engineStarting,

  /// A start is building the config or creating the instance.
  starting,

  /// The instance exists and is started.
  running,

  /// A stop is closing the instance.
  stopping,

  /// The instance disappeared without the user asking; a restart is pending.
  lost,

  /// The automatic restart is in its backoff/retry window.
  recovering,
}

/// The public face of the kernel that `BoxController` and its API extensions
/// actually use. Implemented by the in-process [KernelService] and by test
/// doubles.
abstract class KernelControl {
  /// Establishes the transport. A no-op for the in-process driver; a control
  /// with an external transport overrides it to connect before use.
  Future<void> connect({Duration timeout = Duration.zero}) async {}

  /// Attaches the driver without starting the tunnel.
  Future<void> initialize();

  Future<void> startService();
  Future<void> stopService();
  Future<void> reloadService({String reason = 'reload'});

  /// A stop that arrived from the platform (widget/tile/notification); the
  /// platform is already stopping, so only the core is closed.
  Future<void> stopCoreFromHost();

  /// The Android Wi-Fi monitor saw a new SSID/BSSID.
  Future<void> updateWifiState();

  /// Fetches the running config's remote rule-sets on demand — the manual half
  /// of the deferred-start retry (`KernelService._updateRuleSetsAfterStart` is
  /// the automatic one). Answer: `{updated, error}`, the core's own count and
  /// failure text, exactly as the driver reports them.
  ///
  /// Only a live instance can refetch them: with no instance there is nothing
  /// for the core to update, so the control answers a typed refusal
  /// ([KernelProxyException]) instead of a misleading zero. The automatic path
  /// treats a missing instance as "nothing to do"; this one is user-initiated,
  /// so it must say why nothing happened.
  Future<Map<String, dynamic>> updateRuleSets();

  Future<void> setMode(String mode);
  Future<void> onSelectionChanged();

  /// True when the kernel owns the tun, not the platform service.
  bool get active;

  /// The driver-owned dashboard fields as of now — the same slice its events
  /// carry. Empty on a control that owns none; the controller seeds its
  /// dashboard from this on `ready` so the first frame is not missing values
  /// the channel deliberately no longer sends.
  Map<String, dynamic> get dashboardSlice => const <String, dynamic>{};

  /// The single readiness answer for this control.
  ///
  /// The driver used to be described by four independent booleans (starting,
  /// stopping, recovering, instance-lost) that every reader combined on its
  /// own — the status text, the start guard and the diagnostics each had a
  /// slightly different read. [KernelPhase] is the one derivation; the
  /// in-process driver overrides it, and a control that does not track
  /// transitions (a test double) answers [KernelPhase.idle].
  KernelPhase get kernelPhase => KernelPhase.idle;

  /// True when this control talks to a remote kernel transport. The in-process
  /// driver answers false (as do test doubles), so a start must not wait for a
  /// transport that will never appear.
  bool get remote => false;

  /// Elapsed time since the core started, or null when it is not running.
  ///
  /// The card's clock reads this instead of subtracting `startedAt` from the
  /// wall clock: a system-clock jump or a suspended ticker cannot drift it. The
  /// in-process driver answers from its own start instant; a control without
  /// that information answers null.
  Duration? get uptime => null;

  /// True when the FFI driver is engaged (channel handlers step aside).
  bool get ffiMode;

  /// True when the native FFI driver actually attached (`_kernel != null`).
  /// The host uses this pushed fact to gate `FlroneKernel.ffiMode` on a real
  /// attach rather than on engine existence.
  bool get driverReady;

  /// The action bus. When this is null an action must report an error rather
  /// than silently falling back to a channel answer.
  ActionInvoker? get attached;

  /// Channel-shaped events from the kernel (`dashboard`, `rates`, `error`, ...).
  Stream<Map<String, dynamic>> get events;

  /// Tells the kernel whether a screen is watching its log tail.
  ///
  /// While nobody is, the core keeps a bounded ring and sends nothing: a start's log
  /// burst (hundreds of lines) would otherwise allocate rows no visible page renders.
  /// Turning it back on replays the ring, so opening the log screen after a start
  /// still shows what happened. Controls without a tail to gate default to a no-op.
  Future<void> setKernelLogsVisible(bool visible) async {}

  void dispose();
}
