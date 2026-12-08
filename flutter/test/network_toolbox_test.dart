import 'dart:async';

import 'package:flrone/pages/connectivity/connectivity_page.dart';
import 'package:flrone/app.dart';
import 'package:flrone/pages/network_toolbox.dart';
import 'package:flrone/pages/speed_test_page.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

void main() {
  Future<void> mountApp(
    WidgetTester tester,
    String channelName, {
    Json settings = const {},
    Locale locale = const Locale('en'),
  }) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(420, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.platformDispatcher.localesTestValue = [locale];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    final events = StreamController<dynamic>.broadcast();
    addTearDown(events.close);
    final channel = MethodChannel(channelName);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
          'settings': settings,
          'preferences': {'locale': locale.languageCode},
        };
      }
      if (call.method == 'settings.set') return settings;
      if (call.method == 'preferences.set') return <String, dynamic>{};
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      BoxApp(
        controller: BoxController(channel: channel, events: events.stream),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openToolbox(WidgetTester tester) async {
    unawaited(
      openPage(
        tester.element(find.byType(HomePage)),
        const NetworkToolboxPage(),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the toolbox shows the six FlClash cards', (tester) async {
    await mountApp(tester, 'test.toolbox-cards');
    await openToolbox(tester);
    for (final title in [
      'Speed test',
      'Connectivity test',
      'Tool settings',
      'General',
      'Core',
      'Logs',
    ]) {
      expect(find.text(title), findsOneWidget, reason: 'card title $title');
    }
    // FlClash's card carries no description line.
    expect(
      find.text('Measure download, upload speed and latency'),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the card titles are translated', (tester) async {
    await mountApp(tester, 'test.toolbox-zh', locale: const Locale('zh'));
    await openToolbox(tester);
    for (final title in ['测速', '连通性测试', '工具设置']) {
      expect(find.text(title), findsOneWidget, reason: 'card title $title');
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the speed test card opens the SpeedTestPage', (
    tester,
  ) async {
    await mountApp(tester, 'test.toolbox-speed');
    await openToolbox(tester);
    await tester.tap(find.text('Speed test'));
    await tester.pumpAndSettle();
    expect(find.byType(SpeedTestPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping the connectivity card opens the ConnectivityPage', (
    tester,
  ) async {
    await mountApp(tester, 'test.toolbox-connectivity');
    await openToolbox(tester);
    await tester.tap(find.text('Connectivity test'));
    await tester.pumpAndSettle();
    expect(find.byType(ConnectivityPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tool settings keeps only its own parameters', (tester) async {
    await mountApp(tester, 'test.toolbox-node-sheet');
    await openToolbox(tester);
    await tester.tap(find.text('Tool settings'));
    await tester.pumpAndSettle();
    expect(find.byType(ToolSettingsPage), findsOneWidget);
    expect(find.text('Node tests'), findsOneWidget);
    expect(find.text('Test URL'), findsOneWidget);
    expect(find.text('Speed test settings'), findsOneWidget);
    expect(find.text('Exit detection'), findsOneWidget);
    // The general/core/log screens moved up to the toolbox itself.
    expect(find.text('App settings'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the removed speed-test tuning rows stay absent', (tester) async {
    await mountApp(
      tester,
      'test.toolbox-speed-sheet-3',
      settings: {'speedTestMode': 3},
    );
    await openToolbox(tester);
    await tester.tap(find.text('Tool settings'));
    await tester.pumpAndSettle();
    expect(find.text('Speed test mode'), findsOneWidget);
    expect(find.text('Speed test timeout'), findsNothing);
    expect(find.text('Simple download URL'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test(
    'the lookup provider options skip the ones the probe set cannot honour',
    () {
      expect(exitLookupProviders, contains('auto'));
      expect(exitLookupProviders, isNot(contains('ip2location')));
      expect(exitLookupProviders, isNot(contains('cloudflare')));
      expect(exitLookupProviderName('ip-api'), 'Lookup provider cleartext');
      expect(exitLookupProviderName('ipwho'), 'ipwho');
    },
  );

  testWidgets('a toolbox glyph eases to the entry colour while pressed', (
    tester,
  ) async {
    await mountApp(tester, 'test.toolbox-press');
    await openToolbox(tester);
    GlyphIcon glyphOf(Glyph glyph) => tester.widget<GlyphIcon>(
      find.byWidgetPredicate(
        (widget) => widget is GlyphIcon && widget.glyph == glyph,
      ),
    );
    final before = glyphOf(AppGlyphs.speed).color;
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Speed test')),
    );
    await tester.pumpAndSettle();
    expect(glyphOf(AppGlyphs.speed).color, isNot(before));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(glyphOf(AppGlyphs.speed).color, before);
    expect(tester.takeException(), isNull);
  });
}
