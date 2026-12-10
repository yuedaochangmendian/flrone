// The status card's delay capsule: bands, states and the tap-to-test run.

import 'dart:async';

import 'package:flrone/components/dashboard_chip.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

DashboardChip _chip(WidgetTester tester, String label) =>
    tester.widget<DashboardChip>(
      find.ancestor(of: find.text(label), matching: find.byType(DashboardChip)),
    );

void main() {
  testWidgets('the capsule colors by latency band', (tester) async {
    final dashboard = DashboardHarness()..selectedProfileId = 1;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();

    for (final (delay, tone) in [
      (120, DashboardChipTone.ok),
      (299, DashboardChipTone.ok),
      (300, DashboardChipTone.warn),
      (799, DashboardChipTone.warn),
      (800, DashboardChipTone.error),
      (2400, DashboardChipTone.error),
    ]) {
      dashboard.delay = delay;
      dashboard.pushLatency();
      await tester.pumpAndSettle();
      expect(find.text('$delay ms'), findsOneWidget);
      expect(_chip(tester, '$delay ms').tone, tone, reason: 'band for $delay');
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
    expect(_chip(tester, 'Connect OK').tone, DashboardChipTone.ok);

    dashboard.delay = -1;
    dashboard.pushLatency();
    await tester.pumpAndSettle();
    expect(find.text('Unreachable'), findsOneWidget);
    expect(_chip(tester, 'Unreachable').tone, DashboardChipTone.error);

    dashboard.delay = 0;
    dashboard.delayTestedAt = 0;
    dashboard.pushLatency();
    await tester.pumpAndSettle();
    // Other cells use the same dash; the capsule's own chip is the contract.
    final dash = _chip(tester, '—');
    expect(dash.tone, DashboardChipTone.idle);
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
    expect(_chip(tester, '85 ms').tone, DashboardChipTone.ok);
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