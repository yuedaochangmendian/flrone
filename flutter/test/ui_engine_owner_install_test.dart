// The W1 owner installation (`installDocumentOwner`): one writer, two entry
// points, no second engine involved.
//
// Pins the three guarantees the owner migration makes:
//
//  1. Installing the wiring registers a real `io.flrone/profiles_doc`
//     handler — the surface Kotlin's DartProfileWriter writes through when
//     the UI engine is elected owner.
//  2. UI-originated structural writes (`BoxController.documentRelay`) and
//     Kotlin-originated writes (the `profiles_doc` channel envelope) land on
//     the SAME owner instance: the local document is mutated exactly once
//     per write, whichever door it came through.
//  3. The document owner is kernel-agnostic: it resolves `document.path`
//     through the box bridge and routes the legacy Xray action crossing
//     through `controller.kernel.attached` (null -> a thrown error the owner
//     retries, never a crash), and never touches the kernel lifecycle — no
//     `service.start`, no `KernelService` in the wiring.
//
// The controller runs against a memory store injected as its
// configurationStoreSource; the box channel is a recording mock, so every
// bridge call the wiring makes is asserted rather than guessed.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flrone/box.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/ui_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeKernel implements KernelControl {
  @override
  bool get remote => false;
  @override
  bool get ffiMode => false;
  @override
  bool get driverReady => false;
  @override
  bool get active => false;
  @override
  KernelPhase get kernelPhase => KernelPhase.idle;
  @override
  Duration? get uptime => null;
  @override
  ActionInvoker? get attached => null;
  @override
  Stream<Map<String, dynamic>> get events => const Stream.empty();
  @override
  Future<void> connect({Duration timeout = Duration.zero}) async {}
  @override
  Future<void> initialize() async {}
  @override
  Future<void> setKernelLogsVisible(bool visible) async {}
  @override
  Future<void> startService() async {}
  @override
  Future<void> stopService() async {}
  @override
  Future<void> setMode(String mode) async {}
  @override
  Future<void> onSelectionChanged() async {}
  @override
  Future<void> reloadService({String reason = 'reload'}) async {}
  @override
  Future<void> stopCoreFromHost() async {}
  @override
  Future<void> updateWifiState() async {}
  @override
  Future<Map<String, dynamic>> updateRuleSets() async => {};
  @override
  void dispose() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test.owner-install');
  const documentChannel = MethodChannel('io.flrone/profiles_doc');
  const codec = StandardMethodCodec();

  /// One Kotlin->Dart document write through the owner's channel, the way
  /// DartProfileWriter delivers it (encode -> platform message -> decode).
  Future<Object?> callDocument(String method, [Object? arguments]) async {
    final reply = await TestDefaultBinaryMessengerBinding
        .instance
        .defaultBinaryMessenger
        .handlePlatformMessage(
          documentChannel.name,
          codec.encodeMethodCall(MethodCall(method, arguments)),
          null,
        );
    if (reply == null) return null;
    return codec.decodeEnvelope(reply);
  }

  late StreamController<dynamic> events;
  late BoxController box;
  late MemoryConfigurationStoreFs fs;
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    calls.clear();
    fs = MemoryConfigurationStoreFs();
    box = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: _FakeKernel(),
      configurationStoreSource: ConfigurationStoreSource(
        resolvePath: () async => {'path': '/app/databases/sager_net.db'},
        store: ConfigurationStore(
          path: '/app/files/documents/profiles.json',
          fs: fs,
        ),
      ),
    );
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'document.path':
          return {
            'directory': '/app/files/documents',
            'defaultGroupName': 'Default',
          };
        case 'ready':
          return {
            'version': 'test',
            'dashboard': {'status': 'Stopped'},
          };
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    box.dispose();
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('installing the wiring registers the profiles_doc handler', () async {
    final owner = installDocumentOwner(box, storeFs: fs);
    addTearDown(owner.dispose);
    // The handler is observable through a document op round trip: the
    // envelopes Kotlin sends are answered by THIS engine's owner.
    final reply = await callDocument('document', {
      'method': 'configurationNodeList',
      'args': <String, dynamic>{},
    });
    expect(reply, isA<Map<dynamic, dynamic>>());
    // The op resolved the store through the box bridge's document.path arm.
    expect(calls.map((c) => c.method), contains('document.path'));
  });

  test('unknown profiles_doc methods are refused (one-op surface)', () async {
    final owner = installDocumentOwner(box, storeFs: fs);
    addTearDown(owner.dispose);
    // The channel wrapper turns a thrown MissingPluginException into the
    // "not implemented" reply: no envelope at all (null). The pinned service
    // path asserts the same.
    expect(await callDocument('notDocument'), isNull);
  });

  test(
    'the local relay and the Kotlin envelope land on the same owner',
    () async {
      final owner = installDocumentOwner(box, storeFs: fs);
      addTearDown(owner.dispose);

      // UI-originated structural write: allocate one group through the relay.
      final relayAck = await box.relayDocument('applyDocument', {
        'replaceAll': false,
        'groups': [
          {'id': -2, 'name': 'RelayGroup', 'display_order': 0},
        ],
        'allocateIds': true,
      });
      expect(relayAck['ok'], true);
      final relayGid = relayAck['groupIds']['-2'];
      expect(relayGid, greaterThan(0));

      // Kotlin-originated write through the profiles_doc handler: one node in
      // the group the relay created. Both doors must see the same document.
      final nodeAck = await callDocument('document', {
        'method': 'applyDocument',
        'args': {
          'replaceAll': false,
          'groups': [
            {'id': relayGid, 'name': 'RelayGroup', 'display_order': 0},
          ],
          'profiles': [
            {
              'id': -1,
              'type': 'vmess',
              'name': 'node',
              'gid': relayGid,
              'user_order': 0,
              'outbound_json': '{}',
            },
          ],
          'allocateIds': true,
        },
      });
      final nodeMap = nodeAck as Map<dynamic, dynamic>;
      expect(nodeMap['ok'], true);
      final nid = nodeMap['profileIds']['-1'];
      expect(nid, greaterThan(0));

      // One document, both writes: the file holds the relay's group and the
      // handler's node. A second owner (or a divergent copy) would have lost
      // one of them.
      // The owner derives the file from the `document.path` answer joined with
      // the platform separator (the service path used the same join).
      final docPath =
          '/app/files/documents'
          '${Platform.pathSeparator}profiles.json';
      final doc = fs.files.containsKey(docPath)
          ? jsonDecode(fs.files[docPath]!) as Map<String, dynamic>
          : null;
      expect(
        doc,
        isNotNull,
        reason: 'the owner must have persisted the document',
      );
      expect(
        (doc!['groups'] as List).map((g) => g['name']),
        contains('RelayGroup'),
      );
      expect((doc['profiles'] as List).single['id'], nid);
    },
  );

  test(
    'the legacy Xray action crossing rides controller.kernel.attached',
    () async {
      final owner = installDocumentOwner(box, storeFs: fs);
      addTearDown(owner.dispose);
      // Seed a legacy row so the scan has a candidate: the crossing goes
      // through `controller.kernel.attached`, and the fake kernel has none.
      // The scan must fold that failure into the outcome (no marker written —
      // the owner retries once the driver attaches), never crash the handler
      // or silently mark the document migrated.
      final store = ConfigurationStore(
        path: '/app/files/documents${Platform.pathSeparator}profiles.json',
        fs: fs,
      );
      await store.replaceAll(
        ProfilesDocument(
          nextProfileId: 2,
          profiles: [
            NodeRow(
              id: 1,
              type: 'vless',
              name: 'legacy',
              gid: 1,
              userOrder: 0,
              outboundJson: '{"protocol":"vless","tag":"legacy","settings":{},"streamSettings":{}}',
            ),
          ],
          groups: [ConfigurationRow(id: 1, name: 'G')],
        ),
      );
      final outcome = await owner.ensureLegacyXrayMigration();
      expect(outcome.error, contains('the kernel action bus is not attached'));
      expect(outcome.completed, false);
      // The marker must not have been written: a failed scan leaves the
      // document unmigrated so the retry re-runs the crossing.
      final doc = jsonDecode(fs.files[store.path]!) as Map<String, dynamic>;
      expect(doc['legacyXrayMigration'] ?? 0, 0);
      expect(
        calls.map((c) => c.method),
        isNot(contains('service.start')),
        reason: 'the owner wiring must never touch the kernel lifecycle',
      );
    },
  );

  test('the wiring issues no kernel lifecycle calls at install time', () async {
    final owner = installDocumentOwner(box, storeFs: fs);
    addTearDown(owner.dispose);
    // No start/stop/initialize traffic: the kernel stays owned by the
    // service engine (W5's switchover), the UI write path must not poke it.
    await Future<void>.delayed(Duration.zero);
    expect(
      calls.map((c) => c.method),
      everyElement(anyOf('document.path', 'data.refresh', 'profiles.platform')),
    );
  });
}
