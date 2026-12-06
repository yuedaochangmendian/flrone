// Country, city and badge rendering. Split from status_panel_test.dart; assertions are unchanged.


import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/status_panel_harness.dart';

void main() {
  testWidgets(
    'a non-two-letter country renders as text and the badge still retries',
    (tester) async {
      final dashboard = DashboardHarness()
        ..country = 'Global'
        ..autoQuality = true;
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
    final dashboard = DashboardHarness()..autoQuality = true;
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
    final dashboard = DashboardHarness()
      ..countryName = 'United Kingdom'
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    // The exit region is abbreviated to its country code, not the full name.
    expect(find.text('GB London'), findsOneWidget);
    expect(find.text('Location'), findsOneWidget);
    expect(find.text('Example Business'), findsNothing);
    expect(find.text('IP Organization'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a direct answer skips the quality check', (tester) async {
    final dashboard = DashboardHarness()
      ..status = 'Stopped'
      ..direct = true
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.open'),
      isEmpty,
      reason:
          'A direct address is the device uplink, not an exit worth grading',
    );
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  // The wire's `direct` is the host's own verdict; an answer that *is* one of
  // this device's LAN addresses is the same situation whatever the flag says.
  // Grading it would report the phone's own uplink as the exit's quality, so the
  // card applies the same guard for a matching address.
  testWidgets('an answer whose IP is a device address skips the quality check '
      'even when the wire says direct:false', (tester) async {
    final dashboard = DashboardHarness()
      ..status = 'Stopped'
      ..ip = '192.168.1.2'
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(find.text('192.168.1.2'), findsOneWidget);
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.open'),
      isEmpty,
      reason: 'the address is this phone, not an exit',
    );
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });
}
