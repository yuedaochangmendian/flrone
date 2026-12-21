// Start toggle, morph and focus ring. Split from status_panel_test.dart.

import 'dart:ui' as ui;

import 'package:flrone/widgets.dart';
import 'package:flrone/components/bloom_start_toggle.dart';
import 'package:flrone/components/shape_badge.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/ui/shapes/shapes.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets('badge focus ring paints above an opaque child', (tester) async {
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: ShapeBadge(
              shape: MaterialShapes.clover4Leaf,
              color: const Color(0xff2196f3),
              size: 48,
              ring: const BorderSide(
                color: Color(0xffff0000),
                width: 2,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
              child: const ColoredBox(
                color: Colors.white,
                child: SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = boundary.toImageSync();
    try {
      final data = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      var redPixels = 0;
      for (var i = 0; i < data.lengthInBytes; i += 4) {
        if (data.getUint8(i) == 255 &&
            data.getUint8(i + 1) == 0 &&
            data.getUint8(i + 2) == 0) {
          redPixels++;
        }
      }
      expect(
        redPixels,
        greaterThan(50),
        reason: 'An opaque child must not hide the focus outline',
      );
      final center = (24 * image.width + 24) * 4;
      expect(
        [
          data.getUint8(center),
          data.getUint8(center + 1),
          data.getUint8(center + 2),
        ],
        [255, 255, 255],
        reason: 'Foreground painting must not refill the shape over its child',
      );
    } finally {
      image.dispose();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the IP probe starts during the start morph, not after it', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..status = 'Stopped';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    dashboard.calls.clear();

    await tester.tap(find.byTooltip('Start'));
    await tester.pump();
    dashboard.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Profile'},
      ],
    });
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Started',
        'selectedProfileId': 1,
        'routeVersion': dashboard.routeVersion,
      },
    });
    await tester.pump();
    // The settle gate is 120 ms; the morph runs 450 ms. The probe must already be
    // in flight while the button is still turning.
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.egress'),
      isNotEmpty,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('start is disabled until a usable profile is selected', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..status = 'Stopped';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final toggle = find.byTooltip('Start');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'service.start'),
      isEmpty,
    );
    expect(dashboard.ids, hasLength(1));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.byKey(const Key('country-badge-flag')), findsOneWidget);
    expect(find.textContaining('London'), findsOneWidget);
    expect(find.text('120 ms'), findsOneWidget);
    expect(find.text('Not running'), findsOneWidget);
    dashboard.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Profile'},
      ],
    });
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Stopped',
        'selectedProfileId': 1,
        // The host stamps every dashboard map; omitting it would move the route version to
        // "unknown" and legitimately re-probe.
        'routeVersion': dashboard.routeVersion,
      },
    });
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    final start = find.bySemanticsLabel('Start');
    expect(start, findsOneWidget);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'service.start'),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the toggle follows FlClash: live through the transition, tap flips the shape',
    (tester) async {
      // FlClash's `_StartToggle` gets `enabled: hasProfile` and flips `isStart`
      // on the tap frame (`_setLocalRunning`): the morph is the feedback and the
      // button never greys out. The old card locked the button for the whole
      // transition and morphed only after the event arrived.
      final dashboard = DashboardHarness()..status = 'Started';
      await dashboard.mount(tester);
      dashboard.events.add({
        'type': 'profiles',
        'value': [
          {'id': 1, 'name': 'Profile'},
        ],
      });
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started', 'selectedProfileId': 1},
      });
      await tester.pumpAndSettle();
      BloomStartToggle button() =>
          tester.widget<BloomStartToggle>(find.byType(BloomStartToggle));
      expect(button().running, isTrue);
      expect(button().enabled, isTrue);

      // Tap to stop: the shape flips on the tap frame — before any service
      // event has arrived — and the button stays enabled.
      await tester.tap(find.byType(BloomStartToggle));
      await tester.pump();
      expect(button().running, isFalse, reason: 'the tap frame owns the morph');
      expect(
        button().enabled,
        isTrue,
        reason: 'no grey-out during the transition',
      );

      // The chain reports Stopping; a tap during the transition is a cancel
      // (asks to run again) instead of being swallowed. The wire carries the
      // full dashboard map (as the host's dashboardWire does) — a partial map
      // would replace the whole dashboard, dropping the selection.
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopping', 'selectedProfileId': 1},
      });
      await tester.pump();
      expect(button().enabled, isTrue);
      await tester.tap(find.byType(BloomStartToggle));
      await tester.pump();
      expect(
        button().running,
        isTrue,
        reason: 'the second tap flips the intent again',
      );
      // The host never reports Started here, so the card keeps its loading
      // skeleton pulsing; pump fixed frames instead of settling (the skeleton
      // animates forever while the transition never converges).
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      final methods = dashboard.calls.map((call) => call.method).toList();
      expect(methods.where((method) => method == 'service.stop'), hasLength(1));
      expect(
        methods.where((method) => method == 'service.start'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );
}
