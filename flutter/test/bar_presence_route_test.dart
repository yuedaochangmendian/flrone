import 'dart:async';
// A dialog changes the page route's `isCurrent` without moving its motion, so
// a bar item gated on the route can have no signal to repaint once the dialog
// pops — the once reported "the page's top-right buttons stay gone after
// closing a dialog". This pins the outcome on Prism as upstream ships it: a
// page's action is back and works after its dialog closes.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  testWidgets('a page action still responds after its dialog closes', (
    tester,
  ) async {
    var opened = 0;

    await tester.pumpWidget(
      HostApp(
        home: Builder(
          builder: (context) => Scaffold(
            title: 'Page',
            body: const SizedBox.expand(),
            iconActions: [
              IconButtonData(
                glyph: AppGlyphs.add,
                tooltip: 'New',
                onPressed: () {
                  opened++;
                  unawaited(
                    showFloatingDialog<void>(
                      context: context,
                      child: const Text('Dialog body'),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('New'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.text('Dialog body'), findsOneWidget);

    Navigator.of(tester.element(find.text('Dialog body'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Dialog body'), findsNothing);

    // The action must be back: a stale gate would leave it unhittable.
    await tester.tap(find.byTooltip('New'));
    await tester.pumpAndSettle();
    expect(opened, 2);
    expect(find.text('Dialog body'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
