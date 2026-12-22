import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/pages/about_page.dart';
import 'package:flrone/pages/access_page.dart';
import 'package:flrone/pages/appearance_page.dart';
import 'package:flrone/pages/backup_page.dart';
import 'package:flrone/pages/configuration_form.dart';
import 'package:flrone/pages/configuration_order_page.dart';
import 'package:flrone/pages/connections_page.dart';
import 'package:flrone/pages/core_page.dart';
import 'package:flrone/pages/dns_page.dart';
import 'package:flrone/pages/general_page.dart';
import 'package:flrone/pages/inbound_page.dart';
import 'package:flrone/pages/logs_page.dart';
import 'package:flrone/pages/presets_page.dart';
import 'package:flrone/pages/routing_page.dart';
import 'package:flrone/pages/subscription_page.dart';
import 'package:flrone/pages/testing_page.dart';
import 'package:flrone/pages/tun_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root != null) {
      final font = File(
        '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
      );
      if (font.existsSync()) {
        await (FontLoader('Roboto')..addFont(
              Future.value(ByteData.sublistView(await font.readAsBytes())),
            ))
            .load();
      }
    }
  });
  // Exercise both sides of Prism's 600 dp navigation boundary, its compact
  // desktop range and a wide layout. Text scaling and brightness are varied
  // independently so a large-font case is not implicitly a dark-mode case.
  for (final (size, dark, fontScale) in [
    (const Size(360, 800), false, 1.0),
    (const Size(360, 800), true, 1.4),
    (const Size(600, 1000), false, 1.4),
    (const Size(600, 1000), true, 1.0),
    (const Size(840, 1000), false, 1.0),
    (const Size(840, 1000), true, 1.4),
    (const Size(1280, 1000), false, 1.4),
    (const Size(1280, 1000), true, 1.0),
  ]) {
    testWidgets(
      'all primary routes render at $size dark=$dark scale=$fontScale',
      (tester) async {
        tester.binding.platformDispatcher.localesTestValue = const [
          Locale('en'),
        ];
        addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        const channel = MethodChannel('test.navigation');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(
          channel,
          (call) async => call.method == 'ready'
              ? {
                  'version': 'test',
                  'coreVersion': 'test',
                  'dashboard': {'status': 'Stopped', 'modes': []},
                  'profiles': [],
                  'preferences': {
                    'locale': 'zh',
                    'theme': dark ? 'dark' : 'light',
                    'fontScale': fontScale,
                  },
                }
              : null,
        );
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final events = StreamController<dynamic>.broadcast();
        final box = BoxController(channel: channel, events: events.stream);
        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: BoxApp(controller: box),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          Localizations.localeOf(tester.element(find.byType(HomePage)))
              .languageCode,
          'en',
          reason:
              'A saved language choice must not override the system locale.',
        );
        Future<void> capture(String label) async {
          // Screenshots are a manual debugging aid, not an assertion: writing ~160
          // files made concurrent runs share paths for no test value.
          if (Platform.environment['WRITE_SCREENSHOTS'] != '1') return;
          await tester.runAsync(() async {
            final boundary =
                boundaryKey.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            final bitmap = await boundary.toImage();
            final data = await bitmap.toByteData(
              format: ui.ImageByteFormat.png,
            );
            final file = File(
              'build/screenshots/${size.width.toInt()}-${dark ? 'dark' : 'light'}-$fontScale-$label.png',
            );
            await file.parent.create(recursive: true);
            await file.writeAsBytes(data!.buffer.asUint8List());
            bitmap.dispose();
          });
        }

        await capture('Dashboard');
        for (final label in ['Proxies', 'Profiles', 'Tools', 'Dashboard']) {
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: label);
          await capture(label);
        }
        events.add({
          'type': 'profiles',
          'value': [
            {
              'id': 1,
              'name': 'Primary sing-box profile',
              'remote': true,
              'updatedAt': 1793030400000,
            },
            {'id': 2, 'name': 'Local configuration', 'remote': false},
          ],
        });
        events.add({
          'type': 'dashboard',
          'value': {
            'status': 'Started',
            'selectedProfileId': 1,
            'modes': ['rule', 'global', 'direct'],
            'mode': 'rule',
            'uploadTotal': '1.2 MB',
            'downloadTotal': '5.4 MB',
          },
        });
        events.add({
          'type': 'lan',
          'value': {
            'addresses': ['192.168.1.20', 'fd00::20'],
            'bindings': [
              {'type': 'mixed', 'listen': '127.0.0.1', 'port': 2080},
            ],
          },
        });
        events.add({
          'type': 'memory',
          'value': {
            'total': 120 * 1024 * 1024,
            'rss': 120 * 1024 * 1024,
            'app': 80 * 1024 * 1024,
            'core': 40 * 1024 * 1024,
            'running': true,
            'remote': false,
            'heapInuse': 24 * 1024 * 1024,
            'heapIdle': 8 * 1024 * 1024,
            'stack': 4 * 1024 * 1024,
            'runtimeOther': 4 * 1024 * 1024,
            'goroutines': 47,
          },
        });
        events.add({
          'type': 'groups',
          'value': [
            {
              'tag': 'Select',
              'selected': 'Node A',
              'selectable': true,
              'items': [
                {
                  'tag': 'Node A',
                  'type': 'Shadowsocks',
                  'delay': 43,
                  'testedAt': 1,
                },
                {
                  'tag': 'Node B with a long name',
                  'type': 'WireGuard',
                  'delay': 0,
                  'testedAt': 1,
                },
              ],
            },
          ],
        });
        events.add({
          'type': 'rates',
          'value': {'upload': 1024, 'download': 8192},
        });
        await tester.pumpAndSettle();
        for (final label in ['Dashboard', 'Profiles', 'Proxies']) {
          await tester.tap(find.text(label).last);
          await tester.pumpAndSettle();
          expect(
            tester.takeException(),
            isNull,
            reason: '$label with live data',
          );
          await capture('$label-populated');
        }
        await tester.tap(find.text('Dashboard').last);
        await tester.pumpAndSettle();
        final rootContext = tester.element(find.byType(HomePage));
        events.add({
          'type': 'connections',
          'value': [
            {
              'id': 'live-1',
              'displayDestination': 'example.org:443',
              'network': 'tcp',
              'source': '192.0.2.1:51234',
              'outbound': 'Node A',
              'rule': 'domain_suffix=example.org',
              'createdAt': 1793030400000,
              'upload': 1024,
              'download': 8192,
              'uploadTotal': 32768,
              'downloadTotal': 65536,
            },
          ],
        });
        events.add({
          'type': 'logs',
          'value': {
            'defaultLogLevel': 'Info',
            'entries': [
              {
                'id': 1,
                'level': 'Info',
                'receivedAt': 1793030400000,
                'message':
                    'inbound/tun[0]: inbound connection from 192.0.2.1:51234',
              },
              {
                'id': 2,
                'level': 'Warn',
                'receivedAt': 1793030401000,
                'message': 'outbound/shadowsocks[Node A]: connection timed out',
              },
            ],
          },
        });
        await tester.pumpAndSettle();
        // List events coalesce their notifications over a short window; let it close so the
        // pages below are opened against data the UI has actually been told about.
        await tester.pump(
          BoxController.batchWindow + const Duration(milliseconds: 50),
        );
        for (final (label, page) in <(String, Widget)>[
          ('Connections', const ConnectionsPage()),
          ('Logs', const LogsPage()),
          ('Appearance', const AppearancePage()),
          ('Access', const AccessPage()),
          ('General', const GeneralPage()),
          ('Inbound', const InboundPage()),
          ('TUN', const TunPage()),
          ('Routing', const RoutingPage()),
          ('DNS', const DnsPage()),
          ('Presets', const PresetsPage()),
          ('Testing', const TestingPage()),
          ('Subscriptions', const SubscriptionPage()),
          ('Core', const CorePage()),
          ('Backup', const BackupPage()),
          ('About', const AboutPage()),
        ]) {
          final closed = openPage(rootContext, page);
          await _settle(tester);
          expect(tester.takeException(), isNull, reason: label);
          await capture(label);
          tester.element(find.byWidget(page)).safeNestedPop();
          await _settle(tester);
          await closed;
          expect(
            find.byWidget(page),
            findsNothing,
            reason: '$label closes within the new UI',
          );
        }
        for (final (label, page) in <(String, Widget)>[
          (
            'Profile-edit',
            const ConfigurationForm(
              initial: {
                'id': 1,
                'name': 'Primary sing-box profile',
                'remote': true,
                'url': 'https://example.org/config.json',
                'autoUpdate': true,
                'interval': 60,
              },
            ),
          ),
          ('Profile-reorder', const ConfigurationOrderPage()),
        ]) {
          final closed = openForm(rootContext, page);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: label);
          await capture(label);
          tester.element(find.byWidget(page)).safeNestedPop();
          await tester.pumpAndSettle();
          await closed;
        }
        events.add({
          'type': 'preferences',
          'value': {
            'locale': 'en',
            'theme': dark ? 'dark' : 'light',
            'fontScale': fontScale,
          },
        });
        tester.binding.platformDispatcher.localesTestValue = const [
          Locale('zh', 'CN'),
        ];
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'Chinese locale');
        expect(
          Localizations.localeOf(tester.element(find.byType(HomePage)))
              .languageCode,
          'zh',
          reason: 'System language changes must update the running app.',
        );
        await capture('Dashboard-Chinese');
        await tester.pumpWidget(const SizedBox());
        await events.close();
      },
    );
  }
}

/// Settles a route transition. A page that mounts a text field (the DNS editor's
/// schema fields, say) keeps a cursor timer scheduling frames, so a plain
/// pumpAndSettle never returns; the route itself is already mounted by then.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  try {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 50),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );
  } on Object {
    // Expected for a mounted editor whose cursor keeps asking for frames.
  }
}
