// The dashboard MethodChannel harness and pumps shared by the status_panel_* suites.

import 'dart:async';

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
  final addresses = <String, String>{};
  final pendingIP = <String, Completer<Object?>>{};
  String ip = '203.0.113.9';
  String? country = 'GB';
  String? countryName;
  String status = 'Started';

  /// The selected group id the dashboard reports; -1 is "nothing selected"
  /// (the start button's disabled state). The ready catalog always carries
  /// group 1 / member 11 so a selection resolves once the id arrives.
  int selectedProfileId = -1;

  /// The selected node's last latency, as the dashboard wire carries it.
  /// Null hides the delay capsule (no node selected / no row yet).
  int? delay = 120;
  int? delayTestedAt;
  String delayTag = 'node-a';

  /// S7: the host's route version, stamped into the dashboard and every egress answer. A
  /// probe records the value at its start and discards an answer stamped with a newer one.
  int routeVersion = 1;
  String failIPMessage = 'IP check failed';
  bool holdIP = false,
      failIP = false,
      lateOnClose = false,
      remote = false,
      direct = false;

  /// When set, `groups.test` waits for this before answering, so a test can
  /// observe the capsule's skeleton while the run is in flight.
  Completer<bool>? testGate;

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

  Map<String, Object?> _dashboard() => {
    'status': status,
    'mode': 'rule',
    'routeVersion': routeVersion,
    'selectedProfileId': selectedProfileId,
    if (delay != null) 'selectedDelay': delay,
    if (delay != null)
      'selectedDelayTestedAt':
          delayTestedAt ?? DateTime.now().millisecondsSinceEpoch,
    if (delay != null) 'selectedTag': delayTag,
    if (remote) 'remote': 'Remote server',
    if (remote) 'remoteConnected': true,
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
            'dashboard': _dashboard(),
            'groups': [
              {'id': 1, 'tag': 'group', 'selectedId': 11, 'selected': 11},
            ],
            'profiles': [
              {'id': 1, 'name': 'Profile'},
            ],
          };
        case 'dashboard.egress':
          // The wire carries no session id any more; one synthetic id per
          // call keeps the pending/late-answer bookkeeping below.
          final id = 'egress-${ids.length}';
          ids.add(id);
          addresses[id] = ip;
          if (failIP) {
            throw PlatformException(
              code: 'unavailable',
              message: failIPMessage,
            );
          }
          if (holdIP) return (pendingIP[id] = Completer<Object?>()).future;
          return ipInfo(id);
        case 'groups.test':
          if (testGate != null) return testGate!.future;
          return true;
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

  /// A dashboard push carrying the current latency fields (the host pushes
  /// after a test run refreshes the catalog).
  void pushLatency() =>
      events.add({'type': 'dashboard', 'value': _dashboard()});

  /// Completes every held egress call, either with its answer (a probe that
  /// finished after its route moved) or with a cancellation.
  void settleHeldIP() {
    for (final entry in pendingIP.entries) {
      if (entry.value.isCompleted) continue;
      if (lateOnClose) {
        entry.value.complete(ipInfo(entry.key));
      } else {
        entry.value.completeError(
          PlatformException(code: 'cancelled', message: 'Operation cancelled'),
        );
      }
    }
  }
}

Future<void> pumpStatusPanel(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pump();
}
