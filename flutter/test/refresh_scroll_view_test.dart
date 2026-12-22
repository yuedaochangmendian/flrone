import 'package:flrone/components/refresh_scroll_view.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void _phoneLayout(WidgetTester tester) {
  tester.view.physicalSize = const Size(400, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

ScrollController _controller(WidgetTester tester) {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  Widget view({
    required ScrollController controller,
    Future<void> Function()? onRefresh,
    VoidCallback? onArmed,
    bool bounces = false,
    bool refreshing = false,
  }) => TestApp(
    child: SizedBox.expand(
      child: RefreshScrollView(
        controller: controller,
        padding: const EdgeInsets.only(top: 12, bottom: 24),
        semanticChildCount: 40,
        glyph: AppGlyphs.bolt,
        label: 'Test latency',
        refreshingLabel: 'Testing now',
        bounces: bounces,
        onArmed: onArmed,
        refreshing: refreshing,
        onRefresh: onRefresh,
        sliver: SliverGrid.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 2,
            mainAxisExtent: 96,
          ),
          itemCount: 40,
          itemBuilder: (_, index) => Center(child: Text('row $index')),
        ),
      ),
    ),
  );

  testWidgets('pulling past the threshold arms and refreshes', (tester) async {
    _phoneLayout(tester);
    final controller = _controller(tester);
    var refreshes = 0;
    var armed = 0;
    await tester.pumpWidget(
      view(
        controller: controller,
        onArmed: () => armed++,
        onRefresh: () async => refreshes++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(armed, 1);
    expect(refreshes, 1);

    // Scrolling the list up never refreshes.
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(armed, 1);
    expect(refreshes, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a short pull withdraws without refreshing', (tester) async {
    _phoneLayout(tester);
    final controller = _controller(tester);
    var refreshes = 0;
    await tester.pumpWidget(
      view(controller: controller, onRefresh: () async => refreshes++),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 90));
    await tester.pumpAndSettle();
    expect(refreshes, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('without onRefresh the view neither pulls nor bounces', (
    tester,
  ) async {
    final controller = _controller(tester);
    await tester.pumpWidget(view(controller: controller));
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    expect(scroll.physics, isNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('bounces alone keeps the pull physics without refreshing', (
    tester,
  ) async {
    final controller = _controller(tester);
    await tester.pumpWidget(view(controller: controller, bounces: true));
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    expect(scroll.physics, isNotNull);
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
