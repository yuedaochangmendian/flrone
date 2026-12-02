// Bettbox's missed-update catch-up: the scheduling half. The check is armed
// 5 s after a foreground resume and runs at most once a minute, so a burst of
// lifecycle events cannot turn into a burst of subscription downloads.

import 'dart:async';

import 'package:flrone/services/missed_subscription_check.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTimer implements Timer {
  _FakeTimer(this.callback);

  final void Function() callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;

  void fire() {
    _active = false;
    callback();
  }
}

void main() {
  group('dueGidsFromReply', () {
    test('reads the host gid list and drops non-numbers', () {
      expect(
        dueGidsFromReply({
          'gids': [1, 2.0, '3', null],
        }),
        orderedEquals(<int>[1, 2]),
      );
    });

    test('answers nothing due for a missing or malformed reply', () {
      expect(dueGidsFromReply(null), isEmpty);
      expect(dueGidsFromReply(<String, dynamic>{}), isEmpty);
      expect(dueGidsFromReply({'gids': 'nope'}), isEmpty);
    });
  });

  group('MissedSubscriptionCheck', () {
    late DateTime now;
    late List<_FakeTimer> timers;
    late Duration lastDelay;
    late int runs;

    MissedSubscriptionCheck build({Future<void> Function()? run}) {
      now = DateTime(2026, 12, 2, 12);
      timers = <_FakeTimer>[];
      runs = 0;
      return MissedSubscriptionCheck(
        run:
            run ??
            () async {
              runs++;
            },
        clock: () => now,
        timerFactory: (delay, callback) {
          lastDelay = delay;
          final timer = _FakeTimer(callback);
          timers.add(timer);
          return timer;
        },
      );
    }

    test('arms after the five second grace period', () {
      final check = build();
      check.schedule();
      expect(check.pending, isTrue);
      expect(lastDelay, const Duration(seconds: 5));
      expect(runs, 0, reason: 'nothing runs while the grace period is open');
      timers.single.fire();
      expect(check.pending, isFalse);
    });

    test('runs once the timer fires and throttles the next minute', () async {
      final check = build();
      check.schedule();
      timers.single.fire();
      await Future<void>.delayed(Duration.zero);
      expect(runs, 1);

      check.schedule();
      expect(
        timers,
        hasLength(1),
        reason: 'a resume inside the throttle is ignored',
      );
      expect(check.pending, isFalse);

      now = now.add(const Duration(seconds: 61));
      check.schedule();
      expect(timers, hasLength(2), reason: 'the next minute re-arms the check');
      expect(check.pending, isTrue);
    });

    test('a second resume replaces the pending timer instead of stacking', () {
      final check = build();
      check.schedule();
      check.schedule();
      expect(timers, hasLength(2));
      expect(timers.first.isActive, isFalse);
      expect(timers.last.isActive, isTrue);
      timers.last.fire();
    });

    test('dispose cancels a pending check', () {
      final check = build();
      check.schedule();
      check.dispose();
      expect(check.pending, isFalse);
      expect(timers.single.isActive, isFalse);
    });

    test('cancel drops the pending check and a later resume re-arms it', () {
      final check = build();
      check.schedule();
      check.cancel();
      expect(check.pending, isFalse);
      expect(timers.single.isActive, isFalse);
      check.schedule();
      expect(check.pending, isTrue);
      expect(timers, hasLength(2));
    });

    test(
      'a failing run is logged, never thrown into the lifecycle callback',
      () async {
        final check = build(run: () async => throw StateError('boom'));
        check.schedule();
        timers.single.fire();
        await Future<void>.delayed(Duration.zero);
        expect(check.pending, isFalse);
        // The fire counts for the throttle even when the run failed: the
        // next foreground may retry after the minute, not immediately.
        check.schedule();
        expect(check.pending, isFalse);
        now = now.add(const Duration(seconds: 61));
        check.schedule();
        expect(check.pending, isTrue);
      },
    );
  });
}
