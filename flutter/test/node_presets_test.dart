import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/pages/settings_pages.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'node presets follow Throne for Android rows and dependent options',
    (tester) async {
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

      const channel = MethodChannel('test.node-presets');
      final events = StreamController<dynamic>.broadcast();
      final settings = <String, dynamic>{
        'muxProtocol': 'h2mux',
        'muxMode': 'max_streams',
        'muxConcurrency': 8,
        'fragmentImplementation': 'built-in',
        'utlsFingerprint': '',
      };
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
            'settings': settings,
          };
        }
        if (call.method == 'settings.set') {
          final args = json(call.arguments);
          settings[args['key'] as String] = args['value'];
          return settings;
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
        openPage(tester.element(find.byType(HomePage)), const PresetsPage()),
      );
      await tester.pumpAndSettle();

      // The active Mux mode owns the pool row; the advanced tuning rows were
      // removed from the presets page.
      expect(find.text('Mux concurrency'), findsOneWidget);
      expect(find.text('Mux max connections'), findsNothing);
      // Throne's preset screen carries the brutal defaults and the HTTP/2+QUIC
      // dialer group; both were absent here and are now adopted. The kernel
      // consumes them (config_build_multiplex.go, config_build_quic.go).
      expect(find.text('Brutal congestion'), findsOneWidget);
      // TLS spoof was dropped while its kernel support was unverified. The pinned
      // kernel does carry it (option/rule_action.go: tls_spoof / tls_spoof_method),
      // so the upstream row is adopted and must now be present. The HTTP/2+QUIC
      // group above it pushes it out of the first viewport, so scroll to it.
      await tester.scrollUntilVisible(
        find.text('TLS spoof by default'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('TLS spoof by default'), findsOneWidget);
      expect(find.text('TLS spoof'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('uTLS fingerprint'),
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      expect(find.text('uTLS'), findsOneWidget);
      expect(find.text('HTTP/2 and QUIC'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );
}
