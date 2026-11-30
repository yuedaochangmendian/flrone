import '../box_events.dart' show SubscriptionReportCollector;
import '../box_types.dart' show Json;

/// The subscription run state that used to live directly on [BoxController]:
/// the per-group queue state the profile cards spin on, and the one-shot report
/// collector an "update all" run installs.
///
/// Nothing is dispatched or notified here; the controller keeps its existing
/// event dispatch and reads/writes through the same public surface.
class SubscriptionRunState {
  /// gid -> 0 idle / 1 queued / 2 running. Idle entries are removed, so the
  /// map's keys are exactly the busy groups.
  final Map<int, int> states = {};

  /// Set for the span of a multi-profile run; while non-null, report events are
  /// held instead of surfacing one snackbar/dialog per subscription.
  SubscriptionReportCollector? collector;

  void applyState(int gid, int state) {
    if (state == 0) {
      states.remove(gid);
    } else {
      states[gid] = state;
    }
  }

  /// Holds [report] when a run collector is installed and answers whether it
  /// consumed the event. A null collector means the normal per-item surfaces
  /// handle it.
  bool collect(Json report) {
    final current = collector;
    if (current == null) return false;
    current.add(report);
    return true;
  }
}
