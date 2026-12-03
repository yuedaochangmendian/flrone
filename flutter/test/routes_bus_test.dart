// ADR 0002 phase 3 acceptance: the one global rule table lives on the action
// bus (Go is the sole document writer). With no FFI driver the error must be
// visible, never a stale channel answer.
//
// The bus is attached on demand: opening Routing before the tunnel is up is a
// normal state (the prewarmed service engine opens the FFI driver without a
// box), so a route read must connect and then run — never ask for a VPN start.

import 'dart:async';

import 'package:flrone/core/action.dart';
import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/box.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'the global rule table attaches on demand without starting the tunnel',
    (tester) async {
      const channel = MethodChannel('test.routes-attach');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final hostCalls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        hostCalls.add(call.method);
        if (call.method == 'routes.list') {
          fail('routes.list channel fallback must be gone');
        }
        if (call.method == 'service.start') {
          fail('routing must not start the tunnel');
        }
        return null;
      });

      final bus = _RecordingBus();
      final kernel = _AttachOnConnectKernel(() => bus);
      final box = BoxController(
        channel: channel,
        events: Stream<dynamic>.empty(),
        kernelControl: kernel,
      );
      addTearDown(box.dispose);

      expect(box.kernel.attached, isNull);
      final rules = await box.routeGlobalRules();

      expect(
        kernel.connectCalls,
        1,
        reason: 'the read attached the bus itself',
      );
      expect(
        kernel.lastConnectTimeout,
        BoxController.kernelAttachTimeout,
        reason: 'the on-demand attach waits for the engine prewarm window',
      );
      expect(kernel.startCalls, 0, reason: 'attaching is not starting the box');
      expect((rules as Map)['rules'], hasLength(1));
      expect(bus.calls, contains(ActionMethod.getGlobalRules));
      expect(hostCalls, isNot(contains('service.start')));
    },
  );

  testWidgets('an engine that never appears answers a retryable typed error', (
    tester,
  ) async {
    const channel = MethodChannel('test.routes-noengine');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final hostCalls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      hostCalls.add(call.method);
      return null;
    });

    final kernel = _AttachOnConnectKernel(null)
      ..connectError = const KernelProxyException(
        'the kernel service engine is not available',
        unanswered: true,
      );
    final box = BoxController(
      channel: channel,
      events: Stream<dynamic>.empty(),
      kernelControl: kernel,
    );
    addTearDown(box.dispose);

    Object? caught;
    try {
      await box.routeGlobalRules();
    } catch (error) {
      caught = error;
    }

    expect(caught, isA<KernelProxyException>());
    final refusal = caught! as KernelProxyException;
    expect(
      refusal.unanswered,
      isTrue,
      reason: 'the engine was not reachable; the caller may retry',
    );

    final text = BoxController.describe(refusal);
    expect(text, contains('Try routing again'));
    expect(text.toLowerCase(), isNot(contains('vpn')));
    expect(text, isNot(contains('StateError')));
    expect(text, isNot(contains('Bad state')));
    expect(text, isNot(contains('KernelProxyException')));
    expect(hostCalls, isNot(contains('service.start')));
  });

  test('an already attached bus is used without connecting', () async {
    final bus = _RecordingBus();
    final kernel = _AttachOnConnectKernel(null)..attachedBus = bus;
    final box = BoxController(
      channel: const MethodChannel('test.routes-attached'),
      events: Stream<dynamic>.empty(),
      kernelControl: kernel,
    );
    addTearDown(box.dispose);

    final rules = await box.routeGlobalRules();

    expect(kernel.connectCalls, 0, reason: 'a live bus is not re-attached');
    expect(bus.calls, contains(ActionMethod.getGlobalRules));
    expect((rules as Map)['rules'], hasLength(1));
  });

  test('no FFI driver: routeGlobalRules surfaces a clear error, never a channel fallback', () async {
    const channel = MethodChannel('test.routes-noffi');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'routes.list') {
        fail('routes.list channel fallback must be gone');
      }
      return null;
    });

    final box = BoxController(
      channel: channel,
      events: Stream<dynamic>.empty(),
    );
    addTearDown(box.dispose);

    await expectLater(
      box.routeGlobalRules(),
      throwsA(
        isA<KernelProxyException>().having(
          (error) => error.message,
          'message',
          contains('Try routing again'),
        ),
      ),
    );
    expect(calls, isNot(contains('routes.list')));
  });

  test(
    'the snapshot facade decodes version and etag; a patch uses the new action',
    () async {
      final bus = _RecordingBus();
      final kernel = _AttachOnConnectKernel(null)..attachedBus = bus;
      final box = BoxController(
        channel: const MethodChannel('test.routes-snapshot'),
        events: Stream<dynamic>.empty(),
        kernelControl: kernel,
      );
      addTearDown(box.dispose);

      final snapshot = await box.routeGlobalRulesSnapshot();
      expect(snapshot.version, 3);
      expect(snapshot.etag, 'a' * 64);
      expect(snapshot.rules.single['id'], 1);

      final result = await box.routeSaveGlobalRulesPatch(
        RouteRulesPatch(
          baseVersion: 3,
          added: [
            {'name': 'New'},
          ],
          order: [1, 0],
        ),
      );
      expect(bus.calls, contains(ActionMethod.saveGlobalRulesPatch));
      expect(result.version, 4);
      expect(result.ids, [2]);
      expect(result.added, 1);
    },
  );

  test('a typed stale refusal is recognised from a KernelProxyException', () {
    const stale = RouteRulesStale(7, 'abc', 'stale view');
    final error = KernelProxyException(
      'stale view',
      code: 'core_-1',
      details: {'kind': 'stale', 'version': 7, 'etag': 'abc'},
    );
    final parsed = RouteRulesStale.fromError(error);
    expect(parsed, isNotNull);
    expect(parsed!.currentVersion, 7);
    expect(parsed.etag, 'abc');
    expect(RouteRulesStale.fromError(stale), same(stale));
    expect(
      RouteRulesStale.fromError(const KernelProxyException('other refusal')),
      isNull,
      reason: 'an unrelated refusal must not be mistaken for a stale view',
    );
  });

  test(
    'FD-15: a saved rules patch invalidates the profile stats cache',
    () async {
      final store = ConfigurationStore(
        path: '/doc/profiles.json',
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [ConfigurationRow(id: 1, name: 'Sub', url: 'https://x')],
          profiles: [],
        ),
      );
      final bus = _RecordingBus();
      final kernel = _AttachOnConnectKernel(null)..attachedBus = bus;
      final box = BoxController(
        channel: const MethodChannel('test.routes-stats'),
        events: Stream<dynamic>.empty(),
        kernelControl: kernel,
        configurationStoreSource: ConfigurationStoreSource(
          resolvePath: () async => {'path': '/app/databases/sager_net.db'},
          store: store,
        ),
      );
      addTearDown(box.dispose);

      // The card's stats read lands in the cache.
      await box.profileStatsCache.stats(1);
      expect(box.profileStatsCache.cachedCount, 1);

      await box.routeSaveGlobalRulesPatch(
        RouteRulesPatch(
          baseVersion: 3,
          added: [
            {'name': 'New'},
          ],
        ),
      );
      // The rules table is a stats input and no `profiles` event fires for a
      // rules edit: the cache must be dropped here or the rendered cards keep
      // the old rules count until the next profile write.
      expect(
        box.profileStatsCache.cachedCount,
        0,
        reason: 'the saved patch invalidated the stats cache',
      );
    },
  );
}

/// Answers the global rule actions and records what it was asked.
class _RecordingBus implements ActionInvoker {
  final calls = <ActionMethod>[];

  @override
  Future<T> invoke<T>(
    ActionMethod method, {
    Object? data,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    calls.add(method);
    final Object? answer = switch (method) {
      ActionMethod.getGlobalRules => {
        'rules': [
          {'id': 1, 'name': 'Default', 'action': 'route'},
        ],
        'version': 3,
        'etag': 'a' * 64,
      },
      ActionMethod.saveGlobalRulesPatch => {
        'version': 4,
        'etag': 'b' * 64,
        'added': 1,
        'updated': 0,
        'deleted': 0,
        'ids': [2],
      },
      _ => null,
    };
    return answer as T;
  }
}

/// A transport fake whose [connect] is when the bus appears — exactly the UI
/// proxy against the service engine, where connecting resolves the port and
/// says hello. [startService] is counted so a test can prove it is never called.
class _AttachOnConnectKernel implements KernelControl {
  _AttachOnConnectKernel(this._busFactory);

  final ActionInvoker? Function()? _busFactory;
  ActionInvoker? attachedBus;
  Object? connectError;

  int connectCalls = 0;
  int startCalls = 0;
  Duration? lastConnectTimeout;

  final _events = StreamController<Map<String, dynamic>>.broadcast();

  @override
  ActionInvoker? get attached => attachedBus;

  @override
  Stream<Map<String, dynamic>> get events => _events.stream;

  @override
  Future<void> connect({Duration timeout = Duration.zero}) async {
    connectCalls++;
    lastConnectTimeout = timeout;
    final error = connectError;
    if (error != null) throw error;
    attachedBus ??= _busFactory?.call();
  }

  @override
  Future<void> startService() async {
    startCalls++;
  }

  @override
  void dispose() {
    unawaited(_events.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnimplementedError(
    'the route tests never ${invocation.memberName}',
  );
}
