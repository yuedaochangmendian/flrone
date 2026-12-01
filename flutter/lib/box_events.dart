import 'dart:async';

import 'box_types.dart';

/// A single event flowing from the backend / core to the UI, mirroring Bettbox's
/// `ClashMessage` bus: one typed stream instead of several ad-hoc controllers. A listener
/// subscribes to the subset it cares about with `where((event) => event is X)`.
sealed class BoxEvent {
  const BoxEvent();
}

/// The visual weight of a banner message. The event layer keeps this UI-neutral
/// so a controller error does not have to import the widget layer.
enum BoxMessageLevel { info, warning, error }

/// A banner / snackbar message: backend `error`/`openUrl`, the non-popup branch of a
/// subscription report, and UI-initiated notices.
class BoxMessageEvent extends BoxEvent {
  const BoxMessageEvent(this.text, {this.level = BoxMessageLevel.info});
  final String text;
  final BoxMessageLevel level;
}

/// A subscription update's change window that should open the report dialog.
class SubscriptionReportEvent extends BoxEvent {
  const SubscriptionReportEvent(this.report);
  final Json report;
}

/// The reports of one multi-profile refresh, held instead of shown.
///
/// "Update all" installs a collector for the span of its run: the per-item
/// snackbar / change-window surfaces are suppressed while it is installed, and
/// the caller folds what it collected into one result. The reports keep the
/// wire shape the backend sent (`kind` error/status/popup, `groupName`, `text`),
/// so the aggregate can name the profile each failure belongs to.
class SubscriptionReportCollector {
  final _reports = <Json>[];

  /// The reports received so far, oldest first.
  List<Json> get reports => List<Json>.unmodifiable(_reports);

  void add(Json report) => _reports.add(report);
}

/// An external intent (share / import) is waiting to be drained.
class IntentAvailableEvent extends BoxEvent {
  const IntentAvailableEvent();
}

/// One attribution delta from the host's traffic poller (hosts / nodes / rules / apps).
class BoxTrafficDeltaEvent extends BoxEvent {
  const BoxTrafficDeltaEvent(this.payload);
  final Json payload;
}

/// A pushed OpenVPN/OpenConnect status list from Go. Each event carries only
/// the JSON array of endpoint statuses — never a credential. The sheet and the
/// dashboard hint subscribe to this stream; the latest snapshot is also cached
/// on the controller so a page opened mid-challenge can paint immediately.
class VpnStatusEvent extends BoxEvent {
  const VpnStatusEvent(this.statuses);
  final List<Json> statuses;
}

/// Pluggable event bus, one-way from backend to UI.
class BoxEventBus {
  final _controller = StreamController<BoxEvent>.broadcast();
  Stream<BoxEvent> get stream => _controller.stream;
  bool _closed = false;
  void emit(BoxEvent event) {
    if (_closed) return;
    _controller.add(event);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _controller.close();
  }
}
