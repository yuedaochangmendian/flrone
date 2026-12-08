// Every page's first caption lands at the same height. Two conventions used to
// run in parallel: pages drawing their own list compensated with
// context.sectionsTopPadding, while BoxPage paid contentTopPadding plus the
// caption's own top gap, so a page opening on a caption sat lower than the rest.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<EdgeInsets> paddingOf(
    WidgetTester tester,
    List<Widget> children,
  ) async {
    await tester.pumpWidget(
      TestApp(
        child: BoxPage(title: 'Page', children: children),
      ),
    );
    await tester.pump();
    final list = tester.widget<ListView>(find.byType(ListView));
    return list.padding!.resolve(TextDirection.ltr);
  }

  testWidgets('a body opening on a caption subtracts the caption gap once', (
    tester,
  ) async {
    final padding = await paddingOf(tester, [
      generateSection(
        title: 'Group',
        items: [ListItem(title: Text('Row'))],
      ),
    ]);
    final context = tester.element(find.byType(ListView));
    expect(padding.top, context.sectionsTopPadding);
    expect(padding.top, lessThan(context.contentTopPadding));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a body opening on a plain row keeps the full content gap', (
    tester,
  ) async {
    final padding = await paddingOf(tester, [
      generateSection(items: [ListItem(title: Text('Row'))]),
    ]);
    final context = tester.element(find.byType(ListView));
    expect(padding.top, context.contentTopPadding);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an empty leading section does not count as the first caption', (
    tester,
  ) async {
    final padding = await paddingOf(tester, [
      generateSection(title: 'Empty', items: const []),
      generateSection(items: [ListItem(title: Text('Row'))]),
    ]);
    final context = tester.element(find.byType(ListView));
    expect(padding.top, context.contentTopPadding);
    expect(tester.takeException(), isNull);
  });
}
