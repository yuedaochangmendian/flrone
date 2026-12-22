// The status card's delay capsule: bands, states and the tap-to-test run.

import 'dart:async';

import 'package:flrone/components/dashboard_chip.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

DashboardChip _chip(WidgetTester tester, String label) =>
    tester.widget<DashboardChip>(
      find
          .ancestor(of: find.text(label), matching: find.byType(DashboardChip))
          .first,
    );

/// The scheme from the card itself: the label text is not unique (the dash
/// appears in other cells), the chip ancestor is.
ColorScheme _scheme(WidgetTester tester) =>
    Theme.of(tester.element(find.byType(DashboardChip).first)).colorScheme;

void main() {
  testWidgets('the capsule tints its text, not its surface, by latency band', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    for (final (delay, ink) in [
      (120, 'success'),
      (299, 'success'),
      (300, 'warning'),
      (799, 'warning'),
      (800, 'error'),
      (2400, 'error'),
    ]) {
      dashboard.delay = delay;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      expect(find.text('$delay ms'), findsOneWidget);
      final chip = _chip(tester, '$delay ms');
      expect(
        chip.tone,
        DashboardChipTone.idle,
        reason: 'the band must not paint the surface for $delay',
      );
      final scheme = _scheme(tester);
      expect(chip.textColor, switch (ink) {
        'success' => scheme.success,
        'warning' => scheme.warning,
        _ => scheme.error,
      }, reason: 'ink band for $delay');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'connect-only, unreachable and untested read as their own states',
    (tester) async {
      final dashboard = DashboardHarness()..selectedProfileId = 1;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();

      dashboard.delay = -2;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      expect(find.text('Connect OK'), findsOneWidget);
      expect(_chip(tester, 'Connect OK').textColor, _scheme(tester).success);

      dashboard.delay = -1;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      expect(find.text('Unreachable'), findsOneWidget);
      final unreachable = _chip(tester, 'Unreachable');
      expect(unreachable.tone, DashboardChipTone.idle);
      expect(unreachable.textColor, _scheme(tester).error);

      dashboard.delay = 0;
      dashboard.delayTestedAt = 0;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      // Other cells use the same dash; the capsule's own chip is the contract.
      final dash = _chip(tester, '—');
      expect(dash.tone, DashboardChipTone.idle);
      expect(dash.textColor, _scheme(tester).onSurfaceVariant);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a start re-measures the delay and both capsules skeleton together',
    (tester) async {
      final dashboard = DashboardHarness()
        ..selectedProfileId = 1
        ..status = 'Stopped';
      final gate = Completer<bool>();
      dashboard.testGate = gate;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('120 ms'), findsOneWidget);

      // Starting: the egress is cleared, so the network capsule stands in. The
      // delay capsule follows it instead of keeping a number measured before the
      // tunnel came up. Both stand-ins are present — one per capsule.
      dashboard.status = 'Starting';
      dashboard.pushLatency();
      await pumpStatusPanel(tester);
      expect(find.text('Unknown type'), findsNothing);
      expect(find.text('120 ms'), findsNothing);
      expect(find.byType(SkeletonPill), findsNWidgets(2));

      // Started: the card re-measures the selected node through the display-only
      // channel (no document write, no catalog reload), and the skeleton holds
      // until that run answers. The egress probe answers immediately in the
      // harness, so only the delay capsule's own skeleton remains.
      dashboard.status = 'Started';
      dashboard.pushLatency();
      await pumpStatusPanel(tester);
      final tests = dashboard.calls
          .where((call) => call.method == 'groups.test')
          .toList();
      expect(tests, hasLength(1));
      expect(tests.single.arguments, {
        'tag': 'node-a',
        'profileIds': [11],
        'display': true,
      });
      expect(find.byType(SkeletonPill), findsOneWidget);

      gate.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('120 ms'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the capsule sizes to its full label at phone width', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    // The harness renders with the test font, whose glyphs are wider than the
    // device's: a numeric delay and the connect-only label must still fit whole.
    for (final (delay, label) in [(1234, '1234 ms'), (-2, 'Connect OK')]) {
      dashboard.delay = delay;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      final paragraph = tester.renderObject<RenderParagraph>(find.text(label));
      expect(
        paragraph.didExceedMaxLines,
        isFalse,
        reason: '$label must not be ellipsized by a half-width slot',
      );
    }

    // The widest label needs a wider card than the test font fits at 360; give
    // it the room a wide phone has and it must render in full as well.
    tester.view.physicalSize = const Size(480, 800);
    tester.view.devicePixelRatio = 1;
    dashboard.delay = -1;
    dashboard.pushLatency();
    await tester.pumpAndSettle();
    final unreachable = tester.renderObject<RenderParagraph>(
      find.text('Unreachable'),
    );
    expect(unreachable.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no selected node hides the capsule', (tester) async {
    final dashboard = DashboardHarness()..delay = null;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Tap to test latency'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the capsule tests the selected node and refreshes', (
    tester,
  ) async {
    final dashboard = DashboardHarness()
      ..selectedProfileId = 1
      ..delayTag = 'node-a';
    final gate = Completer<bool>();
    dashboard.testGate = gate;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.text('120 ms'), findsOneWidget);

    await tester.tap(find.text('120 ms'));
    await tester.pump();
    // The run is in flight: the capsule stands in as a skeleton and a second
    // tap cannot start another run.
    expect(find.byType(SkeletonPill), findsOneWidget);
    await tester.tap(find.byType(SkeletonPill));
    await tester.pump();
    final tests = dashboard.calls
        .where((call) => call.method == 'groups.test')
        .toList();
    expect(tests, hasLength(1));
    expect(tests.single.arguments, {
      'tag': 'node-a',
      'profileIds': [11],
    });

    // The host answers and pushes the refreshed measurement.
    gate.complete(true);
    dashboard.delay = 85;
    dashboard.pushLatency();
    await tester.pumpAndSettle();
    expect(find.text('85 ms'), findsOneWidget);
    expect(_chip(tester, '85 ms').textColor, _scheme(tester).success);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unfinished run reports and restores the capsule', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    dashboard.testGate = Completer<bool>()..complete(false);
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.text('120 ms'));
    await tester.pumpAndSettle();
    expect(find.text('The test did not finish'), findsOneWidget);
    expect(find.text('120 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the delay capsule hugs the type chip, not the row end', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    // The egress answer carries a short type label; the fixed-width slot used
    // to leave its slack between the chips and push the capsule to the row end.
    expect(find.text('120 ms'), findsOneWidget);
    final typeChip = find.byWidgetPredicate(
      (widget) => widget is DashboardChip && widget.label != '120 ms',
    );
    expect(typeChip, findsOneWidget);
    final typeRight = tester.getTopRight(typeChip).dx;
    final latencyLeft = tester
        .getTopLeft(
          find.ancestor(
            of: find.text('120 ms'),
            matching: find.byType(DashboardChip),
          ),
        )
        .dx;
    expect(
      latencyLeft - typeRight,
      lessThanOrEqualTo(8.0),
      reason: 'the capsule must sit right beside the type chip (6dp gap)',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a start before the selection lands is measured once it arrives',
    (tester) async {
      // The Started push arrives with no selection yet (memberId 0): the due
      // re-measure must wait, not be dropped — the later push that carries the
      // selection starts exactly one display run.
      final dashboard = DashboardHarness()..status = 'Stopped';
      await dashboard.mount(tester);
      await tester.pumpAndSettle();

      dashboard.status = 'Started';
      dashboard.pushLatency();
      await pumpStatusPanel(tester);
      expect(
        dashboard.calls.where((call) => call.method == 'groups.test'),
        isEmpty,
        reason: 'no member id yet: the run must not fire against nothing',
      );

      dashboard.selectedProfileId = 1;
      dashboard.pushLatency();
      await pumpStatusPanel(tester);
      final tests = dashboard.calls
          .where((call) => call.method == 'groups.test')
          .toList();
      expect(tests, hasLength(1));
      expect(tests.single.arguments, {
        'tag': 'node-a',
        'profileIds': [11],
        'display': true,
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a stale run cannot clear the skeleton of the route after it', (
    tester,
  ) async {
    // A manual run is in flight when the transport moves (Stopped): the old
    // run's late answer must not wipe the loading state the new route set.
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    final gate = Completer<bool>();
    dashboard.testGate = gate;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('120 ms'));
    await tester.pump();
    expect(find.byType(SkeletonPill), findsOneWidget);

    // Stop while the run is in flight: the transition's own skeletons take over
    // (both capsules stand in through a start/stop).
    dashboard.status = 'Stopping';
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    expect(find.byType(SkeletonPill), findsNWidgets(2));

    // The old run finishes late: its finally must be a no-op for the new state.
    gate.complete(true);
    await tester.pump();
    expect(find.byType(SkeletonPill), findsNWidgets(2));
    expect(find.text('The test did not finish'), findsNothing);

    // The stop converges; the capsule returns to its last value. A 5 s probe
    // cooldown is armed by the stopped-route probe, so pump fixed frames
    // instead of settling (the cooldown timer never lets pumpAndSettle finish).
    dashboard.status = 'Stopped';
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('120 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a start owed before the selection lands dies with the stop', (
    tester,
  ) async {
    // Started arrives with no selection yet: the re-measure is owed. The user
    // stops before the member id lands — the owed run must not fire against a
    // service that is down (the host would answer with a probe-box session).
    final dashboard = DashboardHarness()..status = 'Stopped';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    dashboard.status = 'Started';
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    expect(
      dashboard.calls.where((call) => call.method == 'groups.test'),
      isEmpty,
    );

    dashboard.status = 'Stopping';
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    dashboard.status = 'Stopped';
    dashboard.selectedProfileId = 1;
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      dashboard.calls.where((call) => call.method == 'groups.test'),
      isEmpty,
      reason: 'the owed start-time run belonged to the route that stopped',
    );
    expect(tester.takeException(), isNull);
  });
}
