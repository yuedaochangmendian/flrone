// Ported from prism_ui's 2026-11-28 commits: reduced-motion unfold writes the
// value instead of simulating, and RouteMotionHoldMixin replays each held key
// independently. Both are vendored in lib/ui and covered here because the kit's
// own tests are not vendored.

import 'package:flrone/ui/collapsible_section.dart';
import 'package:flrone/ui/route_motion_hold.dart';
import 'package:flrone/ui/surface.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

class _HeldPage extends StatefulWidget {
  const _HeldPage();

  @override
  State<_HeldPage> createState() => _HeldPageState();
}

class _HeldPageState extends State<_HeldPage>
    with RouteMotionHoldMixin<_HeldPage> {
  final applied = <String>[];

  void schedule(String label, {Object? key}) {
    if (key == null) {
      updateWhenRouteSettled(() => applied.add(label));
    } else {
      updateWhenRouteSettled(() => applied.add(label), key: key);
    }
  }

  @override
  Widget build(BuildContext context) => const Text('held');
}

void main() {
  testWidgets('with animate off UnfoldMotion jumps to target without ticking', (
    tester,
  ) async {
    final controller = AnimationController(vsync: tester, value: 1);
    addTearDown(controller.dispose);

    UnfoldMotion.run(controller, open: false, animate: false);
    expect(controller.value, 0);
    expect(controller.isAnimating, isFalse);

    UnfoldMotion.run(controller, open: true, animate: false);
    expect(controller.value, 1);
    expect(controller.isAnimating, isFalse);
  });

  testWidgets(
    'removing a group while it unfolds drops its controller cleanly',
    (tester) async {
      Future<void> pumpGroups(List<String> labels) => tester.pumpWidget(
        TestApp(
          child: Surface(
            child: CustomScrollView(
              slivers: [
                SliverCollapsibleGroups(
                  groups: [
                    for (final label in labels)
                      CollapsibleGroup(key: label, label: label, itemCount: 2),
                  ],
                  itemBuilder: (_, group, index) =>
                      Text('${labels[group]}$index'),
                ),
              ],
            ),
          ),
        ),
      );

      await pumpGroups(['a', 'b']);
      await tester.tap(find.text('b 2'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.hasRunningAnimations, isTrue);

      await pumpGroups(['a']);
      await tester.pump();
      expect(tester.hasRunningAnimations, isFalse);
      expect(find.text('b0'), findsNothing);
    },
  );

  testWidgets('RouteMotionHoldMixin replays each held key independently', (
    tester,
  ) async {
    await tester.pumpWidget(const HostApp(home: _HeldPage()));
    final state = tester.state<_HeldPageState>(find.byType(_HeldPage));
    final navigator = Navigator.of(tester.element(find.byType(_HeldPage)));

    navigator.didStartUserGesture();
    await tester.pump();
    state.schedule('a1', key: 'a');
    state.schedule('a2', key: 'a');
    state.schedule('b1', key: 'b');
    expect(state.applied, isEmpty);

    navigator.didStopUserGesture();
    await tester.pump();
    expect(state.applied, ['a2', 'b1']);
  });
}
