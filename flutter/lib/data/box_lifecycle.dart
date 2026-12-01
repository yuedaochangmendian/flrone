import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../box_types.dart' show Json;
import '../core/kernel_control.dart' show KernelControl;

/// The kernel attach/lifecycle unit extracted from [BoxController].
///
/// It owns the events subscription, the kernel-events subscription, the
/// one-shot startup warm-up retry and the dashboard-driven reconnect. The
/// controller keeps the public `attachKernel`/`setUiVisible` surface and the
/// `ready`-result application; this unit only owns the transport lifecycle, so
/// it never imports `box.dart`.
///
/// Every callback is supplied by the controller: [onEvent] applies a channel
/// event, [onKernelEvent] applies a kernel event (including the logs special
/// cases), [onError] is the controller's `report`, and [onConnectFailed] is the
/// one explicit notification a failed `connect()` used to make during startup.
/// [call] is the controller's channel bridge, used only by [setUiVisible].
class BoxLifecycle {
  BoxLifecycle({
    required Stream<dynamic> events,
    required KernelControl Function() kernel,
    required bool Function() isDisposed,
    required void Function(dynamic event) onEvent,
    required void Function(Map<String, dynamic> event) onKernelEvent,
    required void Function(Object error) onError,
    required void Function() onConnectFailed,
    required Future<void> Function() rearmConnections,
    required Future<dynamic> Function(String method, [Json? args]) call,
  }) : _events = events,
       _kernel = kernel,
       _isDisposed = isDisposed,
       _onEvent = onEvent,
       _onKernelEvent = onKernelEvent,
       _onError = onError,
       _onConnectFailed = onConnectFailed,
       _rearmConnections = rearmConnections,
       _call = call;

  /// How long an on-demand attach waits for the service engine's port.
  static const attachTimeout = Duration(seconds: 10);

  /// The wait before the startup attach's one retry. A mutable seam only so a
  /// test need not sleep through the engine prewarm window.
  @visibleForTesting
  static Duration attachRetryDelay = const Duration(seconds: 3);

  final Stream<dynamic> _events;
  final KernelControl Function() _kernel;
  final bool Function() _isDisposed;
  final void Function(dynamic event) _onEvent;
  final void Function(Map<String, dynamic> event) _onKernelEvent;
  final void Function(Object error) _onError;
  final void Function() _onConnectFailed;
  final Future<void> Function() _rearmConnections;
  final Future<dynamic> Function(String method, [Json? args]) _call;

  StreamSubscription<dynamic>? _subscription;
  StreamSubscription<Map<String, dynamic>>? _kernelEvents;

  /// The one startup warm-up chain, so a second `start()` cannot stack one.
  Future<void>? _warmAttach;

  bool _disposed = false;

  /// Whether the kernel event listener is installed — the speed card's
  /// `eventsAttached` diagnostic, and the reconnect guard.
  bool get eventsAttached => _kernelEvents != null;

  /// Rebuilds both subscriptions and makes the non-blocking startup attach.
  ///
  /// The kernel listener is installed before `connect()` even when the connect
  /// fails: a later path may connect successfully without passing through
  /// here, and a live proxy with no listener drops every driver event.
  /// Starting the warm-up is conditional on a remote kernel, and never starts
  /// the tunnel.
  Future<void> start() async {
    await _subscription?.cancel();
    _subscription = _events.listen(_onEvent, onError: _onError);
    await _kernelEvents?.cancel();
    _kernelEvents = null;
    _attachKernelEvents();
    try {
      await _kernel().connect();
    } catch (_) {
      // The kernel service engine is optional (unit tests, an engine that has
      // not started yet, or a platform that did not spawn it). Only a kernel
      // call reports the unavailable service; startup itself is not an error.
      _onConnectFailed();
    }
    if (_kernel().remote) unawaited(_warmKernelAttach());
  }

  /// Subscribes this UI engine to the kernel events the service engine
  /// forwards. Idempotent: two installs would double-count every event.
  void _attachKernelEvents() {
    if (_kernelEvents != null) return;
    _kernelEvents = _kernel().events.listen(_onKernelEvent, onError: _onError);
  }

  /// Connects the kernel proxy and guarantees the event listener is installed,
  /// whichever path needed the connection. The feed re-arm is deliberately
  /// unawaited: attaching must not block the caller on a channel round trip.
  Future<void> attach({Duration timeout = Duration.zero}) async {
    _attachKernelEvents();
    await _kernel().connect(timeout: timeout);
    unawaited(_rearmConnections());
  }

  /// Attaches the cross-engine action bus in the background, once.
  ///
  /// [start] already made the non-blocking first attempt, so this is the one
  /// retry for a launch that beat the prewarm — strictly unawaited, because
  /// the first frame must not wait for an engine and a failure is not a
  /// startup error (a route call attaches on demand, the start path
  /// reconnects). Never starts the box.
  Future<void> _warmKernelAttach() {
    final pending = _warmAttach;
    if (pending != null) return pending;
    final future = _runKernelWarmup();
    _warmAttach = future;
    return future.whenComplete(() {
      if (identical(_warmAttach, future)) _warmAttach = null;
    });
  }

  Future<void> _runKernelWarmup() async {
    try {
      if (_kernel().attached != null || _isDisposed()) return;
      await Future<void>.delayed(attachRetryDelay);
      if (_kernel().attached != null || _isDisposed()) return;
      await attach(timeout: attachTimeout);
    } catch (_) {
      // Still no engine (or the launch is going away): a route call attaches
      // on demand later, so there is nothing to report at launch.
    }
  }

  /// The dashboard says the tunnel is up but the proxy is not delivering yet:
  /// not connected, or connected by a path that never installed the listener.
  /// Cheap to retry and idempotent: a failed lookup means the engine is still
  /// booting, and the next dashboard change tries again.
  Future<void> reconnect() async {
    if (eventsAttached && _kernel().ffiMode) return;
    try {
      await attach();
    } catch (_) {
      // The next dashboard event retries.
    }
  }

  /// Tells the host whether the UI can be seen. Fire-and-forget on purpose: a
  /// lifecycle callback must not wait on a channel round trip.
  void setUiVisible(bool visible) {
    unawaited(
      _call('ui.visible', {'visible': visible}).catchError((Object _) {}),
    );
  }

  /// Cancels both subscriptions and makes the unit inert. Idempotent.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _subscription?.cancel();
    _subscription = null;
    _kernelEvents?.cancel();
    _kernelEvents = null;
  }
}
