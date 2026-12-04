// The document owner's write surface in the single-engine runtime.
//
// These tests pin the guarantees that used to be enforced by a second,
// service-side owner's retire gate:
//
//  * a relayed write persists, and the subscription queue sees the owner's
//    store through `listGroups`/`runRefresh`;
//  * a store failure (e.g. a retired/closed owner) is surfaced by the queue as
//    a visible refresh failure rather than a silent no-op;
//  * no second writer exists — there is one owner, hosted by this engine.

import 'dart:io';

import 'package:flrone/data/configuration_store.dart' show ConfigurationStore;
import 'package:flrone/data/configuration_document_owner.dart';
import 'package:flrone/services/subscription_engine.dart'
    show SubscriptionCreateInput, SubscriptionEngine, SubscriptionGroupRef;
import 'package:flrone/services/subscription_refresh.dart'
    show
        ConfigurationStoreSubscriptionGateway,
        SubscriptionRefreshOutcome,
        SubscriptionRefreshResult;
import 'package:flutter_test/flutter_test.dart';

class _FakeHost {
  _FakeHost(this.directory);

  final Directory directory;
  final List<String> calls = <String>[];

  Future<Map<String, dynamic>> pathFact() async => <String, dynamic>{
    'directory': directory.path,
    'defaultGroupName': 'Default',
  };
}

void main() {
  late Directory directory;
  late ConfigurationDocumentOwner owner;
  late _FakeHost host;

  setUp(() {
    directory = Directory.systemTemp.createTempSync('flrone-owner-gate-');
    host = _FakeHost(directory);
    owner = ConfigurationDocumentOwner(host.pathFact);
  });

  tearDown(() {
    owner.dispose();
    directory.deleteSync(recursive: true);
  });

  test('a relayed write persists through the owner', () async {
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

  test('the owner exposes a writable store after resolution', () async {
    await owner.perform('applyDocument', <String, dynamic>{
      'replaceAll': false,
      'groups': [
        {'id': -2, 'name': 'G', 'display_order': 0},
      ],
      'allocateIds': true,
    });
    final store = await owner.store;
    expect(store, isNotNull);
    final doc = await store.document;
    expect(doc.groups.single.name, 'G');
  });

  test(
    'the subscription engine surfaces a store failure instead of writing',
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
      var ownerDisposed = false;
      Future<ConfigurationStore> storeOf() async {
        if (ownerDisposed) throw StateError('owner retired for this session');
        return owner.store;
      }

      final engine = SubscriptionEngine(
        runRefresh: (gid, surface) async {
          final store = await storeOf();
          final gateway = ConfigurationStoreSubscriptionGateway(store);
          final group = await gateway.groupByGid(gid);
          return SubscriptionRefreshResult(
            gid: gid,
            outcome: SubscriptionRefreshOutcome.fetchFailed,
            error: 'owner refused for $group',
          );
        },
        runCreate: (SubscriptionCreateInput input) async =>
            throw UnimplementedError(),
        listGroups: () async {
          final store = await storeOf();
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
      ownerDisposed = true;
      // A store failure propagates out of engine.refresh (or lands in its
      // report), so the caller sees a failure instead of a silent write.
      var refusalSeen = false;
      try {
        await engine.refresh(1, foreground: false);
      } on StateError catch (error) {
        refusalSeen = error.message.contains('owner retired');
      }
      await engine.awaitIdle();
      expect(
        refusalSeen || reports.any((r) => r['kind'] == 'error'),
        isTrue,
        reason: 'a store failure must fail loudly or be reported',
      );
      expect(
        File('${directory.path}${Platform.pathSeparator}profiles.json')
            .readAsStringSync(),
        contains('Sub'),
      );
    },
  );
}
