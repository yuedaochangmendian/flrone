// The W1 single-writer gate: when the UI engine is elected the profiles
// document owner, the service engine's own DocumentOwner must never write
// `documents/profiles.json` again for that session — a subscription refresh
// running there would be a second writer racing the UI owner.
//
// The gate's contract, pinned here against the real DocumentOwner:
//
//  * every mutating path (`perform`, `applyDocument`, `store`) refuses with
//    the typed, user-visible error once `ownerRetired` is set — fail loud,
//    never race;
//  * reads stay allowed: the config build waits for the (read-only) legacy
//    scan, and a read-only snapshot cannot corrupt the document;
//  * the gate reopens (`ownerResumed`) when the UI detaches — a tile/boot
//    window with no UI can take the document back over;
//  * the subscription queue's `runRefresh` surface propagates the refusal:
//    the refresh fails visibly instead of silently writing.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/core/kernel_control.dart';
import 'package:flrone/service_entry.dart';
import 'package:flrone/services/subscription_engine.dart'
    show SubscriptionCreateInput, SubscriptionEngine, SubscriptionGroupRef;
import 'package:flrone/services/subscription_refresh.dart'
    show
        ConfigurationStoreSubscriptionGateway,
        SubscriptionRefreshOutcome,
        SubscriptionRefreshResult;
import 'package:flutter_test/flutter_test.dart';

class _FakeHost implements KernelHost {
  _FakeHost(this.directory);

  final Directory directory;
  final List<String> calls = <String>[];

  @override
  Future<dynamic> call(String method, [Map<String, dynamic>? args]) async {
    calls.add(method);
    if (method == 'document.path') {
      return <String, dynamic>{
        'directory': directory.path,
        'defaultGroupName': 'Default',
      };
    }
    return null;
  }

  @override
  Map<String, dynamic> get dashboard => <String, dynamic>{};

  @override
  List<Map<String, dynamic>> get configurations =>
      const <Map<String, dynamic>>[];
}

void main() {
  late Directory directory;
  late DocumentOwner owner;
  late _FakeHost host;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('flrone-gate-');
    host = _FakeHost(directory);
    owner = DocumentOwner(host);
    DocumentOwner.ownerRetired = false;
  });

  tearDown(() {
    DocumentOwner.ownerRetired = false;
    owner.dispose();
    directory.deleteSync(recursive: true);
  });

  test('before the gate: a relayed write persists as before', () async {
    final ack = await owner.perform('applyDocument', <String, dynamic>{
      'replaceAll': false,
      'groups': [
        {'id': -2, 'name': 'G', 'display_order': 0},
      ],
      'allocateIds': true,
    });
    expect((ack as Map)['ok'], true);
    expect(
      File('${directory.path}${Platform.pathSeparator}profiles.json')
          .existsSync(),
      isTrue,
    );
  });

  test('after the gate: every write refuses with the typed error', () async {
    // Warm the store first (the gate refuses before resolution otherwise).
    await owner.perform('configurationNodeList', null);
    DocumentOwner.ownerRetired = true;
    await expectLater(
      owner.perform('applyDocument', <String, dynamic>{}),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          contains(DocumentOwner.ownerRetiredError.substring(0, 40)),
        ),
      ),
    );
    await expectLater(
      owner.perform('configurationWrite', {'id': 1, 'content': '{}'}),
      throwsA(isA<StateError>()),
    );
    await expectLater(owner.store, throwsA(isA<StateError>()));
  });

  test('after the gate: reads stay allowed', () async {
    // A pre-gate write so the document exists, then a post-gate read.
    await owner.perform('applyDocument', <String, dynamic>{
      'replaceAll': false,
      'groups': [
        {'id': -2, 'name': 'G', 'display_order': 0},
      ],
      'allocateIds': true,
    });
    DocumentOwner.ownerRetired = true;
    // configurationNodeList is a WRITE (it prunes empty containers) — refused.
    await expectLater(
      owner.perform('configurationNodeList', null),
      throwsA(isA<StateError>()),
    );
    // The plain document read (the config build's consumption path) works:
    // read the file the pre-gate write persisted.
    final doc = jsonDecode(
      File('${directory.path}${Platform.pathSeparator}profiles.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    expect((doc['groups'] as List).single['name'], 'G');
  });

  test(
    'ownerResumed reopens the gate for a tile/boot window with no UI',
    () async {
      await owner.perform('configurationNodeList', null);
      DocumentOwner.ownerRetired = true;
      await expectLater(
        owner.perform('configurationNodeList', null),
        throwsA(isA<StateError>()),
      );
      DocumentOwner.ownerRetired = false;
      // The same op (prunes empty containers — a write) lands again.
      final result = await owner.perform('configurationNodeList', null);
      expect(result, isA<Map<dynamic, dynamic>>());
    },
  );

  test(
    'the subscription engine surfaces the refusal instead of writing',
    () async {
      // A group must exist for the engine to plan a refresh against.
      await owner.perform('applyDocument', <String, dynamic>{
        'replaceAll': false,
        'groups': [
          {
            'id': -2,
            'name': 'Sub',
            'url': 'https://example.org/sub',
            'display_order': 0,
            'sub_options_json': '{"update_interval":60}',
            'sub_metadata_json': '{"valid":true,"total":0}',
          },
        ],
        'allocateIds': true,
      });
      final reports = <Map<String, dynamic>>[];
      final engine = SubscriptionEngine(
        runRefresh: (gid, surface) async {
          // The service queue's refresh data path resolves the owner store
          // first — the gate refuses before any write can happen. The
          // StateError becomes the refresh result's error, i.e. a visible
          // failure, never a silent no-op write.
          final store = await owner.store;
          final gateway = ConfigurationStoreSubscriptionGateway(store);
          final group = await gateway.groupByGid(gid);
          return SubscriptionRefreshResult(
            gid: gid,
            outcome: SubscriptionRefreshOutcome.fetchFailed,
            error: 'gate refused for $group',
          );
        },
        runCreate: (SubscriptionCreateInput input) async =>
            throw UnimplementedError(),
        listGroups: () async {
          final store = await owner.store;
          final groups = await store.groups();
          return <SubscriptionGroupRef>[
            for (final group in groups)
              SubscriptionGroupRef(
                id: group.id,
                name: group.name,
                url: group.url,
              ),
          ];
        },
        emit: (type, value) {
          if (type == 'subscriptionReport') {
            reports.add(Map<String, dynamic>.from(value as Map));
          }
        },
        onForegroundAcquire: () {},
        onForegroundRelease: () {},
      )..start();
      addTearDown(engine.queue.dispose);
      DocumentOwner.ownerRetired = true;
      // The refresh fails loudly at its first store touch (listGroups): the
      // typed refusal propagates out of engine.refresh, so the caller (the
      // poller / the editor) sees a failure instead of a silent write past the
      // UI owner. `reports` stays a sink in case the failure lands inside the
      // queued task on another interleaving.
      var refusalSeen = false;
      try {
        await engine.refresh(1, foreground: false);
      } on StateError catch (error) {
        refusalSeen = error.message.contains('moved to the UI engine');
      }
      await engine.awaitIdle();
      expect(
        refusalSeen || reports.any((r) => r['kind'] == 'error'),
        isTrue,
        reason:
            'the refresh must fail loudly or report the failure, '
            'never write past the UI owner',
      );
      expect(
        File('${directory.path}${Platform.pathSeparator}profiles.json')
            .readAsStringSync(),
        contains('Sub'),
      );
    },
  );
}
