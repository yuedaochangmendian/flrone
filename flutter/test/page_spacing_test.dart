// The page spacing contract: a block a page draws under an InfoHeader shares
// the rows' side insets, and a page body uses the same insets, so a wide view
// does not leave text or cards hanging inside the list's margin. Both are
// Prism's own expressions now — `ListInsets.page` with `infoSectionContentGap`,
// as FlClash's views pad them — plus the app's `boxPagePadding` for a body that
// draws its own list.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<BuildContext> contextOf(WidgetTester tester, double width) async {
    BuildContext? captured;
    final size = Size(width, 900);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(size: size),
        child: ViewScope(
          size: size,
          isMobile: true,
          child: Builder(
            builder: (context) {
              captured = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    return captured!;
  }

  testWidgets('a block under a header shares the list insets on a wide view', (
    tester,
  ) async {
    final context = await contextOf(tester, 800);
    final insets = ListInsets.of(context);
    expect(
      insets.margin,
      greaterThan(16),
      reason: 'a wide view widens the inset',
    );
    final block = context.listInsets.page(top: infoSectionContentGap);
    expect(block.left, insets.margin);
    expect(block.right, insets.margin);
    expect(block.top, 8);
    expect(block.bottom, 0);
  });

  testWidgets('a page body uses the list insets, not a fixed 16', (
    tester,
  ) async {
    final context = await contextOf(tester, 800);
    final body = boxPagePadding(context);
    final insets = ListInsets.of(context);
    expect(body.left, insets.margin);
    expect(body.right, insets.margin);
    expect(body.top, context.contentTopPadding);
    expect(body.bottom, greaterThanOrEqualTo(24));
  });

  testWidgets('a hand-laid sheet starts where a page of sections would', (
    tester,
  ) async {
    final context = await contextOf(tester, 800);
    // A header brings its own gap above, so the block before it gives up that
    // much of the content top: the header's line lands at the content top.
    final top = sectionsTopPaddingOf(context);
    expect(top, context.contentTopPadding - listHeaderPaddingOf(context).top);
    expect(top, lessThan(context.contentTopPadding));
  });

  testWidgets('a compact view keeps the 16 inset', (tester) async {
    final context = await contextOf(tester, 360);
    expect(context.listInsets.page().left, 16);
    expect(boxPagePadding(context).left, 16);
  });
}
