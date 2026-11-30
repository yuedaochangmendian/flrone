import 'dart:async';

import 'package:collection/collection.dart';

import '../box_types.dart';
import '../common/fixed_list.dart';
import '../core/action.dart';

/// The connections page feed: its bounded rows plus the core-side watch demand.
///
/// Split out of [BoxController] as the first vertical slice of real state
/// separation. The controller still owns the event dispatch: [onChanged] is the
/// one hook back into `_dispatch`, so the feed never knows about `BoxAspect`.
/// Sending stays here so the serial chain and its dedupe semantics are owned by
/// exactly the state they protect.
class ConnectionsFeed {
  ConnectionsFeed({
    required bool Function() attached,
    required Future<Object?> Function(
      ActionMethod method,
      Map<String, Object?>? data,
    )
    invoke,
    required this.onChanged,
    int capacity = defaultCapacity,
  }) : _attached = attached,
       _invoke = invoke,
       _rows = FixedList<Json>(capacity: capacity);

  static const defaultCapacity = 1000;

  final bool Function() _attached;
  final Future<Object?> Function(
    ActionMethod method,
    Map<String, Object?>? data,
  )
  _invoke;

  /// Called after [replace] and a non-empty [clear]; the controller turns it
  /// into a `_dispatch(const [BoxAspect.connections], true)`.
  final void Function() onChanged;

  // The core pushes the connections page whole (it bounds its closed ring at
  // 200), so there is nothing to append to; the FixedList still earns its keep
  // as the one read contract here, and its cap is only a ceiling against a
  // pathological live count — retaining the newest rows.
  final FixedList<Json> _rows;

  /// The last demand sent for each core feed (`rows` / `attribution`). Kept
  /// across an engine reconnect so [rearm] can re-arm a watch the new service
  /// engine never saw.
  final Map<String, Json> _watches = {};

  /// The last demand acknowledged per feed; unchanged feeds are not re-sent
  /// (a repeated rows watch would reset the core's rate window).
  final Map<String, Json> _sent = {};

  /// Set before a queued send that must bypass the acknowledged-demand cache
  /// (a new service engine has none of the old watches).
  bool _force = false;

  /// Serializes feed-demand action sends; see [_sendWatchesNow].
  Future<void> _chain = Future<void>.value();

  /// Immutable snapshot of the rows, stable until the next mutation.
  List<Json> get rows => _rows.list;

  /// Replaces the rows whole, trimming to capacity, and notifies once.
  void replace(List<Json> rows) {
    _rows.replaceAll(rows);
    onChanged();
  }

  /// Drops the rendered rows after the page's feed is turned off, so a later
  /// open cannot flash the previous session's list before the first snapshot.
  /// Returns true only when rows were actually dropped.
  bool clear() {
    if (_rows.list.isEmpty) return false;
    _rows.replaceAll(const <Json>[]);
    onChanged();
    return true;
  }

  /// Records the demand for one core feed (`rows` or `attribution`) and sends
  /// it when a kernel is attached. A demand made before the engine is up is
  /// replayed by [rearm], so page-open and settings changes never wait for a
  /// handshake.
  Future<bool> watch(
    String feed,
    bool enabled, {
    int intervalMs = 0,
    bool details = false,
  }) {
    _watches[feed] = {
      'feed': feed,
      'enabled': enabled,
      if (enabled && intervalMs > 0) 'intervalMs': intervalMs,
      if (enabled && details) 'details': true,
    };
    return _sendWatches();
  }

  /// Forces a resend of every recorded demand after a kernel reconnect. The
  /// service engine has none of the old watches, so the acknowledged cache is
  /// dropped and every recorded demand is treated as new.
  Future<bool> rearm() {
    _sent.clear();
    _force = true;
    return _sendWatches();
  }

  /// Sends the current demand without forcing: unchanged feeds stay deduped
  /// against the acknowledged cache. This is the "make sure the new core has
  /// what the page asked for" call on a running transition; [rearm] is the
  /// stronger one used when the engine restarted and its watch state is gone.
  Future<bool> send() => _sendWatches();

  Future<bool> _sendWatches() {
    // Rapid activity-gate transitions (park -> full -> off while a request is
    // in flight) must not let an older action land after a newer one. Serialize
    // the sends; each queued send re-reads the latest demand map, so the last
    // request the user's page made is the one the core ends with.
    final result = Completer<bool>();
    _chain = _chain
        .then((_) async {
          result.complete(await _sendWatchesNow());
        })
        .catchError((Object error) {
          if (!result.isCompleted) result.complete(false);
        });
    return result.future;
  }

  Future<bool> _sendWatchesNow() async {
    final force = _force;
    _force = false;
    if (!_attached()) return false;
    var sent = true;
    for (final request in _watches.values) {
      final feed = '${request['feed']}';
      if (!force &&
          const DeepCollectionEquality().equals(_sent[feed], request)) {
        continue;
      }
      try {
        await _invoke(ActionMethod.connectionsWatch, request);
        _sent[feed] = request;
      } catch (_) {
        // The next hello (or the page's next open) re-arms it. A watch is a
        // demand signal, not a user action, so a transient failure is silent.
        sent = false;
      }
    }
    return sent;
  }
}
