import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/components/start_toggle.dart';
import 'package:flrone/components/status_panel.dart';
import 'package:flrone/components/shape_badge.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

import 'support/errors.dart';

class _Dashboard {
  final channel = const MethodChannel('test.status-ip');
  final events = StreamController<dynamic>.broadcast();
  final calls = <MethodCall>[];
  final ids = <String>[];
  final opened = <String>[];
  final closed = <String>[];
  final addresses = <String, String>{};
  final pendingIP = <String, Completer<Object?>>{};
  final pendingQuality = <String, Completer<Object?>>{};
  String ip = '203.0.113.9';
  String? country = 'GB';
  String? countryName;
  String status = 'Started';
  DateTime? cachedQualityAt;

  /// S7: the host's route version, stamped into the dashboard and every egress answer. A
  /// probe records the value at its start and discards an answer stamped with a newer one.
  int routeVersion = 1;
  String failIPMessage = 'IP check failed';
  bool holdIP = false,
      failIP = false,
      failQuality = false,
      autoQuality = false,
      lateOnClose = false,
      remote = false,
      direct = false;

  Map<String, Object?> ipInfo(String id) => {
    'ip': addresses[id],
    'country': country,
    if (countryName != null) 'countryName': countryName,
    'city': 'London',
    'direct': direct,
    'ipSource': 'www.cloudflare.com',
    'checkedAt': DateTime.now().millisecondsSinceEpoch,
    // Stamped when the answer is produced, like the host: a route that moved while the
    // request was in flight answers with a newer version than the probe started under.
    'routeVersion': routeVersion,
  };
  Map<String, Object?> quality(
    String id, {
    String organization = 'Example Business',
    String type = 'business',
  }) => {
    'status': 200,
    'body': jsonEncode({
      'ip': addresses[id],
      'type': type,
      'aso': organization,
      'asn': 64500,
    }),
  };

  Future<void> mount(
    WidgetTester tester, {
    String locale = 'en',
    double scale = 1,
  }) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = [Locale(locale)];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      final args = json(call.arguments);
      final id = args['id'] as String?;
      switch (call.method) {
        case 'ready':
          return {
            'version': 'test',
            'coreVersion': 'test',
            'preferences': {
              'fontScale': scale,
              'hiddenCards': [
                'Network speed',
                'Outbound mode',
                'Current profile',
                'Proxy groups',
                'Memory',
                'Intranet IP',
              ],
            },
            'dashboard': {
              'status': status,
              'mode': 'rule',
              'routeVersion': routeVersion,
              if (remote) 'remote': 'Remote server',
              if (remote) 'remoteConnected': true,
            },
          };
        case 'dashboard.egress':
          ids.add(id!);
          addresses[id] = ip;
          if (failIP) {
            throw PlatformException(
              code: 'unavailable',
              message: failIPMessage,
            );
          }
          if (holdIP) return (pendingIP[id] = Completer<Object?>()).future;
          return ipInfo(id);
        case 'dashboard.probe.open':
          opened.add(id!);
          addresses[id] = ip;
          return null;
        case 'dashboard.qualityCache.get':
          if (cachedQualityAt == null) return null;
          return {
            'quality': {
              'ip': args['ip'],
              'source': 'identMe',
              'type': 'business',
              'organization': 'Cached Business',
              'asn': 64500,
            },
            'checkedAt': cachedQualityAt!.millisecondsSinceEpoch,
          };
        case 'dashboard.probe.get':
          if (failQuality ||
              Uri.parse(args['url'] as String).host != 'ident.me') {
            return {'status': 503, 'body': ''};
          }
          if (autoQuality) return quality(id!);
          return (pendingQuality[id!] = Completer<Object?>()).future;
        case 'dashboard.probe.close':
          closed.add(id!);
          final ipReply = pendingIP[id];
          if (ipReply != null && !ipReply.isCompleted) {
            if (lateOnClose) {
              ipReply.complete(ipInfo(id));
            } else {
              ipReply.completeError(
                PlatformException(
                  code: 'cancelled',
                  message: 'Operation cancelled',
                ),
              );
            }
          }
          final qualityReply = pendingQuality[id];
          if (qualityReply != null && !qualityReply.isCompleted) {
            if (lateOnClose) {
              qualityReply.complete(
                quality(
                  id,
                  organization: 'Stale Organization',
                  // The card no longer prints the organization, so a cancelled
                  // answer must be recognizable by its type chip instead.
                  type: 'hosting',
                ),
              );
            } else {
              qualityReply.completeError(
                PlatformException(
                  code: 'cancelled',
                  message: 'Operation cancelled',
                ),
              );
            }
          }
          return null;
      }
      return null;
    });
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    final controller = BoxController(channel: channel, events: events.stream)
      ..lan = {
        'addresses': ['192.168.1.2'],
        'stamp': 'wifi:1',
      };
    await tester.pumpWidget(BoxApp(controller: controller));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
  }

  void changeRoute({bool network = false}) => events.add(
    network
        ? {
            'type': 'lan',
            'value': {
              'addresses': ['192.168.1.2'],
              'stamp': 'wifi:2',
            },
          }
        : {
            'type': 'dashboard',
            'value': {'status': 'Started', 'mode': 'global'},
          },
  );
  void answerQuality(String id) => pendingQuality[id]!.complete(quality(id));
}

Future<void> _advance(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}

void main() {
  testWidgets(
    'a non-two-letter country renders as text and the badge still retries',
    (tester) async {
      final dashboard = _Dashboard()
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
    final dashboard = _Dashboard()..autoQuality = true;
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
    final dashboard = _Dashboard()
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
    final dashboard = _Dashboard()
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
    final dashboard = _Dashboard()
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

  testWidgets('badge focus ring paints above an opaque child', (tester) async {
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: RepaintBoundary(
            key: boundaryKey,
            child: ShapeBadge(
              shape: MaterialShapes.clover4Leaf,
              color: const Color(0xff2196f3),
              size: 48,
              ring: const BorderSide(
                color: Color(0xffff0000),
                width: 2,
                strokeAlign: BorderSide.strokeAlignInside,
              ),
              child: const ColoredBox(
                color: Colors.white,
                child: SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = boundary.toImageSync();
    try {
      final data = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      ))!;
      var redPixels = 0;
      for (var i = 0; i < data.lengthInBytes; i += 4) {
        if (data.getUint8(i) == 255 &&
            data.getUint8(i + 1) == 0 &&
            data.getUint8(i + 2) == 0) {
          redPixels++;
        }
      }
      expect(
        redPixels,
        greaterThan(50),
        reason: 'An opaque child must not hide the focus outline',
      );
      final center = (24 * image.width + 24) * 4;
      expect(
        [
          data.getUint8(center),
          data.getUint8(center + 1),
          data.getUint8(center + 2),
        ],
        [255, 255, 255],
        reason: 'Foreground painting must not refill the shape over its child',
      );
    } finally {
      image.dispose();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('the IP probe starts during the start morph, not after it', (
    tester,
  ) async {
    final dashboard = _Dashboard()
      ..status = 'Stopped'
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    dashboard.calls.clear();

    await tester.tap(find.byTooltip('Start'));
    await tester.pump();
    dashboard.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Profile'},
      ],
    });
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Started',
        'selectedProfileId': 1,
        'routeVersion': dashboard.routeVersion,
      },
    });
    await tester.pump();
    // The settle gate is 120 ms; the morph runs 450 ms. The probe must already be
    // in flight while the button is still turning.
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.egress'),
      isNotEmpty,
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('start is disabled until a usable profile is selected', (
    tester,
  ) async {
    final dashboard = _Dashboard()
      ..status = 'Stopped'
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final toggle = find.byTooltip('Start');
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'service.start'),
      isEmpty,
    );
    expect(dashboard.ids, hasLength(1));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.byKey(const Key('country-badge-flag')), findsOneWidget);
    expect(find.textContaining('London'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(find.text('Quality Good'), findsOneWidget);
    expect(find.text('Not running'), findsOneWidget);
    dashboard.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Profile'},
      ],
    });
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Stopped',
        'selectedProfileId': 1,
        // The host stamps every dashboard map; omitting it would move the route version to
        // "unknown" and legitimately re-probe.
        'routeVersion': dashboard.routeVersion,
      },
    });
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    final start = find.bySemanticsLabel('Start');
    expect(start, findsOneWidget);
    await tester.tap(start);
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'service.start'),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the toggle follows FlClash: live through the transition, tap flips the shape',
    (tester) async {
      // FlClash's `_StartToggle` gets `enabled: hasProfile` and flips `isStart`
      // on the tap frame (`_setLocalRunning`): the morph is the feedback and the
      // button never greys out. The old card locked the button for the whole
      // transition and morphed only after the event arrived.
      final dashboard = _Dashboard()
        ..status = 'Started'
        ..autoQuality = true;
      await dashboard.mount(tester);
      dashboard.events.add({
        'type': 'profiles',
        'value': [
          {'id': 1, 'name': 'Profile'},
        ],
      });
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started', 'selectedProfileId': 1},
      });
      await tester.pumpAndSettle();
      StartToggle button() =>
          tester.widget<StartToggle>(find.byType(StartToggle));
      expect(button().running, isTrue);
      expect(button().enabled, isTrue);

      // Tap to stop: the shape flips on the tap frame — before any service
      // event has arrived — and the button stays enabled.
      await tester.tap(find.byType(StartToggle));
      await tester.pump();
      expect(button().running, isFalse, reason: 'the tap frame owns the morph');
      expect(
        button().enabled,
        isTrue,
        reason: 'no grey-out during the transition',
      );

      // The chain reports Stopping; a tap during the transition is a cancel
      // (asks to run again) instead of being swallowed. The wire carries the
      // full dashboard map (as the host's dashboardWire does) — a partial map
      // would replace the whole dashboard, dropping the selection.
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopping', 'selectedProfileId': 1},
      });
      await tester.pump();
      expect(button().enabled, isTrue);
      await tester.tap(find.byType(StartToggle));
      await tester.pump();
      expect(
        button().running,
        isTrue,
        reason: 'the second tap flips the intent again',
      );
      await tester.pumpAndSettle();
      final methods = dashboard.calls.map((call) => call.method).toList();
      expect(methods.where((method) => method == 'service.stop'), hasLength(1));
      expect(
        methods.where((method) => method == 'service.start'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a fresh-IP quality lookup opens its probe session before the first get',
    (tester) async {
      final dashboard = _Dashboard()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final gets = dashboard.calls
          .where((call) => call.method == 'dashboard.probe.get')
          .toList();
      expect(gets, isNotEmpty);
      // Every session that gets must have been opened, and opened before its first get:
      // a get without a session used to fail the whole quality lookup with
      // "No probe session is open" on the native side.
      for (final get in gets) {
        final id = json(get.arguments)['id'] as String;
        expect(
          dashboard.opened,
          contains(id),
          reason: 'session $id issued a get without ever being opened',
        );
        expect(
          dashboard.calls.indexWhere(
            (call) =>
                call.method == 'dashboard.probe.open' &&
                json(call.arguments)['id'] == id,
          ),
          lessThan(dashboard.calls.indexOf(get)),
          reason: 'session $id got before it was opened',
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'stopped IP failures can be retried without starting the service',
    (tester) async {
      final dashboard = _Dashboard()
        ..status = 'Stopped'
        ..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      // The first failure is only confirmed after its retry fails too (S7).
      expect(find.text('Check failed'), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('Check failed'), findsOneWidget);
      dashboard.failIP = false;
      dashboard.autoQuality = true;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.textContaining('London'), findsOneWidget);
      expect(find.text('Not running'), findsOneWidget);
      expect(
        dashboard.calls.where((call) => call.method == 'service.start'),
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final phase in ['IP', 'quality']) {
    testWidgets('start and stop cancel stale $phase and refresh the new exit', (
      tester,
    ) async {
      final dashboard = _Dashboard()
        ..status = 'Stopped'
        ..holdIP = phase == 'IP'
        ..lateOnClose = true;
      await dashboard.mount(tester);
      final direct = dashboard.ids.single;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Starting'},
      });
      await _advance(tester);
      expect(dashboard.closed, contains(direct));
      expect(dashboard.ids, hasLength(1));
      expect(find.text('203.0.113.9'), findsNothing);

      dashboard.ip = '198.51.100.2';
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started'},
      });
      await _advance(tester);
      expect(dashboard.ids, hasLength(2));
      final routed = dashboard.ids.last;
      if (phase == 'quality') expect(find.text('198.51.100.2'), findsOneWidget);
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopping'},
      });
      await _advance(tester);
      expect(dashboard.closed, contains(routed));
      expect(dashboard.ids, hasLength(2));
      expect(find.text('198.51.100.2'), findsNothing);

      dashboard.ip = '192.0.2.3';
      dashboard.holdIP = false;
      dashboard.autoQuality = true;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped'},
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      expect(find.text('192.0.2.3'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(find.text('198.51.100.2'), findsNothing);
      expect(find.text('Business'), findsOneWidget);
      expect(find.text('Data center'), findsNothing);
      expect(find.text('Not running'), findsOneWidget);
      final writes = dashboard.calls.where(
        (call) => call.method == 'dashboard.qualityCache.put',
      );
      expect(writes, hasLength(1));
      expect((writes.single.arguments as Map)['ip'], '192.0.2.3');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('remote dashboards do not show the device exit IP', (
    tester,
  ) async {
    final dashboard = _Dashboard()
      ..remote = true
      ..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(dashboard.ids, isEmpty);
    dashboard.events.add({
      'type': 'dashboard',
      'value': {'status': 'Stopped'},
    });
    await tester.pumpAndSettle();
    expect(find.text('203.0.113.9'), findsOneWidget);
    dashboard.events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Stopped',
        'remote': 'Remote server',
        'remoteConnected': true,
      },
    });
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(find.text('203.0.113.9'), findsNothing);
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a running tunnel can stop after its selected profile disappears',
    (tester) async {
      final dashboard = _Dashboard()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Stop'));
      await tester.pumpAndSettle();
      expect(
        dashboard.calls.where((call) => call.method == 'service.stop'),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final (locale, scale) in [('en', 1.0), ('zh', 1.4)]) {
    testWidgets('IP appears before quality and open details update: $locale', (
      tester,
    ) async {
      final dashboard = _Dashboard();
      await dashboard.mount(tester, locale: locale, scale: scale);
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.textContaining('Example Business'), findsNothing);
      expect(find.byType(SkeletonPill), findsWidgets);
      await tester.tap(find.text('203.0.113.9'));
      await _advance(tester);
      expect(find.byType(EgressDetails), findsOneWidget);
      final details = find.byType(EgressDetails);
      expect(
        find.descendant(of: details, matching: find.text('www.cloudflare.com')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '类型未知' : 'Unknown type'),
        ),
        findsOneWidget,
      );
      dashboard.answerQuality(dashboard.ids.single);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: details,
          matching: find.textContaining('Example Business'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.text('AS64500')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: details, matching: find.text('ident.me')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '商业' : 'Business'),
        ),
        findsOneWidget,
      );
      // The Bettbox on-demand block is gone, and the two source rows are one:
      // only the source that answered is shown.
      expect(
        find.descendant(of: details, matching: find.text('IP details & risk')),
        findsNothing,
      );
      expect(
        find.descendant(
          of: details,
          matching: find.text(locale == 'zh' ? '检测来源' : 'IP source'),
        ),
        findsOneWidget,
      );
      expect(
        dashboard.calls.where(
          (call) => call.method == 'dashboard.qualityCache.put',
        ),
        hasLength(1),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'IP details show the newest check even when a quality answer is older',
    (tester) async {
      final dashboard = _Dashboard()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final checkedAt = DateTime(2026, 11, 9, 12, 30);
      final qualityAt = checkedAt.subtract(const Duration(hours: 2));
      unawaited(
        openPage(
          tester.element(find.byType(HomePage)),
          EgressDetails(
            info: {
              'ip': '203.0.113.9',
              'country': 'GB',
              'organization': 'Example Business',
              'type': 'business',
              'quality': 'Good',
              'source': 'ident.me',
              'checkedAt': checkedAt.millisecondsSinceEpoch,
              'qualityCheckedAt': qualityAt.millisecondsSinceEpoch,
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(localDate(checkedAt.millisecondsSinceEpoch)),
        findsOneWidget,
      );
      expect(
        find.text(localDate(qualityAt.millisecondsSinceEpoch)),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('IP details use the arrival time of a refreshed egress answer', (
    tester,
  ) async {
    final dashboard = _Dashboard()..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final calls = dashboard.calls
        .where((call) => call.method == 'dashboard.egress')
        .length;
    final before = DateTime.now().millisecondsSinceEpoch;
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.egress'),
      hasLength(calls + 1),
    );
    await tester.tap(find.text('203.0.113.9'));
    await tester.pumpAndSettle();
    final details = tester.widget<EgressDetails>(find.byType(EgressDetails));
    expect(
      (details.info['checkedAt'] as num).toInt(),
      greaterThanOrEqualTo(before),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'quality failure retains the IP and the badge retries immediately',
    (tester) async {
      final dashboard = _Dashboard()..failQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Check failed'), findsNothing);
      expect(find.text('Unknown type'), findsOneWidget);
      await tester.tap(find.text('203.0.113.9'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('IP quality unavailable'),
        250,
        scrollable: find
            .descendant(
              of: find.byType(EgressDetails),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(find.text('IP quality unavailable'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.byType(EgressDetails), findsNothing);

      dashboard.failQuality = false;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pump();
      await tester.pump();
      expect(dashboard.ids, hasLength(2));
      dashboard.answerQuality(dashboard.ids.last);
      await tester.pumpAndSettle();
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Business'), findsOneWidget);
      expect(
        dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
        hasLength(9),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'route changes cancel IP requests and ignore their late answers',
    (tester) async {
      final dashboard = _Dashboard()
        ..holdIP = true
        ..lateOnClose = true;
      await dashboard.mount(tester);
      final old = dashboard.ids.single;
      dashboard.ip = '198.51.100.2';
      dashboard.autoQuality = true;
      dashboard.changeRoute();
      await _advance(tester);
      expect(dashboard.ids, hasLength(2));
      expect(dashboard.closed, contains(old));
      final current = dashboard.ids.last;
      dashboard.pendingIP[current]!.complete(dashboard.ipInfo(current));
      await tester.pumpAndSettle();
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(find.textContaining('London'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final change in ['mode', 'network', 'stopped network']) {
    testWidgets(
      '$change changes cancel quality requests and ignore stale quality',
      (tester) async {
        final dashboard = _Dashboard()
          ..lateOnClose = true
          ..status = change == 'stopped network' ? 'Stopped' : 'Started';
        await dashboard.mount(tester);
        final old = dashboard.ids.single;
        dashboard.ip = '198.51.100.2';
        dashboard.autoQuality = true;
        dashboard.changeRoute(network: change != 'mode');
        await tester.pumpAndSettle();
        expect(dashboard.closed, contains(old));
        expect(find.text('198.51.100.2'), findsOneWidget);
        expect(find.text('203.0.113.9'), findsNothing);
        expect(find.text('Business'), findsOneWidget);
        expect(find.text('Data center'), findsNothing);
        final writes = dashboard.calls.where(
          (call) => call.method == 'dashboard.qualityCache.put',
        );
        expect(writes, hasLength(1));
        expect((writes.single.arguments as Map)['ip'], '198.51.100.2');
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final status in ['Stopped', 'Started']) {
    testWidgets(
      'returning with an unchanged route keeps the successful IP and quality: $status',
      (tester) async {
        final dashboard = _Dashboard()
          ..status = status
          ..autoQuality = true;
        await dashboard.mount(tester);
        await tester.pumpAndSettle();
        final qualityCalls = dashboard.calls
            .where((call) => call.method == 'dashboard.probe.get')
            .length;
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        for (final state in [
          AppLifecycleState.inactive,
          AppLifecycleState.paused,
          AppLifecycleState.hidden,
        ]) {
          tester.binding.handleAppLifecycleStateChanged(state);
          dashboard.events.add({
            'type': 'dashboard',
            'value': {
              'status': status,
              'mode': 'rule',
              'routeVersion': dashboard.routeVersion,
            },
          });
          dashboard.events.add({
            'type': 'lan',
            'value': {
              'addresses': ['192.168.1.2'],
              'stamp': 'wifi:1',
            },
          });
          await tester.pump();
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(dashboard.ids, hasLength(1));
          expect(
            dashboard.calls.where(
              (call) => call.method == 'dashboard.probe.get',
            ),
            hasLength(qualityCalls),
          );
          expect(find.text('203.0.113.9'), findsOneWidget);
          expect(find.textContaining('London'), findsOneWidget);
        }
        // A long stay in the background also keeps a successful result.
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(const Duration(minutes: 10));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(dashboard.ids, hasLength(1));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'background network changes cancel stale work and refresh on return: $status',
      (tester) async {
        final dashboard = _Dashboard()..status = status;
        await dashboard.mount(tester);
        final old = dashboard.ids.single;
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump();
        expect(dashboard.closed, isNot(contains(old)));
        dashboard.ip = '198.51.100.2';
        dashboard.autoQuality = true;
        dashboard.changeRoute(network: true);
        await _advance(tester);
        expect(dashboard.closed, contains(old));
        expect(dashboard.ids, hasLength(1));
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(dashboard.ids, hasLength(2));
        expect(find.text('198.51.100.2'), findsOneWidget);
        expect(find.textContaining('London'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final phase in ['IP', 'quality']) {
    for (final finishHidden in [false, true]) {
      testWidgets(
        'in-flight $phase is reused on return: completes in background=$finishHidden',
        (tester) async {
          final dashboard = _Dashboard()
            ..holdIP = phase == 'IP'
            ..autoQuality = phase == 'IP';
          await dashboard.mount(tester);
          final id = dashboard.ids.single;
          addTearDown(
            () => tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            ),
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          expect(dashboard.closed, isEmpty);
          void answer() {
            if (phase == 'IP') {
              dashboard.pendingIP[id]!.complete(dashboard.ipInfo(id));
            } else {
              dashboard.answerQuality(id);
            }
          }

          if (finishHidden) {
            answer();
            await tester.pump();
          }
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await _advance(tester);
          expect(dashboard.ids, hasLength(1));
          if (!finishHidden) {
            expect(dashboard.closed, isEmpty);
            answer();
          }
          await tester.pumpAndSettle();
          expect(dashboard.ids, hasLength(1));
          expect(find.text('203.0.113.9'), findsOneWidget);
          expect(find.textContaining('London'), findsOneWidget);
          expect(find.text('Business'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('failed IP checks retry on return with a five-second throttle', (
    tester,
  ) async {
    final dashboard = _Dashboard()..failIP = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    // S7 confirmation: the retry a second later paints the failure.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(2));
    expect(find.text('Check failed'), findsOneWidget);
    // Returning inside the five-second throttle must not fire another probe.
    for (var i = 0; i < 3; i++) {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
    }
    expect(dashboard.ids, hasLength(2));
    // The cooldown expires and the return retries once.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(3));
    // A failed retry does not turn into an endless polling loop.
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(dashboard.ids, hasLength(3));
    dashboard.failIP = false;
    dashboard.autoQuality = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(4));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a throttled retry waits in the background and manual refresh bypasses it',
    (tester) async {
      final dashboard = _Dashboard()
        ..status = 'Stopped'
        ..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(dashboard.ids, hasLength(1));
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 6));
      expect(dashboard.ids, hasLength(2));
      dashboard.failIP = false;
      dashboard.autoQuality = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(3));
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(dashboard.ids, hasLength(3));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a quality failure does not invalidate the successful IP on return',
    (tester) async {
      final dashboard = _Dashboard()..failQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      final qualityCalls = dashboard.calls
          .where((call) => call.method == 'dashboard.probe.get')
          .length;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(1));
      expect(
        dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
        hasLength(qualityCalls),
      );
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(find.text('Unknown type'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('expired quality stays until a manual refresh', (tester) async {
    final dashboard = _Dashboard()
      ..status = 'Stopped'
      ..autoQuality = true
      ..cachedQualityAt = DateTime.now()
          .subtract(const Duration(days: 3))
          .add(const Duration(seconds: 10));
    await dashboard.mount(tester);
    await tester.pump();
    // The cached quality is still painted (its type chip); only its age expired.
    expect(find.text('Business'), findsOneWidget);
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      isEmpty,
    );
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump(const Duration(seconds: 20));
    expect(dashboard.opened, isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    // The cache age has passed, but an unchanged IP is not re-graded
    // automatically: the card keeps the last quality until the user asks.
    expect(dashboard.ids, hasLength(1));
    expect(dashboard.opened, isEmpty);
    await tester.tap(find.byTooltip('Retry'));
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(2));
    expect(dashboard.opened, hasLength(1));
    expect(dashboard.closed, contains(dashboard.opened.single));
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.textContaining('London'), findsOneWidget);
    expect(find.text('Business'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a route change that keeps the IP does not regrade quality', (
    tester,
  ) async {
    final dashboard = _Dashboard()..autoQuality = true;
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    final qualityCalls = dashboard.calls
        .where((call) => call.method == 'dashboard.probe.get')
        .length;
    expect(qualityCalls, greaterThan(0));

    dashboard.changeRoute();
    await tester.pumpAndSettle();

    expect(dashboard.ids, hasLength(2));
    expect(
      dashboard.calls.where((call) => call.method == 'dashboard.probe.get'),
      hasLength(qualityCalls),
      reason: 'the same exit address keeps its measured quality',
    );
    expect(find.text('203.0.113.9'), findsOneWidget);
    expect(find.text('Quality Good'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'rapid route changes coalesce and bypass a previous IP failure cooldown',
    (tester) async {
      final dashboard = _Dashboard()..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      dashboard.failIP = false;
      dashboard.autoQuality = true;
      dashboard.changeRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Proxy', 'selected': 'New node'},
        ],
      });
      await tester.pump();
      expect(dashboard.ids, hasLength(1));
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('203.0.113.9'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(dashboard.ids, hasLength(2));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'restored group order and delays keep the IP but a different selection refreshes it',
    (tester) async {
      final dashboard = _Dashboard()..autoQuality = true;
      await dashboard.mount(tester);
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Proxy', 'selected': 'A'},
          {'tag': 'Auto', 'selected': 'B'},
        ],
      });
      await tester.pumpAndSettle();
      final queries = dashboard.ids.length;
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {
            'tag': 'Auto',
            'selected': 'B',
            'items': [
              {'tag': 'B', 'delay': 30},
            ],
          },
          {'tag': 'Proxy', 'selected': 'A'},
        ],
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(queries));
      dashboard.ip = '198.51.100.2';
      dashboard.events.add({
        'type': 'groups',
        'value': [
          {'tag': 'Auto', 'selected': 'C'},
          {'tag': 'Proxy', 'selected': 'A'},
        ],
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(queries + 1));
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // ------------------------------------------------------------------ S7: route provenance

  group('ProbeFreshness', () {
    test('an answer from another route version is stale', () {
      expect((ProbeFreshness()..begin(3)).stale(4), isTrue);
      expect((ProbeFreshness()..begin(3)).stale(3), isFalse);
      // Unknown versions on either side cannot prove staleness.
      expect((ProbeFreshness()..begin(null)).stale(4), isFalse);
      expect((ProbeFreshness()..begin(3)).stale(null), isFalse);
    });

    test('the baseline only moves forward', () {
      final freshness = ProbeFreshness()..begin(3);
      // The discard raised it to 4 while the dashboard still says 3; a retry that begins from
      // the stale dashboard must keep 4, or it would discard its own answer forever.
      freshness.begin(4);
      freshness.begin(3);
      expect(freshness.stale(3), isTrue);
      expect(freshness.stale(4), isFalse);
    });

    test('one failure under a version is held; the second is painted', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(
        freshness.failure(5),
        isFalse,
        reason: 'the first attempt asks for a retry',
      );
      expect(freshness.failure(5), isTrue, reason: 'the retry confirms it');
    });

    test(
      'a failure under a different route version starts a fresh confirmation',
      () {
        final freshness = ProbeFreshness()..begin(5);
        expect(freshness.failure(5), isFalse);
        // The route moved before the retry: the old failure says nothing about this one.
        expect(freshness.failure(6), isFalse);
        expect(freshness.failure(6), isTrue);
      },
    );

    test('a timeout that spent its budget paints at once', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(freshness.failure(5, timeout: true), isTrue);
    });

    test('success clears an unconfirmed failure', () {
      final freshness = ProbeFreshness()..begin(5);
      expect(freshness.failure(5), isFalse);
      freshness.success();
      expect(
        freshness.failure(5),
        isFalse,
        reason: 'the first failure after a success retries',
      );
      expect(freshness.failure(5), isTrue);
    });
  });

  testWidgets(
    'an answer stamped with a newer route version is discarded and re-probed',
    (tester) async {
      final dashboard = _Dashboard()
        ..holdIP = true
        ..autoQuality = true;
      await dashboard.mount(tester);
      final old = dashboard.ids.single;
      dashboard.ip = '198.51.100.2';
      // The host moved the route while the request was in flight and stamped the answer
      // with the new version; its dashboard push has not reached the card yet.
      dashboard.routeVersion = 2;
      dashboard.pendingIP[old]!.complete(dashboard.ipInfo(old));
      // The retry is held too, so pump fixed frames instead of settling (the skeleton animates).
      await _advance(tester);
      expect(
        dashboard.ids,
        hasLength(2),
        reason: 'the stale answer asks for a new probe',
      );
      expect(find.text('203.0.113.9'), findsNothing);
      final current = dashboard.ids.last;
      dashboard.pendingIP[current]!.complete(dashboard.ipInfo(current));
      await tester.pumpAndSettle();
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a route-version push re-probes with no other route field changed',
    (tester) async {
      final dashboard = _Dashboard()..autoQuality = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(1));
      dashboard.ip = '198.51.100.2';
      dashboard.routeVersion = 2;
      dashboard.events.add({
        'type': 'dashboard',
        'value': {'status': 'Started', 'mode': 'rule', 'routeVersion': 2},
      });
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('198.51.100.2'), findsOneWidget);
      expect(find.text('203.0.113.9'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'one failure under a route version is confirmed before it is painted',
    (tester) async {
      final dashboard = _Dashboard()..failIP = true;
      await dashboard.mount(tester);
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(1));
      expect(find.text('Check failed'), findsNothing);
      // The confirmation retry runs about a second later; its failure is painted.
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(dashboard.ids, hasLength(2));
      expect(find.text('Check failed'), findsOneWidget);
      // A success replaces the painted failure immediately.
      dashboard.failIP = false;
      dashboard.autoQuality = true;
      await tester.tap(find.byTooltip('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Check failed'), findsNothing);
      expect(find.text('203.0.113.9'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a timeout paints on the first attempt', (tester) async {
    final dashboard = _Dashboard()
      ..failIP = true
      ..failIPMessage = 'Read timed out';
    await dashboard.mount(tester);
    await tester.pumpAndSettle();
    expect(dashboard.ids, hasLength(1));
    expect(find.text('Check failed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(
      dashboard.ids,
      hasLength(1),
      reason: 'a measured timeout is not retried',
    );
    expect(tester.takeException(), isNull);
  });

  // The clock is the one value in this row that grows (`HH:MM:SS`, capped at
  // 999:00:00). The column used to be narrow enough that large text scales and
  // long uptimes ellipsised it, so the layout is pinned here: the run-time cell
  // must be wide enough for the widest time at the app's largest text scale.
  testWidgets('the run-time cell fits the widest clock at 1.4 scale', (
    tester,
  ) async {
    final dashboard = _Dashboard()..status = 'Started';
    await dashboard.mount(tester, scale: 1.4);
    await tester.pumpAndSettle();
    final cell = find
        .ancestor(of: find.text('Run time'), matching: find.byType(Column))
        .first;
    final width = tester.getSize(cell).width;
    // Measured at 360 dp with 1.4 scale: `100:00:00` needs about 81 dp.
    expect(width, greaterThan(84));
    expect(tester.takeException(), isNull);
  });
}
