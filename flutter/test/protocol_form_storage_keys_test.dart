// The typed protocol form edits the stored document the Go save gate accepts.
// These probes pin the fields whose labels hid a different stored key: a form
// path that does not match the stored contract silently drops or rejects the
// user's edit (uot instead of udp_over_tcp, peer instead of peers[0], ...).
import 'dart:async';
import 'dart:convert';

import 'package:flrone/app.dart';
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

  testWidgets('wireguard peer fields use peers[0] and keepalive interval', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'WG',
      'json':
          '{"type":"wireguard","private_key":"a","address":["10.0.0.2/32"],'
          '"peers":[{"address":"p.example.com","port":51820,'
          '"public_key":"b","persistent_keepalive_interval":"22-30"}]}',
    });

    // The stored document is an array; the form must read it from peers[0],
    // not from a nonexistent singular "peer" object.
    expect(find.text('p.example.com'), findsOneWidget);
    expect(find.text('22-30'), findsOneWidget);

    await tester.tap(find.text('Endpoint address'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find
          .descendant(
            of: find.byType(InputDialog),
            matching: find.byType(EditableText),
          )
          .first,
      'new.example.com',
    );
    await tester.tap(find.text('Submit'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Save').last);
    await tester.pumpAndSettle();

    final saved = harness.savedContent('nodeCreate');
    final peers = saved['peers'] as List;
    expect((peers.first as Map)['address'], 'new.example.com');
    expect(saved.containsKey('peer'), isFalse);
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

  testWidgets('trusttunnel reads quic_congestion_control', (tester) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    await harness.openDraft(tester, {
      'groupId': 1,
      'name': 'TT',
      'json':
          '{"type":"trusttunnel","server":"h","server_port":443,'
          '"username":"u","password":"p",'
          '"quic_congestion_control":"bbr"}',
    });

    expect(find.text('bbr'), findsOneWidget);
  });
}
