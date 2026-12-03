import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/pages/settings.dart';
import 'package:flrone/pages/settings_pages.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'every service switch applies immediately without an apply button',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      const channel = MethodChannel('test.service-settings');
      final events = StreamController<dynamic>.broadcast();
      final settings = <String, dynamic>{
        'alwaysShowAddress': false,
        'showGroupInNotification': false,
        'showDirectSpeed': false,
      };
      final edits = <Json>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Started'},
            'settings': settings,
          };
        }
        if (call.method == 'settings.set') {
          final args = json(call.arguments);
          edits.add(args);
          settings[args['key'] as String] = args['value'];
          return settings;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      unawaited(
        openPage(tester.element(find.byType(HomePage)), const GeneralPage()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(GeneralPage), findsOneWidget);
      expect(find.text('Apply service changes'), findsNothing);
      // The notification toggles are a page of their own now; these are the
      // rows that stayed on General, close enough to the top to be on screen.
      for (final (title, key, value, restarts) in [
        (
          'Reset connections on network change',
          'networkChangeResetConnections',
          true,
          false,
        ),
        (
          'Reset connections when waking up',
          'wakeResetConnections',
          true,
          false,
        ),
      ]) {
        await tester.tap(find.text(title));
        await tester.pumpAndSettle();
        // Only a switch marked autoRestart asks the host to reload the running service.
        expect(edits.last, {
          'key': key,
          'value': value,
          if (restarts) 'restart': true,
        });
        expect(box.settings[key], value);
        expect(box.applyRequired, null);
      }
      // One edit per switch in the loop above (two rows after the dead
      // "Always show the address" toggle was removed).
      expect(edits.length, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );

  testWidgets(
    'service switches stay disabled until the native restart completes',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      const channel = MethodChannel('test.service-settings-busy');
      final events = StreamController<dynamic>.broadcast();
      final reply = Completer<Json>();
      final edits = <Json>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Started'},
            'settings': {
              'alwaysShowAddress': false,
              'showDirectSpeed': false,
              'meteredNetwork': false,
            },
          };
        }
        if (call.method == 'settings.set') {
          edits.add(json(call.arguments));
          return reply.future;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      unawaited(
        openPage(tester.element(find.byType(HomePage)), const GeneralPage()),
      );
      await tester.pumpAndSettle();
      // Only an autoRestart switch asks the host to reload, which is what puts the page in this state.
      await tester.scrollUntilVisible(
        find.text('Treat the VPN as metered'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      // Drive the switch callback directly: the row may sit under the floating
      // bar after the scroll, and the hit-test position is not what this test is
      // about (the disabled/enabled state is).
      Switch meteredSwitch() => tester.widget<Switch>(
        find.descendant(
          of: find.widgetWithText(ListItem, 'Treat the VPN as metered'),
          matching: find.byType(Switch),
        ),
      );
      expect(meteredSwitch().onChanged, isNotNull);
      meteredSwitch().onChanged!(true);
      await tester.pump();
      await tester.pump();
      final switches = find.descendant(
        of: find.byType(GeneralPage),
        matching: find.byType(Switch),
      );
      // The page has more switches than fit a test viewport, so assert on the ones that are built.
      expect(switches, findsWidgets);
      expect(box.serviceSettingsChanging, true);
      expect(
        tester
            .widgetList<Switch>(switches)
            .every((widget) => widget.onChanged == null),
        true,
      );
      expect(edits.length, 1);
      reply.complete({
        'meteredNetwork': true,
        'alwaysShowAddress': false,
        'showDirectSpeed': false,
      });
      await tester.pumpAndSettle();
      expect(box.serviceSettingsChanging, false);
      expect(
        tester
            .widgetList<Switch>(switches)
            .every((widget) => widget.onChanged != null),
        true,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );

  testWidgets(
    'the HTTP proxy bypass list renders the native newline string and saves lines',
    (tester) async {
      // The default test window is wide enough for the side-sheet layout, where the page
      // scrolls inside its own panel; a phone window keeps one full-page scrollable.
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      const channel = MethodChannel('test.http-proxy-settings');
      final events = StreamController<dynamic>.broadcast();
      final settings = <String, dynamic>{
        'serviceMode': 'vpn',
        'appendHttpProxy': false,
        // The setting is a newline string in Throne's store; the list editor must not choke on it.
        'httpProxyBypass': 'localhost\n*.example.com',
      };
      final edits = <Json>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped', 'systemProxyAvailable': true},
            'settings': settings,
          };
        }
        if (call.method == 'settings.set') {
          final args = json(call.arguments);
          edits.add(args);
          settings[args['key'] as String] = args['value'];
          return settings;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      unawaited(
        openPage(tester.element(find.byType(HomePage)), const InboundPage()),
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Proxy bypass'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('localhost, *.example.com'), findsOneWidget);
      await tester.tap(find.text('Proxy bypass'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'localhost\n10.0.0.0/8');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(
        edits,
        isEmpty,
        reason: 'Cancelling the Prism route must not write',
      );
      await tester.tap(find.text('Proxy bypass'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'localhost\n10.0.0.0/8');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(edits.last, {
        'key': 'httpProxyBypass',
        'value': ['localhost', '10.0.0.0/8'],
      });
      expect(find.text('localhost, 10.0.0.0/8'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );
}
