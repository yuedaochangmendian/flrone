// ConfigurationStore CRUD. Split from configuration_store_test.dart; assertions are unchanged.

import 'dart:convert';

import 'package:flrone/data/configuration_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support/configuration_store_support.dart';

void main() {
  group('ConfigurationStore CRUD', () {
    test('create/list/profile/group and next ids', () async {
      final store = ConfigurationStore(
        path: profilesPath,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(ProfilesDocument(groups: [groupRow(1)]));

      final p = await store.createNode(type: 'vmess', name: 'a', gid: 1);
      expect(p.id, 1);
      expect(p.userOrder, 0);
      final g = await store.createGroup(name: 'second');
      expect(g.id, 2);
      expect(g.displayOrder, 1);

      expect((await store.list()).length, 1);
      expect((await store.groups()).length, 2);
      expect((await store.profile(1))?.name, 'a');
      expect((await store.group(2))?.name, 'second');
      expect((await store.document).nextProfileId, 2);
      expect((await store.document).nextGroupId, 3);
    });

    test('delete compacts userOrder to stay dense', () async {
      final store = ConfigurationStore(
        path: profilesPath,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [groupRow(1)],
          profiles: [
            profileRow(1, order: 0),
            profileRow(2, order: 1),
            profileRow(3, order: 2),
          ],
        ),
      );
      expect(await store.deleteNode(2), isTrue);
      final orders = (await store.profilesOfGroup(1))
          .map((p) => p.userOrder)
          .toList();
      expect(orders, [0, 1]);
    });

    test(
      'delete prunes selector pool, last_built and pinned references',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(
            groups: [groupRow(1)],
            profiles: [
              profileRow(1, order: 0),
              profileRow(2, order: 1),
              NodeRow(
                id: 3,
                type: 'autoselector',
                name: 'selector',
                gid: 1,
                userOrder: 2,
                outboundJson: '{"last_built":[2,3],"pinned_id":2,"pool":[1,2],"type":"autoselector"}',
              ),
            ],
          ),
        );
        expect(await store.deleteNode(2), isTrue);
        final selector = (await store.profile(3))!;
        final document = jsonDecode(selector.outboundJson) as Map;
        expect(document['pool'], [1]);
        expect(document['last_built'], [3]);
        expect(document['pinned_id'], -1);
      },
    );

    test(
      "delete keeps a selector row's forward-compatible columns",
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(
            groups: [groupRow(1)],
            profiles: [
              profileRow(1, order: 0),
              profileRow(2, order: 1),
              NodeRow(
                id: 3,
                type: 'autoselector',
                name: 'selector',
                gid: 1,
                userOrder: 2,
                outboundJson:
                    '{"last_built":[2],"pinned_id":2,"pool":[1,2],"type":"autoselector"}',
                // A column this build does not know (a newer Kotlin schema)
                // round-trips through the document verbatim.
                extra: const <String, dynamic>{'future_column': 'keep-me'},
              ),
            ],
          ),
        );
        expect(await store.deleteNode(2), isTrue);
        final selector = (await store.profile(3))!;
        expect(selector.extra['future_column'], 'keep-me');
        // The pruning itself still ran.
        final document = jsonDecode(selector.outboundJson) as Map;
        expect(document['pool'], [1]);
      },
    );

    test('reorder keeps only group members and stays dense', () async {
      final store = ConfigurationStore(
        path: profilesPath,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [groupRow(1), groupRow(2)],
          profiles: [
            profileRow(1, gid: 1, order: 0),
            profileRow(2, gid: 1, order: 1),
            profileRow(3, gid: 1, order: 2),
            profileRow(9, gid: 2, order: 0),
          ],
        ),
      );
      await store.reorderGroup(1, [3, 1]);
      final ids = (await store.profilesOfGroup(1)).map((p) => p.id).toList();
      expect(ids, [3, 1, 2]);
      // untouched group still intact
      expect((await store.profile(9))?.gid, 2);
    });

    test(
      'clearTestResults resets test columns but keeps traffic and data',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(profiles: [profileRow(1)]));
        await store.clearTestResults([1]);
        final p = (await store.profile(1))!;
        expect(p.latency, 0);
        expect(p.latencyAt, 0);
        expect(p.dlSpeed, isNull);
        expect(p.ipOut, isNull);
        expect(p.rx, 100); // traffic preserved
        expect(p.outboundJson, contains('vmess')); // outbound preserved
      },
    );

    test(
      'addTraffic accumulates deltas atomically on the current row',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(profiles: [profileRow(1)]));
        await store.addTraffic({1: (rx: 50, tx: 25)});
        await store.addTraffic({1: (rx: 50, tx: 25)});
        final p = (await store.profile(1))!;
        expect(p.rx, 200); // 100 initial + 50 + 50
        expect(p.tx, 250); // 200 initial + 25 + 25
      },
    );

    test('clearTraffic zeroes rx/tx only', () async {
      final store = ConfigurationStore(
        path: profilesPath,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(ProfilesDocument(profiles: [profileRow(1)]));
      await store.clearTraffic([1]);
      final p = (await store.profile(1))!;
      expect(p.rx, 0);
      expect(p.tx, 0);
      expect(p.latency, 120);
    });

    test('importRows merges by id and advances next ids', () async {
      final store = ConfigurationStore(
        path: profilesPath,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(profiles: [profileRow(1)], groups: [groupRow(1)]),
      );
      await store.importRows(
        profiles: [
          profileRow(1, type: 'trojan'),
          profileRow(5),
        ],
        groups: [groupRow(2)],
      );
      expect((await store.profile(1))?.type, 'trojan'); // replaced
      expect(await store.profile(5), isNotNull); // appended
      expect((await store.document).nextProfileId, 6);
      expect((await store.document).nextGroupId, 3);
    });

    test(
      'importRowsAllocating assigns real ids to negative client ids',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(groups: [groupRow(1)]));
        final allocated = await store.importRowsAllocating(
          profiles: [
            profileRow(-1, gid: 1),
            profileRow(-2, gid: 1, type: 'trojan'),
          ],
          groups: [groupRow(-1, name: 'new')],
        );
        expect(allocated.profiles, {-1: 1, -2: 2});
        expect(allocated.groups, {-1: 2});
        expect((await store.profile(1))?.type, 'vmess');
        expect((await store.profile(2))?.type, 'trojan');
        expect((await store.group(2))?.name, 'new');
        expect((await store.document).nextProfileId, 3);
        expect((await store.document).nextGroupId, 3);
      },
    );

    test(
      'column patches update only named fields and clear explicit nulls',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(groups: [groupRow(1)], profiles: [profileRow(1)]),
        );
        await store.patchProfiles({
          1: {
            'traffic_dl': 999,
            'latency': -1,
            'test_error': null,
            'dl_speed': null,
          },
        });
        final p = (await store.profile(1))!;
        expect(p.rx, 999);
        expect(p.latency, -1);
        expect(p.testError, isNull);
        expect(p.dlSpeed, isNull);
        expect(p.type, 'vmess'); // untouched
        expect(p.name, 'node-1'); // untouched
        await store.patchGroups({
          1: {'route_id': -1, 'sub_last_update': 42},
        });
        expect((await store.group(1))?.subLastUpdate, 42);
        expect((await store.group(1))?.name, ''); // untouched
      },
    );

    test(
      'deleteGroup cascades to its profiles and refuses the last group',
      () async {
        final store = ConfigurationStore(
          path: profilesPath,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(
            groups: [groupRow(1)],
            profiles: [profileRow(1, gid: 1)],
          ),
        );
        expect(
          await store.deleteGroup(1),
          isFalse,
        ); // never delete the last group
        await store.replaceAll(
          ProfilesDocument(
            groups: [groupRow(1), groupRow(2)],
            profiles: [profileRow(1, gid: 1)],
          ),
        );
        expect(await store.deleteGroup(1), isTrue);
        expect(await store.profile(1), isNull); // cascade
      },
    );
  });
}
