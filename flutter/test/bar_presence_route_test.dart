import 'dart:async';
// The bar-presence gate has to be read at paint time, and the app's navigator
// has to report route changes to it.
//
// A bar item a card route lifts into the root overlay is painted there, not in
// its page, so it can outlive the page it belongs to. `IgnorePointer` only
// stops taps, and a build-time visibility gate only rebuilds when the route's
// motion notifies — which a dialog push or pop does not do. What is left is a
// lifted copy still painting at its last placement over whatever page came
// next: the reported "the previous page's buttons on every tools page".
//
// These pin both halves: the app's navigator reports through the epoch, and a
// page's action is back and works after its dialog closes.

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
