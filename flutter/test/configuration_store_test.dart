// ADR 0005 final stage: tests for the Dart-owned profile/group document.
//
// These run in plain Dart (no platform channel, no libsqlite3): the filesystem
// is injected, so every rule that protects user data — schema fidelity, atomic
// writes, dense reordering — is checked without a device.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart';
import 'package:flutter_test/flutter_test.dart';

const _path = '/app/files/documents/profiles.json';

NodeRow _profile(int id, {int gid = 1, int order = 0, String type = 'vmess'}) =>
    NodeRow(
      id: id,
      type: type,
      name: 'node-$id',
      gid: gid,
      userOrder: order,
      outboundJson: '{"tag":"node-$id","type":"$type"}',
      latency: 120,
      latencyAt: 1700000000,
      dlSpeed: '10Mbps',
      rx: 100,
      tx: 200,
    );

ConfigurationRow _group(
  int id, {
  String name = '',
  String url = '',
  int order = 0,
}) => ConfigurationRow(
  id: id,
  name: name,
  url: url,
  displayOrder: order,
  subOptionsJson: '{"update_interval":60}',
  subMetadataJson: '{"valid":true,"total":1000}',
);

void main() {
  group('ProfilesDocument schema', () {
    test('profiles carry every container column with the exact names', () {
      final row = _profile(7);
      final json = row.toJson();
      expect(
        json.keys.toSet(),
        NodeRow.columns.toSet(),
        reason: 'NodeRow.toJson must mirror the ProxyEntity columns exactly',
      );
      expect(json['id'], 7);
      expect(json['user_order'], 0);
      expect(json['traffic_dl'], 100);
      expect(json['traffic_up'], 200);
      expect(json['outbound_json'], contains('vmess'));
    });

    test('groups carry every ProxyGroup column with the exact names', () {
      final json = _group(1).toJson();
      expect(json.keys.toSet(), ConfigurationRow.columns.toSet());
      expect(ConfigurationRow.columns, contains('import_sub_route'));
      expect(ConfigurationRow.columns, contains('column_width_json'));
      expect(ConfigurationRow.columns.length, 23);
    });

    test('the single-node container carries a document-only flag', () {
      // A normal group's row keeps exactly the container columns.
      expect(_group(1).toJson().containsKey('single'), isFalse);
      expect(ConfigurationRow.columns, isNot(contains('single')));

      final container = ConfigurationRow(id: 2, name: 'Default', single: true);
      final json = container.toJson();
      expect(json['single'], isTrue);
      expect(ConfigurationRow.fromJson(json).single, isTrue);
      expect(ConfigurationRow.fromJson(_group(1).toJson()).single, isFalse);
      // A patch that does not mention the flag must keep it (the marker cannot
      // be lost by an unrelated group edit).
      expect(container.applyPatch({'name': 'Renamed'}).single, isTrue);
    });

    test('document roundtrips profiles, groups and next ids', () async {
      final fs = MemoryConfigurationStoreFs();
      final store = ConfigurationStore(path: _path, fs: fs);
      final doc = ProfilesDocument(
        nextProfileId: 9,
        nextGroupId: 3,
        profiles: [_profile(7), _profile(8)],
        groups: [_group(1, order: 0), _group(2, order: 1)],
      );
      await store.replaceAll(doc);
      // read back through a fresh store to prove the bytes, not the cache
      final restored = await ConfigurationStore(path: _path, fs: fs).document;
      expect(restored.profiles.length, 2);
      expect(restored.groups.length, 2);
      expect(restored.nextProfileId, 9);
      expect(restored.nextGroupId, 3);
      expect(restored.profiles.first.name, 'node-7');
      expect(restored.groups.last.displayOrder, 1);
    });

    test(
      'JSON envelope uses version/name/next ids and container table names',
      () {
        final json = ProfilesDocument(
          nextProfileId: 5,
          nextGroupId: 2,
          profiles: [_profile(1)],
          groups: [_group(1)],
        ).toJson();
        expect(json['version'], profilesDocumentVersion);
        expect(json['name'], 'profiles');
        expect(json['nextProfileId'], 5);
        expect(json['nextGroupId'], 2);
        expect(json['profiles'], isA<List>());
        expect(json['groups'], isA<List>());
      },
    );

    test('a wrong version is rejected, not silently upgraded', () {
      final fs = MemoryConfigurationStoreFs();
      fs.files[_path] = jsonEncode({
        'version': 999,
        'profiles': [],
        'groups': [],
      });
      final store = ConfigurationStore(path: _path, fs: fs);
      expect(store.document, throwsA(isA<ConfigurationStoreFormatException>()));
    });
  });

  group('ConfigurationStore CRUD', () {
    test('create/list/profile/group and next ids', () async {
      final store = ConfigurationStore(
        path: _path,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(ProfilesDocument(groups: [_group(1)]));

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
        path: _path,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [_group(1)],
          profiles: [
            _profile(1, order: 0),
            _profile(2, order: 1),
            _profile(3, order: 2),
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(
            groups: [_group(1)],
            profiles: [
              _profile(1, order: 0),
              _profile(2, order: 1),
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

    test('reorder keeps only group members and stays dense', () async {
      final store = ConfigurationStore(
        path: _path,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [_group(1), _group(2)],
          profiles: [
            _profile(1, gid: 1, order: 0),
            _profile(2, gid: 1, order: 1),
            _profile(3, gid: 1, order: 2),
            _profile(9, gid: 2, order: 0),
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(profiles: [_profile(1)]));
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(profiles: [_profile(1)]));
        await store.addTraffic({1: (rx: 50, tx: 25)});
        await store.addTraffic({1: (rx: 50, tx: 25)});
        final p = (await store.profile(1))!;
        expect(p.rx, 200); // 100 initial + 50 + 50
        expect(p.tx, 250); // 200 initial + 25 + 25
      },
    );

    test('clearTraffic zeroes rx/tx only', () async {
      final store = ConfigurationStore(
        path: _path,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(ProfilesDocument(profiles: [_profile(1)]));
      await store.clearTraffic([1]);
      final p = (await store.profile(1))!;
      expect(p.rx, 0);
      expect(p.tx, 0);
      expect(p.latency, 120);
    });

    test('importRows merges by id and advances next ids', () async {
      final store = ConfigurationStore(
        path: _path,
        fs: MemoryConfigurationStoreFs(),
      );
      await store.replaceAll(
        ProfilesDocument(profiles: [_profile(1)], groups: [_group(1)]),
      );
      await store.importRows(
        profiles: [
          _profile(1, type: 'trojan'),
          _profile(5),
        ],
        groups: [_group(2)],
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(ProfilesDocument(groups: [_group(1)]));
        final allocated = await store.importRowsAllocating(
          profiles: [
            _profile(-1, gid: 1),
            _profile(-2, gid: 1, type: 'trojan'),
          ],
          groups: [_group(-1, name: 'new')],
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(groups: [_group(1)], profiles: [_profile(1)]),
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
          path: _path,
          fs: MemoryConfigurationStoreFs(),
        );
        await store.replaceAll(
          ProfilesDocument(
            groups: [_group(1)],
            profiles: [_profile(1, gid: 1)],
          ),
        );
        expect(
          await store.deleteGroup(1),
          isFalse,
        ); // never delete the last group
        await store.replaceAll(
          ProfilesDocument(
            groups: [_group(1), _group(2)],
            profiles: [_profile(1, gid: 1)],
          ),
        );
        expect(await store.deleteGroup(1), isTrue);
        expect(await store.profile(1), isNull); // cascade
      },
    );
  });

  group('invalidate vs an in-flight read (FD-03)', () {
    test('an invalidate racing the disk read cannot pin old bytes under a new stamp', () async {
      final memory = MemoryConfigurationStoreFs();
      final fs = _GatedMemoryFs(memory);
      final store = ConfigurationStore(path: _path, fs: fs);
      await store.replaceAll(
        ProfilesDocument(groups: [_group(1, name: 'old')]),
      );

      // Drop the replaceAll cache so the next read is a cache-miss load.
      store.invalidate();
      // The first cache-miss read starts and suspends inside the fs — the
      // bytes it already captured are the pre-write ones.
      fs.gateRead = Completer<void>();
      final reading = store.document;
      await fs.firstReadStarted.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => fail('the store never started the first read'),
      );

      // The owner writes new bytes and the event path invalidates while the
      // read is still suspended (the race the `profiles` event hits).
      memory.externalWrite(_path, _documentJson('new'));
      store.invalidate();

      fs.gateRead!.complete();
      await reading;

      // The generation guard retried: the cached document is the NEW bytes
      // (the unfixed store cached the OLD document under the NEW stamp, and
      // every later read served it).
      final doc = await store.document;
      expect(doc.groups.single.name, 'new');
      expect(fs.readsStarted, 2, reason: 'one gated read plus one retry');
    });
  });

  group('applyCombined terminal check (FD-04)', () {
    test(
      'a missing or re-pointed group refuses the edit without persisting',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final store = ConfigurationStore(path: _path, fs: fs);
        await store.replaceAll(
          ProfilesDocument(groups: [_group(1, name: 'sub')]),
        );
        fs.writes = 0;

        // The group the caller planned against no longer exists.
        await expectLater(
          store.applyCombined(
            replaceAll: false,
            profiles: [_profile(1, gid: 1)],
            allocateIds: true,
            expectedGroupUrls: {1: 'https://x'},
          ),
          throwsA(isA<ConfigurationStaleGroupException>()),
        );

        // The group still exists but its URL moved: the old body's rows and
        // metadata must not land on it.
        await expectLater(
          store.applyCombined(
            replaceAll: false,
            profiles: [_profile(1, gid: 1)],
            allocateIds: true,
            expectedGroupUrls: {1: 'https://changed'},
          ),
          throwsA(
            isA<ConfigurationStaleGroupException>().having(
              (error) => error.gid,
              'gid',
              1,
            ),
          ),
        );

        // Both refusals happened inside the edit lock: nothing was written.
        expect(fs.writes, 0);
        expect((await store.document).groups.single.id, 1);
        expect(await store.profile(1), isNull);
      },
    );

    test(
      'the healthy path applies when the expected URL still matches',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final store = ConfigurationStore(path: _path, fs: fs);
        await store.replaceAll(
          ProfilesDocument(groups: [_group(1, name: 'sub')]),
        );
        fs.writes = 0;

        await store.applyCombined(
          replaceAll: false,
          profiles: [_profile(1, gid: 1)],
          allocateIds: true,
          expectedGroupUrls: {1: ''},
        );

        expect(fs.writes, 1);
        expect((await store.profile(1))!.gid, 1);
      },
    );
  });
  group('IoConfigurationStoreFs lock: a stale reclaim is a take, not a delete', () {
    const fs = IoConfigurationStoreFs();
    late Directory dir;
    late String path;
    late File lock;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('flrone-lock-');
      path = '${dir.path}${Platform.pathSeparator}profiles.json';
      lock = File('$path.lock');
    });

    tearDown(() async {
      IoConfigurationStoreFs.takeForReap = IoConfigurationStoreFs.renameTake;
      try {
        await dir.delete(recursive: true);
      } on FileSystemException {
        // best effort
      }
    });

    /// A lock older than the reaper's 10 s threshold.
    Future<void> staleLock() async {
      await lock.create(exclusive: true);
      await lock.setLastModified(
        DateTime.now().subtract(const Duration(seconds: 30)),
      );
    }

    test(
      'a lock re-created in the take window is put back, not deleted',
      () async {
        await staleLock();
        // ATOM-2: the holder releases the stale lock and a new writer acquires
        // the same path in the window between the stale decision and the take.
        // The take moves whatever is there now — the LIVE lock — so the recheck
        // must put the name back instead of the old code's bare delete.
        IoConfigurationStoreFs.takeForReap = (from, to) async {
          await from.delete();
          await from.create(exclusive: true);
          return IoConfigurationStoreFs.renameTake(from, to);
        };
        var ran = false;
        final pending = fs.withExclusiveLock<void>(path, () async {
          ran = true;
        });
        // Let the first iteration stat, take, recheck and restore.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        expect(
          await lock.exists(),
          isTrue,
          reason: 'the live lock a writer created in the window must survive',
        );
        expect(ran, isFalse, reason: 'the caller is still waiting for it');

        // The new holder finishes and releases; the caller then acquires.
        await lock.delete();
        await pending;
        expect(ran, isTrue);
        expect(
          await lock.exists(),
          isFalse,
          reason: 'the caller releases its own lock',
        );
      },
    );

    test(
      'a genuinely stale lock is reclaimed and leaves no duplicate',
      () async {
        await staleLock();
        var ran = false;
        await fs.withExclusiveLock<void>(path, () async {
          ran = true;
        });
        expect(ran, isTrue);
        expect(await lock.exists(), isFalse);
        final leftovers = [
          for (final entity in dir.listSync())
            if (entity.path.contains('.stale-')) entity.path,
        ];
        expect(leftovers, isEmpty, reason: 'the taken duplicate is removed');
      },
    );

    test('a fresh lock is left alone until its holder releases it', () async {
      await lock.create(exclusive: true);
      var ran = false;
      final pending = fs.withExclusiveLock<void>(path, () async {
        ran = true;
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(
        await lock.exists(),
        isTrue,
        reason: 'a lock younger than the threshold is never taken',
      );
      await lock.delete();
      await pending;
      expect(ran, isTrue);
    });
  });
}

/// The serialized document shape [ProfilesDocument.fromJson] accepts, with a
/// single group carrying [name].
String _documentJson(String name) => jsonEncode(<String, dynamic>{
  'version': 1,
  'name': 'profiles',
  'nextProfileId': 1,
  'nextGroupId': 2,
  'profiles': <dynamic>[],
  'groups': <dynamic>[
    <String, dynamic>{'id': 1, 'name': name},
  ],
});

/// A memory fs whose `read` can be suspended AFTER the bytes are captured, so
/// a test can land an external write + invalidate inside the store's load.
class _GatedMemoryFs implements ConfigurationStoreFs {
  _GatedMemoryFs(this._inner);

  final MemoryConfigurationStoreFs _inner;
  Completer<void>? gateRead;
  int readsStarted = 0;
  /// Completes when [read] is first entered, so a test can await the start
  /// instead of polling `readsStarted` against a wall clock.
  final Completer<void> firstReadStarted = Completer<void>();

  @override
  Future<bool> exists(String path) => _inner.exists(path);

  @override
  Future<String> read(String path) async {
    readsStarted++;
    if (!firstReadStarted.isCompleted) firstReadStarted.complete();
    final bytes = await _inner.read(path);
    final gate = gateRead;
    if (gate != null) await gate.future;
    return bytes;
  }

  @override
  Future<void> write(String path, String content) =>
      _inner.write(path, content);

  @override
  Future<int?> size(String path) => _inner.size(path);

  @override
  Future<DateTime?> modified(String path) => _inner.modified(path);

  @override
  Future<T> withExclusiveLock<T>(String path, Future<T> Function() action) =>
      action();
}
