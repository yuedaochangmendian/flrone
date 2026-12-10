// A segmented control's selection thumb is a control transition: under the
// system's reduce-motion setting it must move at once, the way ConnectedButton
// and the other connected controls do. The control is prism's iOS spring
// thumb; these cases pin the behaviour, not the old pill implementation.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

Widget _control({required String value, required bool reduceMotion}) => TestApp(
  child: MediaQuery(
    data: MediaQueryData(disableAnimations: reduceMotion),
    child: Center(
      child: SizedBox(
        width: 304,
        child: SegmentedControl<String>(
          segments: const [('a', 'Alpha'), ('b', 'Beta')],
          value: value,
          onChanged: (_) {},
        ),
      ),
    ),
  ),
);

Finder _controlFinder() => find.byType(SegmentedControl<String>);

Finder _thumb() => find.descendant(
  of: _controlFinder(),
  matching: find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == '_Thumb',
  ),
);

Finder _segment(int index) => find
    .descendant(of: _controlFinder(), matching: find.byType(PressSurface))
    .at(index);

void main() {
  testWidgets('segmented selection animates with motion allowed', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_control(value: 'a', reduceMotion: false));
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_thumb()).left,
      moreOrLessEquals(tester.getRect(_segment(0)).left),
    );

    // A new value starts the spring: one frame in, the thumb is still short of
    // the second segment; it arrives once the spring settles.
    await tester.pumpWidget(_control(value: 'b', reduceMotion: false));
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      tester.getRect(_thumb()).left,
      lessThan(tester.getRect(_segment(1)).left - 1),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(_thumb()).left,
      moreOrLessEquals(tester.getRect(_segment(1)).left),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('segmented selection collapses under reduce motion', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_control(value: 'a', reduceMotion: true));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_control(value: 'b', reduceMotion: true));
    expect(
      tester.getRect(_thumb()).left,
      moreOrLessEquals(tester.getRect(_segment(1)).left),
    );
    expect(tester.takeException(), isNull);
  });
}
