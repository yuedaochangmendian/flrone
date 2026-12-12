import 'dart:async';

import 'package:flrone/common/status_probe_machine.dart';
import 'package:flutter_test/flutter_test.dart';

StatusRouteSnapshot _snapshot({
  int? routeVersion = 1,
  bool running = true,
  bool remote = false,
  int profileId = 1,
  Object? startedAt = 10,
  Object? status = 'Started',
  Object? mode = 'rule',
  Object? dashboardRemote,
  Object? lanStamp = 'wifi:1',
  List<String> addresses = const ['192.168.1.2'],
  List<Map<String, dynamic>> groups = const [],
}) => StatusRouteSnapshot(
  routeVersion: routeVersion,
  running: running,
  remote: remote,
  selectedConfigurationId: profileId,
  dashboardStartedAt: startedAt,
  dashboardStatus: status,
  dashboardRemote: dashboardRemote,
  dashboardMode: mode,
  lanStamp: lanStamp,
  lanAddresses: addresses,
  groups: groups,
);

void main() {
  group('route stamps', () {
    test('the first snapshot establishes the route without a move', () {
      final machine = StatusProbeMachine();

      final first = machine.noteRoute(_snapshot())!;

      expect(first.changed, isFalse);
      expect(first.selectionMoved, isFalse);
      expect(machine.routeChanged, isFalse);
      expect(machine.ipDue, isTrue);
      // The same facts again are the same route: the card does nothing.
      expect(machine.noteRoute(_snapshot()), isNull);
    });

    test(
      'a host version bump with no route field change is a transport move',
      () {
        final machine = StatusProbeMachine()..noteRoute(_snapshot());

        final change = machine.noteRoute(_snapshot(routeVersion: 2))!;

        expect(change.changed, isTrue);
        expect(change.selectionMoved, isFalse);
        expect(machine.routeChanged, isTrue);
        expect(
          machine.forceProbe,
          isTrue,
          reason: 'a reload may move the exit',
        );
      },
    );

    test('a selection-only move may reuse the answer for that outbound', () {
      final machine = StatusProbeMachine()
        ..noteRoute(_snapshot(routeVersion: 1, profileId: 1));

      final change = machine.noteRoute(
        _snapshot(routeVersion: 2, profileId: 2),
      )!;

      expect(change.changed, isTrue);
      expect(change.selectionMoved, isTrue);
      expect(machine.routeChanged, isTrue);
      expect(machine.selectionMoved, isTrue);
      expect(machine.forceProbe, isFalse, reason: 'A→B→A is the same exit');
    });

    test('a selection round trip keeps reusing that outbound answer', () {
      final machine = StatusProbeMachine()
        ..noteRoute(_snapshot(routeVersion: 1, profileId: 1));
      machine.noteRoute(_snapshot(routeVersion: 2, profileId: 2));
      machine.probeStarted();

      final back = machine.noteRoute(_snapshot(routeVersion: 3, profileId: 1))!;

      expect(back.selectionMoved, isTrue);
      expect(machine.forceProbe, isFalse);
    });

    test('a group selection is part of the selection stamp', () {
      final groupsA = [
        {'tag': 'Proxy', 'selected': 'A'},
        {'tag': 'Auto', 'selected': 'C'},
      ];
      const groupsB = [
        {'tag': 'Proxy', 'selected': 'B'},
        {'tag': 'Auto', 'selected': 'C'},
      ];
      final machine = StatusProbeMachine()
        ..noteRoute(_snapshot(groups: groupsA));

      final change = machine.noteRoute(
        _snapshot(routeVersion: 2, groups: groupsB),
      )!;

      expect(change.selectionMoved, isTrue);
      expect(machine.forceProbe, isFalse);
    });

    test('members sharing one label are still different outbounds', () {
      StatusRouteSnapshot route(int member) => _snapshot(
        groups: [
          {'id': 3, 'tag': 'Proxy', 'selected': 'same', 'selectedId': member},
        ],
      );
      final machine = StatusProbeMachine()..noteRoute(route(11));
      expect(machine.noteRoute(route(12))?.selectionMoved, isTrue);
      expect(machine.noteRoute(route(12)), isNull);
    });

    test('a start/stop transport move is not a selection round trip', () {
      final machine = StatusProbeMachine()..noteRoute(_snapshot());
      machine.probeStarted();

      final change = machine.noteRoute(
        _snapshot(running: false, status: 'Stopped'),
      )!;

      expect(change.selectionMoved, isFalse);
      expect(machine.forceProbe, isTrue);
    });
  });

  group('probe decisions', () {
    test('a manual retry forces a cache bypass until the probe starts', () {
      final machine = StatusProbeMachine()..noteRoute(_snapshot());
      machine.probeStarted();
      expect(machine.ipDue, isFalse);

      machine.requestManualRetry();

      expect(machine.ipDue, isTrue);
      expect(machine.manual, isTrue);
      expect(machine.forceProbe, isTrue);

      machine.probeStarted();

      expect(machine.ipDue, isFalse);
      expect(machine.manual, isFalse);
      expect(machine.forceProbe, isFalse);
    });

    test(
      'a stale answer moves the baseline forward and marks a manual retry',
      () {
        final machine = StatusProbeMachine()..noteRoute(_snapshot());
        machine.probeStarted();
        machine.beginProbe(3);

        expect(machine.discardStale(4), isTrue);
        expect(machine.ipDue, isTrue);
        expect(machine.manual, isTrue);
        expect(
          machine.forceProbe,
          isTrue,
          reason: 'the retry bypasses the cache',
        );

        // The retry may still read the stale dashboard version; the baseline stays at 4.
        machine.beginProbe(3);
        expect(machine.discardStale(4), isFalse);
        expect(machine.discardStale(3), isTrue);
      },
    );

    test('unknown route versions cannot prove staleness', () {
      final machine = StatusProbeMachine();

      machine.beginProbe(null);
      expect(machine.discardStale(4), isFalse);
      machine.beginProbe(3);
      expect(machine.discardStale(null), isFalse);
    });

    test('an accepted answer does not schedule another probe', () {
      final machine = StatusProbeMachine()..noteRoute(_snapshot());
      machine.probeStarted();
      machine.beginProbe(1);

      expect(machine.discardStale(1), isFalse);
      expect(machine.ipDue, isFalse);
      expect(machine.manual, isFalse);
    });
  });

  group('failure confirmation', () {
    test('one failure under a version is held; the second is painted', () {
      final machine = StatusProbeMachine()..beginProbe(5);

      expect(machine.failure(5, timeout: false), isFalse);
      expect(machine.failure(5, timeout: false), isTrue);
    });

    test('a timeout that spent its budget paints at once', () {
      final machine = StatusProbeMachine()..beginProbe(5);

      expect(machine.failure(5, timeout: true), isTrue);
    });

    test('a cold-start failure paints at once (P1-4)', () {
      final machine = StatusProbeMachine()..beginProbe(5);

      // Nothing was ever painted: suppressing this failure would only add the
      // retry's whole budget to the card's first answer.
      expect(machine.failure(5, timeout: false, coldStart: true), isTrue);
      // The rule is per-call: an established route keeps the confirmation.
      expect(machine.failure(5, timeout: false), isFalse);
      expect(machine.failure(5, timeout: false), isTrue);
    });

    test('a failure under another route version starts a new confirmation', () {
      final machine = StatusProbeMachine()..beginProbe(5);

      expect(machine.failure(5, timeout: false), isFalse);
      expect(machine.failure(6, timeout: false), isFalse);
      expect(machine.failure(6, timeout: false), isTrue);
    });

    test('success clears an unconfirmed failure', () {
      final machine = StatusProbeMachine()..beginProbe(5);

      expect(machine.failure(5, timeout: false), isFalse);
      machine.success();
      expect(machine.failure(5, timeout: false), isFalse);
      expect(machine.failure(5, timeout: false), isTrue);
    });
  });

  group('timeout classification', () {
    test('a TimeoutException is accepted without consulting the message', () {
      var describes = 0;

      expect(
        probeTimedOut(TimeoutException('x'), () {
          describes++;
          return '';
        }),
        isTrue,
      );
      expect(describes, 0);
    });

    test('the host timeout messages are recognised case-insensitively', () {
      final error = Exception('probe');

      expect(probeTimedOut(error, () => 'Read timed out'), isTrue);
      expect(probeTimedOut(error, () => 'request Timeout'), isTrue);
      expect(probeTimedOut(error, () => 'Connection refused'), isFalse);
    });
  });
}
