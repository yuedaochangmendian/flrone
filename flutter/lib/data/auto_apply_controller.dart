import 'dart:async';

/// The rules-only re-apply state that used to live directly on [BoxController]:
/// the debounce timer, the change that arrived while the service was starting,
/// and the `applyRequired` badge. The controller keeps its existing event
/// dispatch and reads/writes the badge through this same public surface.
class AutoApplyController {
  AutoApplyController({
    required this.isDisposed,
    required this.isRemote,
    required this.isRunning,
    required this.isTransitioning,
    required this.reload,
    required this.notifyState,
    this.debounce = defaultDebounce,
  });

  final bool Function() isDisposed;
  final bool Function() isRemote;
  final bool Function() isRunning;
  final bool Function() isTransitioning;
  final Future<bool> Function() reload;
  final void Function() notifyState;
  final Duration debounce;

  static const defaultDebounce = Duration(seconds: 2);

  String? applyRequired;

  /// The reload waiting in [debounce]; null when no change is queued.
  Timer? _timer;

  /// A content-only change that arrived while the service was starting: its build may
  /// have read the documents before the change landed, so the debounce is armed once
  /// the dashboard says Started (and dropped if the start fails).
  bool _pending = false;

  void clear() {
    applyRequired = null;
    notifyState();
  }

  /// A refresh re-pointed only the running config's content (its rules or the node
  /// rows of the profiles it already selected): the host's `configChanged` event,
  /// sent instead of the apply badge after it checked that the profile and route a
  /// build resolves are still the running ones. Re-applying in place needs no user
  /// action, so the reload waits [debounce] for the rest of the burst and
  /// then runs once. A profile or route *switch* still arrives as
  /// `applyRequired: Reload` and keeps the explicit Apply path.
  void schedule() {
    // A remote profile's tunnel is not the local config this event is about.
    if (isDisposed() || isRemote()) return;
    if (!isRunning()) {
      // A stopped service builds a fresh config on its next start; one that is
      // still starting may have read the documents before this change landed, so
      // the dashboard re-arms the window when it reports Started.
      _pending = isTransitioning();
      return;
    }
    _pending = false;
    _timer?.cancel();
    _timer = Timer(debounce, () => unawaited(applyChanged()));
  }

  /// Drops a reload still waiting in the window (a stop, a switch, an unmount).
  void cancel() {
    _timer?.cancel();
    _timer = null;
    _pending = false;
  }

  /// Surfaces an unapplied change as the manual badge. A Restart badge is about a
  /// process-level change and outranks a Reload.
  void raiseReloadBadge() {
    if (isDisposed() || !isRunning() || applyRequired == 'Restart') return;
    applyRequired = 'Reload';
    notifyState();
  }

  /// The debounce window's one reload. The world is re-checked when it fires: a
  /// stop, a remote profile or an unmount inside the window must not reload (or
  /// start) a tunnel the user has moved away from.
  Future<void> applyChanged() async {
    _timer = null;
    if (isDisposed() || isRemote() || !isRunning()) return;
    final applied = await reload();
    if (isDisposed()) return;
    if (applied) {
      // The reload applied everything a build resolves, a Reload badge included.
      if (applyRequired == 'Reload') {
        applyRequired = null;
        notifyState();
      }
      return;
    }
    // The failure/fallback path already reported; the change is still unapplied,
    // so the manual badge is the way back to an explicit Apply.
    raiseReloadBadge();
  }

  /// The dashboard's pending-change hand-off: a start that finishes arms the
  /// window (the build it ran may predate the change), a stop drops it.
  void onDashboard({required bool running, required bool transitioning}) {
    if (running) {
      if (_pending) {
        _pending = false;
        schedule();
      }
    } else if (!transitioning) {
      cancel();
    }
  }
}
