// The dashboard MethodChannel harness and pumps shared by the status_panel_* suites.

import 'dart:async';
import 'dart:convert';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'errors.dart';

class DashboardHarness {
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

Future<void> pumpStatusPanel(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}
