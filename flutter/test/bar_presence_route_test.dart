import 'dart:async';
// A dialog changes the page route's `isCurrent` without moving its motion, so
// a bar item gated on the route has no signal to repaint once the dialog pops
// — the reported "the page's top-right buttons stay gone after closing a
// dialog". `BarItemPresence` listens to the navigator route epoch; these tests
// pin that the app's navigator actually reports through it and that a page's
// action still works after a dialog closes.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  testWidgets('a dialog open and close reaches the bar presence epoch', (
    tester,
  ) async {
    await tester.pumpWidget(
      HostApp(
        home: Builder(
          builder: (context) => Scaffold(
            title: 'Page',
            body: Center(
              child: TextButton(
                onPressed: () => showFloatingDialog<void>(
                  context: context,
                  child: const Text('Dialog body'),
                ),
                child: const Text('open-dialog'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final before = barPresenceRouteEpoch;
    await tester.tap(find.text('open-dialog'));
    await tester.pumpAndSettle();
    expect(find.text('Dialog body'), findsOneWidget);
    expect(
      barPresenceRouteEpoch,
      greaterThan(before),
      reason: 'the dialog push must notify the bar presence observer',
    );

    final opened = barPresenceRouteEpoch;
    Navigator.of(tester.element(find.text('Dialog body'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('Dialog body'), findsNothing);
    expect(
      barPresenceRouteEpoch,
      greaterThan(opened),
      reason: 'the dialog pop must notify the bar presence observer',
    );
    expect(tester.takeException(), isNull);
  });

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
