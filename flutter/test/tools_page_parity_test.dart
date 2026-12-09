// The Tools page must carry upstream Throne's settings root, in its own order.
// Source of truth: ThroneForAndroid `app/src/main/res/xml/global_preferences.xml`.

import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/pages/tools_page.dart';
import 'package:flrone/pages/settings_pages.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

void main() {
  Future<void> openTools(
    WidgetTester tester,
    String channelName, {
    String locale = 'en',
  }) async {
    reportFlutterErrors();
    tester.view.physicalSize = const Size(420, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = [Locale(locale)];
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
          'settings': <String, dynamic>{},
          'preferences': {'locale': locale},
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(
      BoxApp(
        controller: BoxController(channel: channel, events: events.stream),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const ToolsPage()),
    );
    await tester.pumpAndSettle();
  }

  // Two upstream groups translated to the same caption, so the Chinese UI showed
  // two adjacent sections named 其他. An English run cannot catch it: the source
  // keys are Misc and Other, which differ.
  testWidgets('no two sections share a caption in Chinese', (tester) async {
    await openTools(tester, 'test.tools-zh-captions', locale: 'zh');
    expect(find.text('其他'), findsOneWidget);
    expect(find.text('重置设置'), findsOneWidget);
    expect(find.text('日志'), findsOneWidget);
    expect(find.text('关于'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the settings entries follow the upstream order', (tester) async {
    await openTools(tester, 'test.tools-parity-order');
    const upstream = [
      'General',
      'Appearance',
      'Inbound',
      'TUN',
      'Routing',
      'DNS',
      'Presets',
      'Testing',
      'Subscriptions',
      'Core',
      'Diagnostics',
      'Backup and restore',
    ];
    final rows = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .toList();
    final present = rows.where(upstream.contains).toList();
    expect(present, upstream);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the entries with no host counterpart are gone', (tester) async {
    await openTools(tester, 'test.tools-parity-pruned');
    for (final label in [
      'Managed configuration',
      'Network toolbox',
      'Access control',
      'Requests',
    ]) {
      expect(find.text(label), findsNothing, reason: label);
    }
    // Upstream's misc group and the drawer's about entry survive.
    expect(find.text('Reset settings'), findsOneWidget);
    expect(find.text('About'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('allowBypass has exactly one row, on TUN', (tester) async {
    await openTools(tester, 'test.tools-allow-bypass');
    // This host has one key for it; a General row as well would silently hide
    // TUN's private-range list when the user flipped either one.
    expect(find.text('Allow bypass'), findsNothing);
    unawaited(
      openPage(tester.element(find.byType(ToolsPage)), const TunPage()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Bypass private ranges'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'notification and proxied apps stand on the Tools list, not inside a page',
    (tester) async {
      await openTools(tester, 'test.tools-promoted');
      expect(find.text('Notification'), findsOneWidget);
      expect(find.text('Proxied apps'), findsOneWidget);
      // Neither is a section of the page that used to hold it.
      unawaited(
        openPage(tester.element(find.byType(ToolsPage)), const TunPage()),
      );
      await tester.pumpAndSettle();
      expect(find.text('Proxied apps'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the per-app entry follows the host manifest', (tester) async {
    await openTools(tester, 'test.tools-perapp');
    // The entry stands on the Tools list now, not inside TUN: what it configures
    // is which apps use the tunnel, not the tunnel's own parameters.
    // The fake host advertises no manifest, so nothing is pruned and the row
    // shows; a host that answers perApp=false must hide it.
    expect(find.text('Proxied apps'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
