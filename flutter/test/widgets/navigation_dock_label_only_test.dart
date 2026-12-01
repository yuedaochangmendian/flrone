import 'package:flrone/ui/icons/icons.dart';
import 'package:flrone/ui/prism_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<List<int>> pumpBar(
    WidgetTester tester, {
    required double width,
    TextScaler? textScaler,
  }) async {
    final selected = <int>[];
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget bar = SizedBox(
      width: width,
      height: 62,
      child: FloatingNavigationBar(
        labelOnly: true,
        destinations: const [
          NavigationDockDestination(label: 'Default'),
          NavigationDockDestination(label: 'Latency'),
          NavigationDockDestination(label: 'Name'),
        ],
        selectedIndex: 0,
        onSelected: selected.add,
      ),
    );
    if (textScaler != null) {
      bar = MediaQuery(
        data: MediaQueryData(textScaler: textScaler),
        child: bar,
      );
    }
    await tester.pumpWidget(TestApp(child: Center(child: bar)));
    await tester.pumpAndSettle();
    return selected;
  }

  testWidgets('the label-only dock draws text without a glyph column', (
    tester,
  ) async {
    await pumpBar(tester, width: 320);
    expect(find.byType(GlyphIcon), findsNothing);
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Latency'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a label selects that destination', (tester) async {
    final selected = await pumpBar(tester, width: 320);
    await tester.tap(find.text('Name'));
    await tester.pumpAndSettle();
    expect(selected, [2]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a large text scale still lays out the labels', (tester) async {
    await pumpBar(tester, width: 280, textScaler: const TextScaler.linear(1.6));
    expect(find.text('Default'), findsOneWidget);
    expect(find.text('Latency'), findsOneWidget);
    expect(find.text('Name'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
