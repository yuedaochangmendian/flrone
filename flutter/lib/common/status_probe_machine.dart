/// The status card's probe/route state machine.
///
/// Extracted from `_StatusPanelState` so the S7 probe rules can be
/// unit-tested without a widget harness. This library is pure Dart: it has
/// no Flutter, widget or controller dependency. The card feeds it a
/// [StatusRouteSnapshot] when the route may have moved, and the probe's
/// lifecycle events (start, answer, failure) as they happen.
library;

import 'dart:async';

/// Route provenance for the status card's probes (S7).
///
/// The Dart route stamp catches a selection change only after the host has pushed it; a probe
/// that is in flight across the push could still land with the old exit. The host stamps every
/// dashboard and egress wire with a `routeVersion` that moves on exactly those events, and this
/// gate compares the version a probe started under with the one its answer was built under.
///
/// It also owns the failure-confirmation rule: one transient failure (a probe racing a switch,
/// a source rate-limiting one request) must not paint 'Check failed' under the new selection.
/// The first failure under a route version is held back; the caller retries once, and only a
/// second failure under the same version is painted. A timeout that spent its whole budget is
/// painted at once — retrying it would only make the card look stuck. Success clears both.
class ProbeFreshness {
  int? _start;
  bool _failed = false;
  int? _failedVersion;

  /// Records the route version a probe is starting under. The baseline only ever moves
  /// forward: a discard raises it to the version the discarded answer was built under, and a
  /// later `begin` that still reads the (stale) dashboard must not lower it back — that would
  /// make the retry discard its own answer and probe forever. Null (a wire without the stamp)
  /// leaves the baseline alone.
  void begin(int? routeVersion) {
    if (routeVersion == null) return;
    final start = _start;
    if (start == null || routeVersion > start) _start = routeVersion;
  }

  /// Whether an answer built under [answerVersion] belongs to a route the probe did not start
  /// under. Unknown versions on either side cannot prove staleness, so the gate stays open.
  bool stale(int? answerVersion) {
    final start = _start;
    return start != null && answerVersion != null && answerVersion != start;
  }

  /// Records a failure observed under [routeVersion]. Returns true when it should be painted:
  /// it is a timeout that already used its budget, [coldStart] says this is the route's very
  /// first probe (there is no painted answer a transient failure could flicker), or the previous
  /// failure is still unconfirmed for this same route version. Returns false on the first
  /// ordinary failure of an established route, which asks the caller to retry once.
  bool failure(int? routeVersion, {bool timeout = false, bool coldStart = false}) {
    if (timeout || coldStart) return true;
    final repeated =
        _failed &&
        (_failedVersion == null ||
            routeVersion == null ||
            routeVersion == _failedVersion);
    if (repeated) return true;
    _failed = true;
    _failedVersion = routeVersion;
    return false;
  }

  /// A success replaces any unconfirmed failure immediately.
  void success() {
    _failed = false;
    _failedVersion = null;
  }
}

/// Whether [error] is a probe that ran out of time rather than one that was refused.
///
/// The host reports OkHttp's message ('Read timed out', 'timeout'); the card's own ceiling
/// would arrive as a [TimeoutException]. [describe] is only called for a non-timeout error, so
/// this keeps the card's previous describe() call count.
bool probeTimedOut(Object error, String Function() describe) {
  if (error is TimeoutException) return true;
  final text = describe().toLowerCase();
  return text.contains('timeout') || text.contains('timed out');
}

/// The route facts a [StatusProbeMachine] turns into stamps.
///
/// The card reads these from `BoxController`; keeping them as plain values lets tests drive
/// route transitions without a controller or a host wire.
final class StatusRouteSnapshot {
  const StatusRouteSnapshot({
    required this.routeVersion,
    required this.running,
    required this.remote,
    required this.selectedConfigurationId,
    required this.dashboardStartedAt,
    required this.dashboardStatus,
    required this.dashboardRemote,
    required this.dashboardMode,
    required this.lanStamp,
    required this.lanAddresses,
    required this.groups,
  });

  /// The host's S7 version (null on a wire that predates it).
  final int? routeVersion;
  final bool running;
  final bool remote;
  final int selectedConfigurationId;
  final Object? dashboardStartedAt;
  final Object? dashboardStatus;
  final Object? dashboardRemote;
  final Object? dashboardMode;

  /// The LAN snapshot: the host's stamp plus the sorted address list.
  final Object? lanStamp;
  final List<String> lanAddresses;

  /// The group rows' `tag`/`selected` fields, as the host sends them.
  final List<Map<String, dynamic>> groups;

  List<String> get _selections =>
      [for (final group in groups) '${group['tag']}:${group['selected']}']
        ..sort();

  String get _sortedAddresses => ([...lanAddresses]..sort()).toString();

  /// The route half of the stamp: empty while the service is stopped.
  String get _route {
    if (!running) return '';
    return '$dashboardStartedAt:$selectedConfigurationId:'
        '${dashboardMode?.toString().toLowerCase()}:'
        '${_selections.join(',')}';
  }

  /// The full route stamp: every field the card's invalidation watches.
  String get stamp =>
      '$routeVersion:$dashboardStatus:$running:$remote:$dashboardRemote:'
      '$_route:$lanStamp:$_sortedAddresses';

  /// The transport half: everything that moves the exit without a selection move.
  String get transportStamp =>
      '$dashboardStartedAt:$dashboardStatus:$running:$remote:'
      '$dashboardRemote:${dashboardMode?.toString().toLowerCase()}:'
      '$lanStamp:$_sortedAddresses';

  /// The selection half: the profile and every group's chosen member.
  String get selectionStamp =>
      '$selectedConfigurationId:${_selections.join(',')}';
}

/// A route move observed by [StatusProbeMachine.noteRoute].
final class StatusRouteChange {
  const StatusRouteChange({
    required this.changed,
    required this.selectionMoved,
  });

  /// False for the first snapshot the machine sees (there is no previous route to compare),
  /// true for every later change.
  final bool changed;

  /// The change is a selection round trip: the transport stayed put and only the selected
  /// profile/group members moved, so the answer for that outbound may be reused.
  final bool selectionMoved;
}

/// The probe/route state the status card's S7 rules are made of.
///
/// It owns the route stamps, the probe-decision flags and the [ProbeFreshness] gate.
/// Painting stays in the widget: this class never touches `setState`, timers that repaint, or
/// the egress cache. The card calls [noteRoute] on every route sync, [beginProbe] when a probe
/// starts, then [discardStale]/[success]/[failure] as the answer arrives.
final class StatusProbeMachine {
  final ProbeFreshness _freshness = ProbeFreshness();
  String? _stamp;
  String? _transportStamp;
  String? _selectionStamp;
  bool _ipDue = true;
  bool _manual = false;
  bool _routeChanged = false;
  bool _selectionMoved = false;

  /// Whether a probe is due (the route moved or a retry was requested).
  bool get ipDue => _ipDue;

  /// Whether the due probe must bypass the cache (a tap or a confirmation retry).
  bool get manual => _manual;

  /// Whether the last route change was a transport move rather than a selection-only move.
  bool get routeChanged => _routeChanged;

  /// Whether the last route change was a selection-only round trip.
  bool get selectionMoved => _selectionMoved;

  /// Records [snapshot]. Returns null when the stamp is unchanged (the card does nothing),
  /// otherwise the kind of move the route made.
  StatusRouteChange? noteRoute(StatusRouteSnapshot snapshot) {
    final stamp = snapshot.stamp;
    if (_stamp == stamp) return null;
    final changed = _stamp != null;
    _stamp = stamp;
    final transport = snapshot.transportStamp;
    final selection = snapshot.selectionStamp;
    // A version bump with both halves unchanged is a host reload (it can move the exit even
    // though the snapshot looks identical): drop older answers. Only a bump that actually
    // follows a selection keeps them for the round trip.
    final selectionMoved =
        changed && _transportStamp == transport && _selectionStamp != selection;
    _transportStamp = transport;
    _selectionStamp = selection;
    _ipDue = true;
    _manual = false;
    _routeChanged = changed;
    _selectionMoved = selectionMoved;
    return StatusRouteChange(changed: changed, selectionMoved: selectionMoved);
  }

  /// Marks a probe due without forcing a manual (cache-bypassing) refresh.
  void markIpDue() => _ipDue = true;

  /// A tap or a confirmation retry asks the host itself.
  void requestManualRetry() {
    _ipDue = true;
    _manual = true;
  }

  /// Records that a probe is starting under [routeVersion].
  void beginProbe(int? routeVersion) => _freshness.begin(routeVersion);

  /// Whether the probe about to start must bypass the cache: a tap, or a transport-level
  /// route move. A selection round trip (A→B→A) is the same exit under a new host version, so
  /// it may reuse the answer measured for that outbound.
  bool get forceProbe => _manual || (_routeChanged && !_selectionMoved);

  /// Consumes the probe flags now that a probe (or a cache hit) is under way.
  void probeStarted() {
    _ipDue = false;
    _manual = false;
    _routeChanged = false;
    _selectionMoved = false;
  }

  /// Discards [answerVersion] when it was built under another route version.
  ///
  /// Returns true when the answer belongs to a route the probe did not start under; the
  /// baseline then moves to the answer's version and a retry is marked due (manual, so the
  /// retry bypasses the cache). The caller must not paint the answer.
  bool discardStale(int? answerVersion) {
    if (!_freshness.stale(answerVersion)) return false;
    _freshness.begin(answerVersion);
    _ipDue = true;
    _manual = true;
    return true;
  }

  /// A success replaces any unconfirmed failure immediately.
  void success() => _freshness.success();

  /// Records a failure observed under [routeVersion].
  ///
  /// Returns true when it should be painted; false asks the caller to retry once. A timeout
  /// that spent its whole budget is painted at once, and so is a failure of the route's first
  /// probe ([coldStart]): the suppression exists to keep a painted answer from flickering, and
  /// a cold start has no answer yet — holding its first failure back only made the card wait
  /// the retry's whole budget on top (P1-4).
  bool failure(int? routeVersion, {required bool timeout, bool coldStart = false}) =>
      _freshness.failure(routeVersion, timeout: timeout, coldStart: coldStart);
}
