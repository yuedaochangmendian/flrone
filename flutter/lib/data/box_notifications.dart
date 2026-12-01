import 'dart:async';

import 'package:flutter/foundation.dart';

import '../box_types.dart' show BoxAspect;
import '../common/refresh_gate.dart' show RefreshGate;

/// The notification/dispatch unit extracted from [BoxController].
///
/// It owns the revision vector, the per-aspect notifiers, the cached aspect-set
/// views, the coalescing window and the background refresh deferral. The
/// controller keeps its `ChangeNotifier` surface and forwards to this unit, so
/// existing `notifyListeners()` consumers and the narrower `changesFor` /
/// `stateChanges` consumers see exactly the same fan-out as before.
///
/// [onAllChanged] is the tear-off of the controller's `super.notifyListeners()`
/// wrapper: only the controller itself may call its superclass notification.
/// [isDisposed] lets the controller's own disposal flag gate notifications
/// immediately, rather than only after this unit is disposed.
class BoxNotifications {
  BoxNotifications({
    required void Function() onAllChanged,
    bool Function()? isDisposed,
  }) : _onAllChanged = onAllChanged,
       _externalDisposed = isDisposed ?? _neverDisposed;

  static bool _neverDisposed() => false;

  /// A burst of these arriving inside one window rebuilds the UI once.
  static const batchWindow = Duration(milliseconds: 300);

  /// The high-frequency aspects held while the app is hidden.
  static const _deferrableAspects = <BoxAspect>{
    BoxAspect.traffic,
    BoxAspect.connections,
    BoxAspect.logs,
    BoxAspect.logcat,
    BoxAspect.memory,
    BoxAspect.testSession,
  };

  final void Function() _onAllChanged;
  final bool Function() _externalDisposed;
  bool _unitDisposed = false;
  bool get _disposed => _unitDisposed || _externalDisposed();

  final _revisions = List<int>.filled(BoxAspect.values.length, 0);

  /// One notifier per aspect. [notify] fires exactly the notifiers whose
  /// aspects landed in that call, so a Riverpod bridge can subscribe to a set
  /// of aspects instead of the all-aspect `ChangeNotifier`.
  final _aspectChanges = List<_UnitNotifier>.generate(
    BoxAspect.values.length,
    (_) => _UnitNotifier(),
  );

  /// Cached views keyed by an aspect bit mask. [changesFor] is idempotent: the
  /// same set of aspects always returns the same [Listenable], so a provider
  /// family can key on the returned object without churning subscriptions.
  final _aspectSetChanges = <int, _AspectSetChanges>{};
  final _noAspectsChanges = _UnitNotifier();
  final _stateChanges = _UnitNotifier();

  /// Monotonic token for one [notify] call. An aspect-set view delivers at
  /// most one notification per call even when several of its aspects change
  /// together (e.g. `state` + `traffic` on a dashboard push).
  int _notificationSequence = 0;

  /// Coalesces repeated bridge round-trips and gates high-frequency rebuilds
  /// while the app is backgrounded. This is the pure-Dart part of Bettbox's
  /// refresh/performance work; it changes when the UI reacts, not the data.
  final RefreshGate refreshGate = RefreshGate();
  final _pendingAspects = <BoxAspect>{};
  Timer? _batchTimer;
  final _deferredAspects = <BoxAspect>{};

  /// The per-aspect revision vector, for consumers that cannot subscribe.
  List<int> get revisions => _revisions;

  int revisionOf(BoxAspect aspect) => _revisions[aspect.index];

  Listenable get stateChanges => _stateChanges;

  /// A [Listenable] that fires only when one of [aspects] changes.
  ///
  /// The returned view is cached by its exact aspect set (order and duplicates
  /// are irrelevant) and holds no data. Existing `ChangeNotifier` consumers
  /// keep using `notifyListeners()` — this is an additional, narrower fan-out.
  Listenable changesFor(Set<BoxAspect> aspects) {
    if (aspects.isEmpty) return _noAspectsChanges;
    final mask = aspects.fold<int>(
      0,
      (value, aspect) => value | (1 << aspect.index),
    );
    return _aspectSetChanges.putIfAbsent(
      mask,
      () => _AspectSetChanges(this, Set<BoxAspect>.unmodifiable(aspects)),
    );
  }

  /// Bumps the revisions and notifies the aspects in [aspects], then the
  /// all-aspect consumer exactly once. Disposed instances do nothing.
  void notify(Iterable<BoxAspect> aspects) {
    if (_disposed) return;
    _notificationSequence++;
    // A bitmask keeps a repeated aspect in one call from incrementing the
    // revision twice or notifying its listeners twice. Every source passes a
    // set of distinct aspects today, but the guard makes the "exactly once per
    // call" contract explicit for future callers.
    var mask = 0;
    for (final aspect in aspects) {
      final bit = 1 << aspect.index;
      if (mask & bit != 0) continue;
      mask |= bit;
      _revisions[aspect.index]++;
      _aspectChanges[aspect.index].fire();
    }
    if (mask & (1 << BoxAspect.state.index) != 0) {
      _stateChanges.fire();
    }
    _onAllChanged();
  }

  /// The explicit all-aspects notification (the controller's
  /// `notifyListeners()` override).
  void notifyAll() => notify(BoxAspect.values);

  /// Routes [aspects] through the visibility gate and the batching window.
  void dispatch(Iterable<BoxAspect> aspects, bool batched) {
    // `every` on an empty iterable is true: keep the original deferral
    // behaviour for the empty-set case.
    if (!refreshGate.shouldRebuild &&
        aspects.every(_deferrableAspects.contains)) {
      _deferredAspects.addAll(aspects);
      return;
    }
    if (batched) {
      notifyBatched(aspects);
    } else {
      notify(aspects);
    }
  }

  /// Applies the state now so reads are never stale, but holds the rebuild
  /// until the window closes — the Bettbox pending-buffer pattern, taken at
  /// the notify step.
  void notifyBatched(Iterable<BoxAspect> aspects) {
    if (_disposed) return;
    _pendingAspects.addAll(aspects);
    _batchTimer ??= Timer(batchWindow, _flushBatch);
  }

  void _flushBatch() {
    _batchTimer = null;
    if (_disposed || _pendingAspects.isEmpty) return;
    final aspects = _pendingAspects.toList();
    _pendingAspects.clear();
    notify(aspects);
  }

  /// Replays aspects that arrived while the app was hidden, without batching.
  void resume() {
    refreshGate.setForeground(true);
    if (_deferredAspects.isEmpty) return;
    final aspects = _deferredAspects.toList();
    _deferredAspects.clear();
    notify(aspects);
  }

  /// Stops tick-driven rebuilds while hidden. Data still lands in the fields.
  void suspend() => refreshGate.setForeground(false);

  /// Releases every notifier owned by this unit. Repeated calls are safe.
  void dispose() {
    if (_unitDisposed) return;
    _unitDisposed = true;
    _batchTimer?.cancel();
    _batchTimer = null;
    refreshGate.dispose();
    // Views first: their dispose removes listeners from the per-aspect
    // notifiers, which must still be alive to accept removeListener.
    for (final view in _aspectSetChanges.values) {
      view.dispose();
    }
    _aspectSetChanges.clear();
    for (final notifier in _aspectChanges) {
      notifier.dispose();
    }
    _noAspectsChanges.dispose();
    _stateChanges.dispose();
  }
}

/// A [ChangeNotifier] with a public fire method, so the notification unit
/// (which is deliberately not a `ChangeNotifier` itself) can drive its owned
/// notifiers without reaching into protected/visible-for-testing members.
class _UnitNotifier extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// A cached [Listenable] over a set of aspects of one [BoxNotifications].
///
/// It subscribes to each per-aspect notifier and coalesces a call that lands
/// on several of them into one notification. Riverpod bridges wrap this with a
/// `ChangeNotifierProvider`, so there is no listener left behind when a
/// provider scope goes away — the subscription lives only as long as the view.
class _AspectSetChanges extends ChangeNotifier {
  _AspectSetChanges(this._owner, this.aspects) {
    for (final aspect in aspects) {
      _owner._aspectChanges[aspect.index].addListener(_onChanged);
    }
  }

  final BoxNotifications _owner;
  final Set<BoxAspect> aspects;
  int _lastSequence = -1;

  void _onChanged() {
    // Several aspects can land in one `_notify` call. Forward one notification
    // so dependent providers re-read once, after every field has been updated.
    if (_owner._notificationSequence == _lastSequence) return;
    _lastSequence = _owner._notificationSequence;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final aspect in aspects) {
      _owner._aspectChanges[aspect.index].removeListener(_onChanged);
    }
    super.dispose();
  }
}
