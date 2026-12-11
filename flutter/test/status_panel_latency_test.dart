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
          .ancestor(
            of: find.text(label),
            matching: find.byType(DashboardChip),
          )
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
      expect(
        chip.textColor,
        switch (ink) {
          'success' => scheme.success,
          'warning' => scheme.warning,
          _ => scheme.error,
        },
        reason: 'ink band for $delay',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('connect-only, unreachable and untested read as their own states', (
    tester,
  ) async {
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
  });

  testWidgets('a start re-measures the delay and both capsules skeleton together', (
    tester,
  ) async {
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
    // tunnel came up.
    dashboard.status = 'Starting';
    dashboard.pushLatency();
    await pumpStatusPanel(tester);
    expect(find.text('Unknown type'), findsNothing);
    expect(find.text('120 ms'), findsNothing);
    expect(find.byType(SkeletonPill), findsWidgets);

    // Started: the card re-measures the selected node, and the skeleton holds
    // until that run answers.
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
    });
    expect(find.byType(SkeletonPill), findsWidgets);

    gate.complete(true);
    await tester.pumpAndSettle();
    expect(find.text('120 ms'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the capsule sizes to its full label at phone width', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    // The harness renders with the test font, whose glyphs are wider than the
    // device's: a numeric delay and the connect-only label must still fit whole.
    for (final (delay, label) in [
      (1234, '1234 ms'),
      (-2, 'Connect OK'),
    ]) {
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
}
