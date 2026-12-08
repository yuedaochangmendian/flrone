// The page spacing contract: a caption under a list must share the rows' side
// insets, and a page body must use the same insets, so a wide view does not leave
// text or cards hanging inside the list's margin.

import 'package:flrone/ui/metrics.dart';
import 'package:flrone/ui/view_scope.dart';
import 'package:flutter/widgets.dart';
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

  testWidgets('a caption shares the list insets on a wide view', (
    tester,
  ) async {
    final context = await contextOf(tester, 800);
    final insets = ListInsets.of(context);
    expect(
      insets.margin,
      greaterThan(16),
      reason: 'a wide view widens the inset',
    );
    final caption = listCaptionPaddingOf(context);
    expect(caption.left, insets.margin);
    expect(caption.right, insets.margin);
    expect(caption.top, 8);
    expect(caption.bottom, 0);
  });

  testWidgets('a page body uses the list insets, not a fixed 16', (
    tester,
  ) async {
    final context = await contextOf(tester, 800);
    final body = pageBodyPaddingOf(context, top: 12);
    final insets = ListInsets.of(context);
    expect(body.left, insets.margin);
    expect(body.right, insets.margin);
    expect(body.top, 12);
    expect(body.bottom, greaterThanOrEqualTo(24));
  });

  testWidgets('a compact view keeps the 16 inset', (tester) async {
    final context = await contextOf(tester, 360);
    expect(listCaptionPaddingOf(context).left, 16);
    expect(pageBodyPaddingOf(context).left, 16);
  });
}
