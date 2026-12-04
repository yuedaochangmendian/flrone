import 'dart:async';

import '../box_types.dart' show Json;

/// The profile-card stats cache: one in-flight read per profile id, with a
/// failure evicted rather than cached. Split out of [BoxController] as another
/// state slice; the controller keeps the public `profileStats` surface.
class ConfigurationStatsCache {
  ConfigurationStatsCache({required this.read});

  final Future<Json> Function(int id) read;
  final Map<int, Future<Json>> _pending = {};

  Future<Json> stats(int id) {
    final cached = _pending[id];
    if (cached != null) return cached;
    // Single flight, and a failure is evicted rather than cached: only a
    // 'profiles' event clears this map, so a stored failed future would answer
    // every later read of the card with the same error and it would show '—'
    // until the next profile refresh.
    final completer = Completer<Json>();
    final future = completer.future;
    _pending[id] = future;
    unawaited(
      read(id).then(
        completer.complete,
        onError: (Object error, StackTrace stack) {
          if (identical(_pending[id], future)) _pending.remove(id);
          completer.completeError(error, stack);
        },
      ),
    );
    return future;
  }

  /// A profiles event replaces the catalog; the next read reparses it.
  void clear() => _pending.clear();

  /// How many ids are currently cached. Diagnostics/tests visibility: the
  /// FD-15 invalidation (route-rules save) is observable as a drop to zero.
  int get cachedCount => _pending.length;
}
