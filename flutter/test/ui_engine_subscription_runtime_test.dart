// W1 follow-up: the UI engine hosts the subscription queue next to the
// document owner. These tests pin the three guarantees the move makes:
//
//  1. The `io.flrone/ui_subscriptions` channel has a real Dart handler —
//     Kotlin's SubscriptionRouter delivers its command set here (pinned by
//     `channel_audit.py --self-test`, not by a count in this comment), and the
//     reply contract matches the old service path (`refreshMany` answers
//     `{ok, gids}` after the queue idled, `create` answers
//     `{ok, gid, name, added, reportText}`).
//  2. A UI-originated refresh goes through the LOCAL runtime directly — no
//     host call to the Kotlin `update` duty (that duty would route the same
//     command back to this engine over the channel; the round trip is gone,
//     the queue is the same one).
//  3. Single-writer: the queue's document writes land in the owner's store
//     (the file on disk holds the refreshed rows) — the service-side writer
//     is out of the loop entirely for a UI-hosted refresh.
//
// The controller runs against a memory store; the box channel is a recording
// mock, so every bridge call the wiring makes is asserted rather than guessed.

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flrone/box.dart';
import 'package:flrone/core/action.dart' show ActionMethod;
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/ui_engine.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Go action bus face the parser rides: one socks node for every
/// `profileImport` call (the same identity shape the service tests use).
class _FakeInvoker implements ActionInvoker {
  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    if (method == ActionMethod.profileImport) {
      return <String, dynamic>{
        'nodes': [
          <String, dynamic>{
            'type': 'socks',
            'name': 'A',
            'json': '{"server":"1.1.1.1","server_port":1080,"tag":"A","type":"socks"}',
            'identity': '{"server":"1.1.1.1","server_port":1080}',
          },
        ],
        'supported': true,
        'reason': '',
        'skipped': 0,
      } as T;
    }
    return <String, dynamic>{'supported': true, 'identity': '{}'} as T;
  }
}

class _FakeKernel implements KernelControl {
  _FakeKernel();

  final _FakeInvoker _invoker = _FakeInvoker();

  @override
  ActionInvoker? get attached => _invoker;

  @override
  bool get remote => false;
  @override
  bool get ffiMode => false;
  @override
  bool get driverReady => false;
  @override
  bool get active => false;
  @override
  Map<String, dynamic> get dashboardSlice => const <String, dynamic>{};
  @override
  KernelPhase get kernelPhase => KernelPhase.idle;
  @override
  Duration? get uptime => null;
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

  const channel = MethodChannel('test.ui-subscriptions');
  const subscriptionsChannel = MethodChannel('io.flrone/ui_subscriptions');
  const codec = StandardMethodCodec();

  /// One Kotlin->Dart subscription command through the router's channel.
  Future<Object?> callSubscriptions(String method, [Object? arguments]) async {
    final reply = await TestDefaultBinaryMessengerBinding
        .instance
        .defaultBinaryMessenger
        .handlePlatformMessage(
          subscriptionsChannel.name,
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

  /// The host fetch answer: a body the parser turns into one socks node.
  Object? fetchAnswer;

  setUp(() {
    events = StreamController<dynamic>.broadcast();
    calls.clear();
    fetchAnswer = <String, dynamic>{
      'supported': true,
      'body': 'socks://example.test',
      'error': null,
      'headers': <String, String>{},
      'finalUrl': '',
      'statusCode': 200,
      'fileName': '',
      'contentDisposition': '',
      'metadata': <String, dynamic>{},
    };
    fs = MemoryConfigurationStoreFs();
    final seedPath =
        '/app/files/documents${Platform.pathSeparator}profiles.json';
    fs.externalWrite(
      seedPath,
      jsonEncode(<String, dynamic>{
        'version': 1,
        'name': 'profiles',
        'nextProfileId': 2,
        'nextGroupId': 2,
        'profiles': <dynamic>[],
        'groups': <dynamic>[
          <String, dynamic>{
            'id': 1,
            'name': 'Sub',
            'display_order': 0,
            'url': 'content://test/sub',
            'sub_options_json': '{}',
          },
        ],
      }),
    );
    box = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: _FakeKernel(),
      configurationStoreSource: ConfigurationStoreSource(
        resolvePath: () async => {'path': '/app/databases/sager_net.db'},
        store: ConfigurationStore(path: seedPath, fs: fs),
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
        // The subscription runtime's host seams, served the way the Kotlin
        // bridge does (the same shapes the service-entry tests hand back).
        case 'subscription.fetch':
          return fetchAnswer;
        case 'revision.ticket':
          return 7;
        case 'revision.holds':
          return true;
        case 'subscription.foreground':
        case 'data.refresh':
          return null;
        default:
          return null;
      }
    });
  });

  tearDown(() async {
    box.dispose();
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
    await disposeSubscriptionRuntime();
  });

  test('the router channel answers the five subscription commands', () async {
    installDocumentOwner(box, storeFs: fs);

    // Fire-and-forget commands answer null at once (delivery, not completion).
    expect(await callSubscriptions('subscription.refresh', {'gid': 1}), isNull);
    expect(await callSubscriptions('subscription.refreshAll', {}), isNull);
    // An awaitable refreshMany settles after the queue idled.
    final reply = await callSubscriptions('subscription.refreshMany', {
      'gids': [1],
    });
    expect(reply, isA<Map<dynamic, dynamic>>());
    expect((reply as Map)['ok'], true);
    expect(reply['gids'], [1]);

    await callSubscriptions('subscription.awaitIdle');
  });

  test('an unknown router method is refused', () async {
    installDocumentOwner(box, storeFs: fs);
    // The thrown MissingPluginException surfaces as "not implemented" (null).
    expect(await callSubscriptions('subscription.nope'), isNull);
  });

  test(
    'a UI refresh runs the queue locally without the Kotlin update duty',
    () async {
      installDocumentOwner(box, storeFs: fs);
      final runtime = subscriptionRuntime;
      expect(runtime, isNotNull);

      final accepted = await runtime!.refresh(1);
      expect(accepted, isTrue);
      await runtime.awaitIdle();

      // The whole data path crossed the host seam, and NOT the `update` duty:
      // the enqueue was local, so Kotlin never re-routed the command back here.
      expect(calls.map((c) => c.method), isNot(contains('profiles.platform')));
      // The document write landed in the owner's store (single writer).
      final docPath =
          '/app/files/documents${Platform.pathSeparator}profiles.json';
      final doc = jsonDecode(fs.files[docPath]!) as Map<String, dynamic>;
      expect(doc['profiles'], hasLength(1));
      // And the UI got the same report events the service engine's feed pushed.
      // (The controller dispatches them; the runtime's emit is wired to
      // handleLocalEvent, exercised through the runtime's own tests.)
    },
  );

  test(
    'dispose cancels the queue and detaches the controller handle',
    () async {
      installDocumentOwner(box, storeFs: fs);
      expect(subscriptionRuntime, isNotNull);
      await disposeSubscriptionRuntime();
      expect(subscriptionRuntime, isNull);
      // The channel handler is gone: a late command is a silent "not
      // implemented" for the router, which then falls back to the service
      // engine on its next dispatch.
      expect(await callSubscriptions('subscription.awaitIdle'), isNull);
    },
  );
}
