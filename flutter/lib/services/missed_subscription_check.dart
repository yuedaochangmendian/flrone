// Bettbox's missed-update catch-up (`checkAndUpdateMissedProfiles`,
// lib/manager/app_manager.dart): automatic subscription updates only run while
// the app is in front, so a WorkManager poll that fires while it is backgrounded
// or has no document owner does nothing. The next foreground catches up the
// subscriptions that became due meanwhile — 5 s after resume, at most once a
// minute. Like Bettbox, the pending check is cancelled as soon as the app leaves
// the foreground.
//
// This file is the scheduling/parsing half; the controller method
// (`BoxController.refreshDueSubscriptions`) owns the host query and the queue
// hand-off. The due arithmetic (interval, one-minute grace, success-only
// timestamps) lives in Kotlin with the group rows and settings.

import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;

/// Extracts the gids from the host's `subscription.due` reply. The host answers
/// `{gids: [int]}`; any other shape is treated as "nothing due" instead of
/// failing a resume.
List<int> dueGidsFromReply(Object? reply) {
  final raw = reply is Map ? reply['gids'] : null;
  if (raw is! List) return const <int>[];
  return <int>[
    for (final value in raw)
      if (value is num) value.toInt(),
  ];
}

/// One-shot, throttled missed-update check (Bettbox parity).
class MissedSubscriptionCheck {
  MissedSubscriptionCheck({
    required this.run,
    this.delay = const Duration(seconds: 5),
    this.throttle = const Duration(seconds: 60),
    DateTime Function()? clock,
    Timer Function(Duration, void Function())? timerFactory,
  }) : _clock = clock ?? DateTime.now,
       _timerFactory = timerFactory ?? Timer.new;

  /// Enqueues the due subscriptions. Errors are logged, never thrown into the
  /// lifecycle callback.
  final Future<void> Function() run;

  /// The grace period after a resume before the check starts (Bettbox: 5 s).
  final Duration delay;

  /// At most one check per throttle window (Bettbox: 60 s).
  final Duration throttle;

  final DateTime Function() _clock;
  final Timer Function(Duration, void Function()) _timerFactory;

  Timer? _timer;
  DateTime? _lastRun;

  /// Whether a check is armed (diagnostics and tests).
  bool get pending => _timer != null;

  /// Arms the check after [delay], replacing a pending one. A resume inside
  /// [throttle] of the last run is ignored, exactly like Bettbox's
  /// `_shouldCheckMissedUpdates`.
  void schedule() {
    final last = _lastRun;
    if (last != null && _clock().difference(last) < throttle) return;
    _timer?.cancel();
    _timer = _timerFactory(delay, () {
      _timer = null;
      _lastRun = _clock();
      unawaited(
        run().catchError((Object error) {
          debugPrint('missed subscription check failed: $error');
        }),
      );
    });
  }

  void dispose() => cancel();

  /// Cancels a pending check. Bettbox also cancels its missed-update timer
  /// when the app leaves the foreground, so a resume followed by a quick
  /// backgrounding never refreshes behind the user's back.
  void cancel() {
    _timer?.cancel();
    _timer = null;
  }
}
