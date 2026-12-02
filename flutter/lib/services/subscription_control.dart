// The queue control surface BoxController needs from the engine that owns
// `documents/profiles.json`. Kept separate from `SubscriptionRuntime` so
// `box.dart` does not import the whole runtime (host seams, transport, store)
// and tests can implement the surface without a document store.

/// The subscription queue operations the controller invokes.
///
/// Production implements it with `SubscriptionRuntime` (`ui_engine.dart`
/// installs that runtime next to the document owner). A test may implement it
/// directly; a `null` controller field means this engine does not own the
/// document (the queue lives nowhere else in production).
abstract interface class SubscriptionControl {
  /// Enqueues one group; false when it is ineligible or already queued.
  Future<bool> refresh(int gid, {bool showDiff = true, bool foreground = true});

  /// Enqueues every non-archived subscription.
  Future<bool> refreshAll({bool onlyAllowed = false, bool foreground = true});

  /// Enqueues exactly [gids] and waits for the queue to idle.
  Future<void> refreshMany(Iterable<int> gids, {bool foreground = false});

  /// Waits until no queued job is running.
  Future<void> awaitIdle();

  /// The editor's awaitable create; returns `{ok, gid, name, added, reportText}`.
  Future<Map<String, dynamic>> create(Map<String, dynamic> args);

  /// FD-07: whether [gid] is queued or running on this engine's queue. The
  /// per-gid dedupe also answers false to [refresh]; callers use this to tell
  /// "already updating" apart from "no such subscription". A runtime without a
  /// real queue (test double) answers false.
  bool isSubscriptionQueued(int gid) => false;
}
