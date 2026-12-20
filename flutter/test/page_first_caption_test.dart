// Every page's first card lands at one height below the bar, whether the page
// opens on a caption or on a plain row: Prism's SectionsView, which BoxPage lays
// its sections in, keeps a header's room above the page's lead section either
// way. Before it, two conventions ran in parallel and a page opening on a plain
// row sat a header's gap lower than the rest.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// Where the body's list starts, where its first caption's line starts and
  /// where its first card starts, as offsets from the top of the page.
  Future<({double list, double card, double? caption})> layoutOf(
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
    final header = find.byType(ListHeader);
    return (
      list: list.padding!.resolve(TextDirection.ltr).top,
      card: tester.getTopLeft(find.byType(Card).first).dy,
      // The line itself: a header's box opens with the gap it keeps above.
      caption: header.evaluate().isEmpty
          ? null
          : tester
                .getTopLeft(
                  find
                      .descendant(of: header, matching: find.byType(Text))
                      .first,
                )
                .dy,
    );
  }

  final captioned = [
    generateSection(
      title: 'Group',
      items: [ListItem(title: Text('Row'))],
    ),
  ];
  final plain = [
    generateSection(items: [ListItem(title: Text('Row'))]),
  ];

  testWidgets('a page opening on a caption puts its line at the content top', (
    tester,
  ) async {
    final layout = await layoutOf(tester, captioned);
    final context = tester.element(find.byType(ListView));
    // The list gives up the caption's own gap; the caption adds it back.
    expect(
      layout.list,
      context.contentTopPadding - listHeaderPaddingOf(context).top,
    );
    expect(layout.caption, context.contentTopPadding);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a page opening on a plain row lands its card at the same place',
    (tester) async {
      final onCaption = await layoutOf(tester, captioned);
      final onRow = await layoutOf(tester, plain);
      final context = tester.element(find.byType(ListView));
      expect(
        onRow.list,
        context.contentTopPadding - listHeaderPaddingOf(context).top,
      );
      expect(onRow.caption, isNull);
      expect(
        onRow.card,
        moreOrLessEquals(onCaption.card, epsilon: 0.01),
        reason:
            'an untitled lead section keeps the header room a caption takes',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('an empty leading section still takes the lead', (tester) async {
    final layout = await layoutOf(tester, [
      generateSection(title: 'Empty', items: const []),
      ...plain,
    ]);
    final context = tester.element(find.byType(ListView));
    // The empty section is the page's lead, so the row's section is an
    // ordinary one: a plain gap, and the card right at the content top.
    expect(
      layout.card,
      moreOrLessEquals(context.contentTopPadding, epsilon: 0.01),
    );
    expect(tester.takeException(), isNull);
  });
}
