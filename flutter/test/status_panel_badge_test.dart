// Country, city and badge rendering. Split from status_panel_test.dart.

import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'a non-two-letter country renders as text and the badge still retries',
    (tester) async {
      final dashboard = DashboardHarness()..country = 'Global';
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('GLOBAL'), findsOneWidget);
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('GLOBAL'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a known country renders its region flag instead of the code', (
    tester,
  ) async {
    final dashboard = DashboardHarness();
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('country-badge-flag')), findsOneWidget);
    final flag = tester.widget<Text>(
      find.byKey(const Key('country-badge-flag')),
    );
    expect(
      flag.style?.fontFamily,
      'Twemoji',
      reason: 'flags use the bundled Twemoji font, not the device emoji font',
    );
    expect(find.text('GB'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the card shows country and city as one location line', (
    tester,
  ) async {
    final dashboard = DashboardHarness()..countryName = 'United Kingdom';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    // The exit region is abbreviated to its country code, not the full name.
    expect(find.text('GB London'), findsOneWidget);
    expect(find.text('Location'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a direct answer still paints the address', (tester) async {
    final dashboard = DashboardHarness()
      ..status = 'Stopped'
      ..direct = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}