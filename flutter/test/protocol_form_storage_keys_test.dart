// The typed protocol form edits the stored document the Go save gate accepts.
// These probes pin the fields whose labels hid a different stored key: a form
// path that does not match the stored contract silently drops or rejects the
// user's edit (uot instead of udp_over_tcp, peer instead of peers[0], ...).
import 'dart:async';
import 'dart:convert';

import 'package:flrone/app.dart';
import 'package:flrone/components/form.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/pages/protocol_form_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('test.protocol-form-storage');

class _Harness {
  late final StreamController<dynamic> events;
  late final BoxController box;
  final calls = <MethodCall>[];

  void start() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: _channel, events: events.stream);
  }

  Future<void> mount(WidgetTester tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(400, 2200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped', 'modes': <String>[]},
          'profiles': <Object>[],
          'preferences': {'locale': 'en'},
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
    });
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
  }

  Future<void> openDraft(
    WidgetTester tester,
    Map<String, dynamic> draft,
  ) async {
    final rootContext = tester.element(find.byType(HomePage));
    unawaited(
      openForm<void>(rootContext, ProtocolFormPage(id: 0, draft: draft)),
    );
    await tester.pumpAndSettle();
  }

  Map<String, dynamic> savedContent(String op) {
    final call = calls.lastWhere((call) {
      if (call.method != 'profiles.platform') return false;
      final args = json(call.arguments);
      return args['op'] == op;
    });
    final payload = json(json(call.arguments)['payload']);
    return json(jsonDecode(payload['content'] as String));
  }
}

void main() {
  testWidgets('shadowsocks UDP over TCP writes udp_over_tcp, not uot', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'SS',
      'json':
          '{"type":"shadowsocks","server":"h","server_port":8388,'
          '"method":"aes-256-gcm","password":"p","udp_over_tcp":false}',
    });

    expect(find.text('UDP over TCP'), findsOneWidget);
    await tester.tap(find.text('UDP over TCP'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['udp_over_tcp'], isTrue);
    expect(saved.containsKey('uot'), isFalse);
  });

  testWidgets('hysteria2 gets the typed form and saves its type', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'HY2',
      'json':
          '{"type":"hysteria2","server":"h","server_port":443,"password":"p"}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Protocol version'), findsOneWidget);
    expect(find.text('Password'), findsOneWidget);

    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'hysteria2');
    expect(saved.containsKey('protocol_version'), isFalse);
  });

  testWidgets('naive reads and writes its canonical QUIC/UOT keys', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'Naive',
      'json':
          '{"type":"naive","server":"h","server_port":443,"username":"u",'
          '"password":"p","udp_over_tcp":true,'
          '"quic_congestion_control":"bbr"}',
    });

    expect(find.text('bbr'), findsOneWidget);
    expect(find.text('On'), findsOneWidget);
    await tester.ensureVisible(find.text('UDP over TCP'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('UDP over TCP'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['udp_over_tcp'], isFalse);
    expect(saved['quic_congestion_control'], 'bbr');
    expect(saved.containsKey('uot'), isFalse);
    expect(saved.containsKey('congestion_control'), isFalse);
  });

  testWidgets('anyx form edits the AnyX wire keys and keeps unknown blocks', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'AnyX',
      'json':
          '{"type":"anyx","server":"h","server_port":443,"password":"p",'
          '"client_metadata":"anyx test","network":"tcp",'
          '"encryption":{"method":"2022-blake3-aes-128-gcm","password":"ep"},'
          '"padding_scheme":["1:2"],"padding_scheme_interval":"30m",'
          '"disable_reuse":true,"idle_session_min_timeout":"5s",'
          '"idle_session_timeout":"45s","min_idle_session":2,'
          '"tls":{"enabled":false},'
          '"transport":{"type":"ws","path":"/anyx"},'
          '"pseudo_vpn":{"enabled":true},"vendor_extra":{"keep":1}}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Padding scheme'), findsOneWidget);
    expect(find.text('anyx test'), findsOneWidget);

    await tester.ensureVisible(find.text('Disable reuse'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disable reuse'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'anyx');
    expect(saved['disable_reuse'], isFalse);
    expect(saved['padding_scheme'], ['1:2']);
    expect(saved['padding_scheme_interval'], '30m');
    expect(saved['min_idle_session'], 2);
    expect((saved['encryption'] as Map)['password'], 'ep');
    expect((saved['transport'] as Map)['path'], '/anyx');
    expect((saved['tls'] as Map)['enabled'], isFalse);
    expect((saved['pseudo_vpn'] as Map)['enabled'], true);
    expect((saved['vendor_extra'] as Map)['keep'], 1);
    expect(saved.containsKey('protocol_version'), isFalse);
  });

  testWidgets('quicx form selects the BBR profile and keeps qlog settings', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'QUICX',
      'json':
          '{"type":"quicx","server":"h","server_port":443,"password":"p",'
          '"heartbeat":"10s","bbr_profile":"aggressive",'
          '"qlog_directory":"/tmp/qlog","qlog_max_size":"100MB",'
          '"network":"tcp","tls":{"enabled":true,"server_name":"h"},'
          '"quic":{"idle_timeout":"30s"},"vendor_extra":"keep"}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('aggressive'), findsOneWidget);
    expect(find.text('/tmp/qlog'), findsOneWidget);

    await tester.ensureVisible(find.text('BBR profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('BBR profile'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('standard').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'quicx');
    expect(saved['bbr_profile'], 'standard');
    expect(saved['qlog_directory'], '/tmp/qlog');
    expect(saved['qlog_max_size'], '100MB');
    expect(saved['network'], 'tcp');
    expect((saved['tls'] as Map)['enabled'], true);
    expect((saved['quic'] as Map)['idle_timeout'], '30s');
    expect(saved['vendor_extra'], 'keep');
  });

  testWidgets('nowhere form toggles prewarm and keeps the nw2 pooling keys', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'Nowhere',
      'json':
          '{"type":"nowhere","server":"example.com","server_port":2077,'
          '"password":"0f1e2d3c4b5a69788796a5b4c3d2e1f0","pin":"deadbeef",'
          '"up":"tcp","down":"tcp","mux":1,"pool":5,"morph":true,'
          '"prewarm_on_start":true,"max_concurrent_dials":8,'
          '"warm_backoff_initial":"1s","warm_backoff_max":"30s",'
          '"quic_congestion_control":"bbr","net":"tcp",'
          '"tls":{"enabled":true,"alpn":["nw3"]},'
          '"quic":{"keep_alive_period":"10s"},"vendor_extra":true}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Morph'), findsOneWidget);
    expect(find.text('bbr'), findsOneWidget);

    await tester.ensureVisible(find.text('Prewarm on start'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prewarm on start'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'nowhere');
    expect(saved['morph'], isTrue);
    expect(saved['prewarm_on_start'], isFalse);
    expect(saved['up'], 'tcp');
    expect(saved['down'], 'tcp');
    expect(saved['pool'], 5);
    expect(saved['warm_backoff_max'], '30s');
    expect(saved['quic_congestion_control'], 'bbr');
    expect(saved['net'], 'tcp');
    expect((saved['tls'] as Map)['enabled'], true);
    expect(saved['vendor_extra'], true);
  });

  testWidgets('smart form edits the Smart group wire keys and float rates', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'Smart',
      'json':
          '{"type":"smart","providers":["my-sub"],"outbounds":["HK","JP"],'
          '"exclude":"(?i)expire","include":"HK|JP",'
          '"url":"https://www.gstatic.com/generate_204","expected_status":"204",'
          '"interval":"5m","idle_timeout":"30m","timeout":"5s",'
          '"tolerance":50,"max_failed_times":5,'
          '"policy_priority":"香港|HK:1.2;日本|JP:1.1",'
          '"interrupt_exist_connections":true,"prefer_asn":true,'
          '"use_lightgbm":true,"collect_data":true,"sample_rate":0.3,'
          '"vendor_extra":{"keep":1}}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Providers'), findsOneWidget);
    expect(find.text('Prefer ASN'), findsOneWidget);
    expect(find.text('0.3'), findsOneWidget);

    await tester.ensureVisible(find.text('Sample rate'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sample rate'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextFormField),
      ),
      '0.5',
    );
    await tester.tap(
      find
          .descendant(
            of: find.byType(AlertDialog),
            matching: find.byType(TextButton),
          )
          .last,
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Prefer ASN'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Prefer ASN'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'smart');
    expect(saved['sample_rate'], 0.5);
    expect(saved['prefer_asn'], isFalse);
    expect(saved['providers'], ['my-sub']);
    expect(saved['outbounds'], ['HK', 'JP']);
    expect(saved['tolerance'], 50);
    expect(saved['max_failed_times'], 5);
    expect(saved['policy_priority'], '香港|HK:1.2;日本|JP:1.1');
    expect((saved['vendor_extra'] as Map)['keep'], 1);
  });

  testWidgets('smart-loadbalance keeps the balance and nested region keys', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'Balance',
      'json':
          '{"type":"smart-loadbalance","providers":["sub"],"exclude":"expire",'
          '"balance":{"strategy":"smart","affinity":"site","affinity_ttl":"10m",'
          '"max_nodes":8,"min_quality":0.5,"max_connections_per_node":64},'
          '"region":{"mode":"destination","priority":["HK","JP"],'
          '"allow":["HK","JP","US"],"deny":["CN"],"weights":{"HK":1.1},'
          '"fallback":"auto","min_nodes":2,"sticky":"30m","switch_margin":0.25,'
          '"unknown":"OTHER",'
          '"rules":[{"region":"IPLC","name":"专线","match":"(?i)IPLC|IEPL"}],'
          '"destination":{"map":{"US":["US","JP"]},"disable_tld":true,'
          '"disable_resolve":false},'
          '"detect":{"disable_name":false,"exit":"fallback",'
          '"exit_url":"https://example.com/trace","exit_ttl":"24h",'
          '"exit_timeout":"5s","exit_concurrency":4},'
          '"probe":{"disabled":false,"interval":"10m","targets":6,"regions":5},'
          '"outbounds":{"enabled":true,"regions":["HK","JP"],"auto":true,'
          '"tag":"{flag} {name} LB","hidden":false,'
          '"icon":"https://example.com/icon.png","fallback":true,'
          '"members":"nodes"}},"vendor_extra":"keep"}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Providers'), findsOneWidget);

    final rulesRow = find.ancestor(
      of: find.text('Rules'),
      matching: find.byType(FormRow),
    );
    await tester.ensureVisible(find.text('Rules'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.descendant(of: rulesRow, matching: find.byType(TextFormField)),
      '[{"region":"US","name":"US"}]',
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'smart-loadbalance');
    final balance = saved['balance'] as Map;
    expect(balance['strategy'], 'smart');
    expect(balance['affinity'], 'site');
    expect(balance['min_quality'], 0.5);
    final region = saved['region'] as Map;
    expect(region['mode'], 'destination');
    expect(region['switch_margin'], 0.25);
    expect((region['rules'] as List).first['region'], 'US');
    expect((region['destination'] as Map)['map'], {
      'US': ['US', 'JP'],
    });
    expect((region['detect'] as Map)['exit'], 'fallback');
    expect((region['probe'] as Map)['targets'], 6);
    expect((region['outbounds'] as Map)['members'], 'nodes');
    expect(saved['vendor_extra'], 'keep');
  });

  testWidgets('smart-region writes its region outbound keys', (tester) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'JP front',
      'json':
          '{"type":"smart-region","group":"balance","region":"JP",'
          '"fallback":true,"hidden":false,'
          '"icon":"https://example.com/jp.png","vendor_extra":1}',
    });

    expect(find.text('No typed form for this protocol'), findsNothing);
    expect(find.text('Group'), findsOneWidget);

    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    expect(saved['type'], 'smart-region');
    expect(saved['group'], 'balance');
    expect(saved['region'], 'JP');
    expect(saved['fallback'], true);
    expect(saved['hidden'], false);
    expect(saved['icon'], 'https://example.com/jp.png');
    expect(saved['vendor_extra'], 1);
  });
}
