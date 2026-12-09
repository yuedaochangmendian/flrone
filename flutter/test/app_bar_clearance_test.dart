// Lifting a body clear of the app bar is three jobs, not one: pad the top, drop
// the top inset from the media query, and zero the floating-bar scope. Padding
// alone leaves a descendant that asks where the bar ends counting it twice.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('AppBarClearance pads once and clears the inset for its child', (
    tester,
  ) async {
    late BuildContext inner;
    late double outerInset;
    await tester.pumpWidget(
      TestApp(
        child: MediaQuery(
          data: const MediaQueryData(padding: EdgeInsets.only(top: 24)),
          child: Builder(
            builder: (context) {
              outerInset = context.appBarInset;
              return AppBarClearance(
                child: Builder(
                  builder: (context) {
                    inner = context;
                    return const SizedBox(height: 10, width: 10);
                  },
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pump();

    expect(outerInset, greaterThan(0));
    // The child is pushed down by exactly the bar's height.
    expect(tester.getTopLeft(find.byType(SizedBox)).dy, outerInset);
    // And it no longer sees the bar: neither the scope nor the media query.
    expect(inner.appBarInset, 0);
    expect(MediaQuery.paddingOf(inner).top, 0);
    expect(tester.takeException(), isNull);
  });
}
