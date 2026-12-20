// A form's confirmation action is the bar's primary action, laid out on
// Prism's own terms: never folded into the overflow menu, placed last of the
// bar's buttons, and sharing the bar's capsule group with the action before it
// when there is one. What does not fit beside it folds into the overflow menu
// by name. (flrone once stood every action out of the group as its own round
// button; syncing Prism put upstream's layout back, FlClash's with it.)

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

const _view = Size(400, 800);

/// Puts the test on a phone view, where the bar has the least room.
void _phone(WidgetTester tester) {
  tester.view.physicalSize = _view;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _bar({
  IconButtonData? confirmation,
  List<IconButtonData> icons = const [],
}) => TestApp(
  child: Scaffold(
    title: 'Edit',
    body: const SizedBox.expand(),
    confirmationAction: confirmation,
    iconActions: icons,
  ),
);

IconButtonData _action(String tooltip, Glyph glyph) =>
    IconButtonData(glyph: glyph, tooltip: tooltip, onPressed: () {});

List<String> _barButtons(WidgetTester tester) => [
  for (final element in find.byType(AppBarActionButton).evaluate())
    (element.widget as AppBarActionButton).data.tooltip!,
];

/// Opens the bar's overflow menu and returns the labels it lists.
Future<List<String>> _openOverflow(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More'));
  await tester.pumpAndSettle();
  final menu = tester.widget<PopupMenu>(find.byType(PopupMenu));
  return [for (final item in menu.items) item.label];
}

void main() {
  testWidgets('a confirmation is in the bar, whatever else would not fit', (
    tester,
  ) async {
    _phone(tester);
    var saved = 0;
    await tester.pumpWidget(
      _bar(
        confirmation: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: 'Save',
          onPressed: () => saved++,
        ),
        icons: [
          _action('Add rule', AppGlyphs.add),
          _action('Reset rules', AppGlyphs.reset),
          _action('Refresh', AppGlyphs.refresh),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // The bar holds three buttons, one of them the overflow; the confirmation
    // is one of the two that stay, and it is the last of them.
    expect(_barButtons(tester), ['Add rule', 'Save']);
    expect(find.byTooltip('Reset rules'), findsNothing);

    await tester.tap(find.byTooltip('Save'));
    await tester.pump();
    expect(saved, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('what does not fit beside the confirmation folds by name', (
    tester,
  ) async {
    _phone(tester);
    await tester.pumpWidget(
      _bar(
        confirmation: _action('Save', AppGlyphs.check),
        icons: [
          _action('Add rule', AppGlyphs.add),
          _action('Reset rules', AppGlyphs.reset),
          _action('Refresh', AppGlyphs.refresh),
        ],
      ),
    );
    await tester.pumpAndSettle();

    final labels = await _openOverflow(tester);
    expect(labels, ['Reset rules', 'Refresh']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the first two bar buttons share the capsule group', (
    tester,
  ) async {
    _phone(tester);
    await tester.pumpWidget(
      _bar(
        confirmation: _action('Save', AppGlyphs.check),
        icons: [_action('Add rule', AppGlyphs.add)],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(TonalButtonGroup), findsOneWidget);
    for (final tip in ['Add rule', 'Save']) {
      expect(
        find.descendant(
          of: find.byType(TonalButtonGroup),
          matching: find.byTooltip(tip),
        ),
        findsOneWidget,
        reason: '$tip is a segment of the group',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a lone confirmation is a single button of its own', (
    tester,
  ) async {
    _phone(tester);
    await tester.pumpWidget(
      _bar(confirmation: _action('Save', AppGlyphs.check)),
    );
    await tester.pumpAndSettle();

    // A group takes two; alone, the confirmation is the bar's one button.
    expect(_barButtons(tester), ['Save']);
    expect(find.byType(TonalButtonGroup), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('no bar button sits under another', (tester) async {
    _phone(tester);
    await tester.pumpWidget(
      _bar(
        confirmation: _action('Save', AppGlyphs.check),
        icons: [
          _action('Add rule', AppGlyphs.add),
          _action('Reset rules', AppGlyphs.reset),
          _action('Refresh', AppGlyphs.refresh),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // The segments of a group lie end to end and the overflow button stands
    // apart: whichever two are taken, their hit areas do not overlap.
    final rects = {
      for (final tip in [..._barButtons(tester), 'More'])
        tip: tester.getRect(find.byTooltip(tip)),
    };
    expect(rects.length, 3, reason: 'two bar buttons and the overflow');
    for (final (a, first) in rects.entries.map((e) => (e.key, e.value))) {
      for (final (b, second) in rects.entries.map((e) => (e.key, e.value))) {
        if (a.compareTo(b) < 0) {
          expect(
            first.overlaps(second),
            isFalse,
            reason: '$a ($first) must not sit under $b ($second)',
          );
        }
      }
    }
    expect(tester.takeException(), isNull);
  });
}
