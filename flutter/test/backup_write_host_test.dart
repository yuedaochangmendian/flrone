// Host-backed backup path: snapshots, rollback and host wire.
// Split from backup_write_test.dart; assertions and helpers are unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart' show ProfilesDocument;
import 'package:flrone/data/sqlite.dart' show Sqlite;
import 'package:flrone/services/backup_store.dart' show thrnDecode;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';
import 'support/fake_backup_host.dart' show FakeBackupHost;

import 'package:flrone/services/room_snapshot_host.dart' show RoomSnapshotHost;

import 'support/backup_write_support.dart';

void main() {
  group('host-backed path (no app-side SQLite)', () {
    // On a stock Android device `Sqlite.open()` answers null: the app may only
    // dlopen public.libraries.txt entries and AOSP has no libsqlite3.so. These
    // tests pass a mock RoomSnapshotHost and NO `sqlite` so create/restore take
    // the host branch; the mock emulates the Kotlin document ops and container
    // transport over real SQL.
    setUp(() => resolveBackupSqlite = () => null);
    tearDown(() => resolveBackupSqlite = Sqlite.open);

    test(
      'create takes the host path and reads the document snapshots',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final sink = BackupSink(
          settings: {
            'remote_dns': 'https://8.8.8.8/dns-query',
            'profileCurrent': '4',
          },
          markers: [
            {'key': 'seen-1', 'marked_at': 1700000000},
          ],
        );
        final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
        final host = fake.toHost();

        final envelope = await createBackup(
          env: hostEnv(source.path, host),
          scope: 'all',
          host: host,
        );

        expect(
          fake.methods,
          containsAll(['settings.snapshot', 'markers.snapshot']),
        );
        expect(fake.methods, isNot(contains('data.roomSnapshot')));
        expect(envelope['profiles'], hasLength(2));
        final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
        expect(
          decoded.parts.profiles &&
              decoded.parts.routes &&
              decoded.parts.settings,
          isTrue,
        );
        final embedded = await writeContainerBytes(decoded.database!);
        addTearDown(embedded.close);
        expect(
          embedded.query('SELECT COUNT(*) FROM profiles').first.values.first,
          3,
        );
        expect(
          embedded
              .query('SELECT COUNT(*) FROM route_object')
              .first
              .values
              .first,
          1,
        );
        expect(
          embedded
              .query("SELECT value FROM settings WHERE key = 'remote_dns'")
              .first
              .values
              .first,
          'https://8.8.8.8/dns-query',
        );
        expect(
          embedded.query('SELECT COUNT(*) FROM markers').first.values.first,
          2,
        );
      },
    );

    test('restore takes the host path: document first, then settings.restore and markers.restore', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      seedRouteDocuments(source.path);
      final sourceSink = BackupSink(
        settings: {'remote_dns': 'new'},
        markers: [
          {'key': 'new-marker', 'marked_at': 5},
        ],
      );
      final envelope = await createBackup(
        env: envFor(source.path, sink: sourceSink),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      final sink = BackupSink(
        settings: {'remote_dns': 'old', 'deviceId': 'phone'},
      );
      final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
      final host = fake.toHost();
      await seedDocument(target.path, oldCatalogDocument());
      final before = scalar(target, 'SELECT COUNT(*) FROM profiles');

      await restoreBackup(
        env: hostEnv(target.path, host),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        host: host,
      );

      // The document is the restore's only profiles copy (stage B).
      final doc = await restoredDocument(target.path);
      expect(doc.profiles.map((p) => p.name), contains('dart-only'));
      expect(sink.settings['remote_dns'], 'new');
      expect(sink.settings['deviceId'], 'phone');
      expect(sink.settingsRestores, 1);
      expect(sink.markerRestores, 1);
      expect(fake.methods, isNot(contains('data.applyRoomSnapshot')));
      // Ordering: the settings/markers document writes happen after the
      // document write and before the route documents are replaced.
      final restoreCalls = fake.methods
          .where((m) => m.endsWith('.restore'))
          .toList();
      expect(restoreCalls, ['settings.restore', 'markers.restore']);
      // The legacy database is never a target.
      expect(scalar(target, 'SELECT COUNT(*) FROM profiles'), before);
    });

    test(
      'a route write failure after settings/markers rolls every section back',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(source.dispose);
        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(
          source.path,
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{'action': 'reject'},
            ],
            'final': 'proxy',
          },
        );
        final sourceSink = BackupSink(
          settings: {'remote_dns': 'new'},
          markers: [
            {'key': 'new-marker', 'marked_at': 5},
          ],
        );
        final envelope = await createBackup(
          env: envFor(source.path, sink: sourceSink),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        seedRouteDocuments(
          target.path,
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{'action': 'sniff'},
            ],
            'final': 'proxy',
          },
        );
        final sink = BackupSink(
          settings: {'remote_dns': 'old', 'deviceId': 'phone'},
          markers: [
            {'key': 'old-marker', 'marked_at': 1},
          ],
        );
        final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
        final host = fake.toHost();
        // The route replace is the last data write: settings and markers have
        // already been applied when this fails.
        final env = BackupEnvironment(
          databasePath: target.path,
          appVersion: 'test',
          deviceId: 'd',
          deviceName: 'D',
          defaultGroupName: 'Default',
          preferences: const <String, Object?>{},
          settingsDocument: const <String, Object?>{},
          qualityDocument: const <String, Object?>{},
          profileDocument: () async => documentStore(target.path).readFresh(),
          applyRestoredProfiles: (d) =>
              documentStore(target.path).replaceAll(d),
          settingsSnapshot: () => host.settingsSnapshot(),
          markersSnapshot: () => host.markersSnapshot(),
          restoreSettings: (r) => host.restoreSettings(
            settings: r.settings,
            fromAndroid: r.fromAndroid,
            restoredProfiles: r.restoredProfiles,
            groupIds: r.groupIds,
            profileIds: r.profileIds,
          ),
          restoreMarkers: (rows) => host.restoreMarkers(rows),
        );

        // The route replace is the last data write: settings and markers have
        // already been applied when this fails. Inject the failure at the seam.
        restoreRouteObjectOverride = (path, routeObject) async {
          throw StateError('route write failed');
        };
        addTearDown(() => restoreRouteObjectOverride = null);
        await expectLater(
          restoreBackup(
            env: env,
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            host: host,
          ),
          throwsA(
            isA<BackupWriteException>().having(
              (e) => e.message,
              'message',
              contains('route write failed'),
            ),
          ),
        );
        // All four documents are back to their pre-restore state.
        expect(
          (await restoredDocument(target.path)).profiles.single.name,
          'old-node',
        );
        expect(sink.settings['remote_dns'], 'old');
        expect(sink.markers.single['key'], 'old-marker');
        expect(
          ((jsonDecode(
                    routeDocuments(target.path)
                            .readTable('route_object')
                            .single['json']
                        as String,
                  ) as Map)['rules']
                  as List)
              .single,
          isA<Map>().having((rule) => rule['action'], 'action', 'sniff'),
        );
      },
    );

    test(
      'the host snapshot restores settings/markers/UI after a UI-apply failure',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(source.dispose);
        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final sourceSink = BackupSink(
          settings: {'remote_dns': 'new'},
          markers: [
            {'key': 'new-marker', 'marked_at': 5},
          ],
        );
        final envelope = await createBackup(
          env: envFor(source.path, sink: sourceSink),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        final sink = BackupSink(
          settings: {'remote_dns': 'old', 'deviceId': 'phone'},
          markers: [
            {'key': 'old-marker', 'marked_at': 1},
          ],
          uiDocuments: {
            'uiPreferences': '{"theme":"light"}',
            'uiSettings': '{"language":"en"}',
            // The quality document did not exist before: the rollback removes
            // the key the restore created.
            'uiQuality': null,
          },
        );
        final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
        final host = fake.toHost();
        Object? result;
        try {
          await restoreBackup(
            env: hostEnv(target.path, host),
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            host: host,
            applyUi: (ui) async {
              // The native writer commits some keys before it fails.
              sink.uiDocuments['uiPreferences'] = '{"theme":"dark"}';
              sink.uiDocuments['uiQuality'] = '{"score":9}';
              throw StateError('ui rejected');
            },
          );
        } on Object catch (error) {
          result = error;
        }
        expect(result, isA<BackupWriteException>());
        expect(
          (result as BackupWriteException).message,
          contains('ui rejected'),
        );
        expect(sink.settings['remote_dns'], 'old');
        expect(sink.settings['deviceId'], 'phone');
        expect(sink.markers.single['key'], 'old-marker');
        expect(
          (await restoredDocument(target.path)).profiles.single.name,
          'old-node',
        );
        expect(sink.uiDocuments['uiPreferences'], '{"theme":"light"}');
        expect(sink.uiDocuments['uiSettings'], '{"language":"en"}');
        expect(
          sink.uiDocuments.containsKey('uiQuality'),
          isFalse,
          reason: 'an absent-before UI document is removed again',
        );
        expect(fake.methods, contains('settings.documents.snapshot'));
        expect(fake.methods, contains('settings.documents.restore'));
      },
    );

    test(
      'a host rollback failure is reported without masking the cause',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(source.dispose);
        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(
            source.path,
            sink: BackupSink(settings: {'remote_dns': 'new'}),
          ),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        final sink = BackupSink(settings: {'remote_dns': 'old'})
          ..failDocumentRestore = true;
        final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
        final host = fake.toHost();
        Object? result;
        try {
          await restoreBackup(
            env: hostEnv(target.path, host),
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            host: host,
            applyUi: (ui) async => throw StateError('ui rejected'),
          );
        } on Object catch (error) {
          result = error;
        }
        expect(result, isA<BackupWriteException>());
        final message = (result as BackupWriteException).message;
        expect(message, contains('ui rejected'));
        expect(message, contains('could not be restored'));
      },
    );

    test('a successful host restore keeps the new documents and only snapshots once', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      seedRouteDocuments(source.path);
      final sourceSink = BackupSink(settings: {'remote_dns': 'new'});
      final envelope = await createBackup(
        env: envFor(source.path, sink: sourceSink),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      await seedDocument(target.path, oldCatalogDocument());
      final sink = BackupSink(settings: {'remote_dns': 'old'});
      final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
      final host = fake.toHost();
      final result = await restoreBackup(
        env: hostEnv(target.path, host),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        host: host,
      );
      expect(result.warnings, isEmpty);
      expect(result.ui, isA<Map<String, Object?>>());
      expect(
        (await restoredDocument(target.path)).profiles.map((p) => p.name),
        contains('dart-only'),
      );
      expect(sink.settings['remote_dns'], 'new');
      expect(
        fake.methods.where((m) => m == 'settings.documents.snapshot'),
        hasLength(1),
      );
      expect(fake.methods, isNot(contains('settings.documents.restore')));
    });

    test('a failed document write aborts the host restore before the settings write', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      final sink = BackupSink(settings: {'remote_dns': 'old'});
      final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
      final host = fake.toHost();
      await seedDocument(target.path, oldCatalogDocument());
      final env = BackupEnvironment(
        databasePath: target.path,
        appVersion: 'test',
        deviceId: 'd',
        deviceName: 'D',
        defaultGroupName: 'Default',
        preferences: const <String, Object?>{},
        settingsDocument: const <String, Object?>{},
        qualityDocument: const <String, Object?>{},
        profileDocument: () async {
          final store = documentStore(target.path);
          return await store.exists() ? await store.readFresh() : null;
        },
        applyRestoredProfiles: (d) async => throw StateError('disk full'),
        settingsSnapshot: () => host.settingsSnapshot(),
        markersSnapshot: () => host.markersSnapshot(),
        restoreSettings: (r) => host.restoreSettings(
          settings: r.settings,
          fromAndroid: r.fromAndroid,
          restoredProfiles: r.restoredProfiles,
          groupIds: r.groupIds,
          profileIds: r.profileIds,
        ),
        restoreMarkers: (rows) => host.restoreMarkers(rows),
      );

      await expectLater(
        restoreBackup(
          env: env,
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'all',
          strategy: 'Override',
          host: host,
        ),
        throwsA(
          isA<BackupWriteException>().having(
            (e) => e.message,
            'message',
            contains('disk full'),
          ),
        ),
      );

      expect(sink.settingsRestores, 0);
      expect(sink.markerRestores, 0);
      expect(sink.settings['remote_dns'], 'old');
      final kept = await restoredDocument(target.path);
      expect(kept.profiles.single.name, 'old-node');
    });

    test('a pre-migration install (no document yet) gets the catalog in the document', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'profiles',
        sqlite: openBackupSqlite(),
      );
      final sink = BackupSink();
      final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
      final host = fake.toHost();
      expect(await documentStore(target.path).exists(), isFalse);

      ProfilesDocument? restored;
      await restoreBackup(
        env: hostEnv(target.path, host, onRestored: (d) => restored = d),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'profiles',
        strategy: 'Override',
        host: host,
      );
      expect(restored, isNotNull);
      expect((await restoredDocument(target.path)).profiles, hasLength(3));
      // The selection repair was told the restored ids, not a database seed.
      expect(sink.settings['current_group'], '1');
    });

    test(
      'a restore that cannot write the document refuses and changes nothing',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(source.dispose);
        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'profiles',
          sqlite: openBackupSqlite(),
        );
        final sink = BackupSink(settings: {'remote_dns': 'mine'});
        final fake = FakeBackupHost(openBackupSqlite(), sink: sink);
        final host = fake.toHost();
        final env = BackupEnvironment(
          databasePath: target.path,
          appVersion: 'test',
          deviceId: 'd',
          deviceName: 'D',
          defaultGroupName: 'Default',
          preferences: const <String, Object?>{},
          settingsDocument: const <String, Object?>{},
          qualityDocument: const <String, Object?>{},
          settingsSnapshot: () => host.settingsSnapshot(),
          markersSnapshot: () => host.markersSnapshot(),
          restoreSettings: (r) => host.restoreSettings(
            settings: r.settings,
            fromAndroid: r.fromAndroid,
            restoredProfiles: r.restoredProfiles,
            groupIds: r.groupIds,
            profileIds: r.profileIds,
          ),
          restoreMarkers: (rows) => host.restoreMarkers(rows),
        );
        await expectLater(
          restoreBackup(
            env: env,
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'profiles',
            strategy: 'Override',
            host: host,
          ),
          throwsA(isA<BackupWriteException>()),
        );
        expect(sink.settingsRestores, 0);
        expect(sink.settings['remote_dns'], 'mine');
        expect(await documentStore(target.path).exists(), isFalse);
      },
    );

    test('a settings failure after the document write restores the previous document', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'profiles',
        sqlite: openBackupSqlite(),
      );
      await seedDocument(target.path, oldCatalogDocument());
      final fake = FakeBackupHost(openBackupSqlite());
      final host = fake.toHost();
      final env = BackupEnvironment(
        databasePath: target.path,
        appVersion: 'test',
        deviceId: 'd',
        deviceName: 'D',
        defaultGroupName: 'Default',
        preferences: const <String, Object?>{},
        settingsDocument: const <String, Object?>{},
        qualityDocument: const <String, Object?>{},
        profileDocument: () async => documentStore(target.path).readFresh(),
        applyRestoredProfiles: (d) async =>
            documentStore(target.path).replaceAll(d),
        settingsSnapshot: () => host.settingsSnapshot(),
        markersSnapshot: () => host.markersSnapshot(),
        restoreSettings: (r) async => throw StateError('settings write failed'),
        restoreMarkers: (rows) => host.restoreMarkers(rows),
      );
      await expectLater(
        restoreBackup(
          env: env,
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Override',
          host: host,
        ),
        throwsA(
          isA<BackupWriteException>().having(
            (e) => e.message,
            'message',
            contains('previous configuration document was restored'),
          ),
        ),
      );
      final doc = await restoredDocument(target.path);
      expect(doc.profiles.single.name, 'old-node');
      expect(doc.groups.single.name, 'Old');
    });

    test(
      'host wire exposes the document methods and none of the retired Room ops',
      () async {
        final seen = <String, Set<String>>{};
        final host = RoomSnapshotHost(
          call: (method, [args]) async {
            seen[method] = (args is Map)
                ? args.keys.map((k) => '$k').toSet()
                : <String>{};
            return switch (method) {
              'settings.snapshot' => <String, dynamic>{'rows': <dynamic>[]},
              'markers.snapshot' => <String, dynamic>{'rows': <dynamic>[]},
              'settings.restore' => <String, dynamic>{'warnings': <dynamic>[]},
              _ => null,
            };
          },
        );

        await host.settingsSnapshot();
        await host.markersSnapshot();
        await host.restoreSettings(
          settings: const <String, String>{},
          fromAndroid: true,
          restoredProfiles: true,
          groupIds: const <int>[1],
          profileIds: const <int>[1],
        );
        await host.restoreMarkers(const <Map<String, Object?>>[]);

        expect(
          seen.keys,
          containsAll([
            'settings.snapshot',
            'markers.snapshot',
            'settings.restore',
            'markers.restore',
          ]),
        );
        expect(seen.keys, isNot(contains('data.roomSnapshot')));
        expect(seen.keys, isNot(contains('data.applyRoomSnapshot')));
        expect(seen.keys, isNot(contains('data.roomProfiles')));
        // The one-time legacy read retired with the migration chain: the host
        // transport no longer exposes it at all.
        expect(seen.keys, isNot(contains('data.legacyRows')));
        expect(
          seen['settings.restore'],
          containsAll([
            'hasSettings',
            'settings',
            'fromAndroid',
            'restoredProfiles',
            'restoredGroupIds',
            'restoredProfileIds',
          ]),
        );
      },
    );

    test(
      'the container transport is backup.container and has no live-database op',
      () async {
        // C2c1: the SQL transport moved off `data.roomSql`. It is container-only —
        // the ops Dart can send are the six that touch a backup file, and there is
        // no `openRoom` (a live handle does not exist on this channel).
        final ops = <String, List<Object?>>{};
        final host = RoomSnapshotHost(
          call: (method, [args]) async {
            final op = args is Map ? args['op'] : null;
            ops.putIfAbsent(method, () => <Object?>[]).add(op);
            return switch (op) {
              'open' => <String, dynamic>{'handle': 'h1'},
              'query' => <dynamic>[],
              'exec' => 0,
              'readBytes' => <String, dynamic>{
                'bytes': base64Encode(<int>[1]),
              },
              _ => null,
            };
          },
        );

        final handle = await host.openSql(
          '/tmp/container/backup.db',
          write: true,
        );
        await host.sqlQuery(handle, 'SELECT 1');
        await host.sqlExec(handle, 'PRAGMA defer_foreign_keys = ON');
        await host.writeBytes('/tmp/container/out.db', <int>[1]);
        await host.readBytes('/tmp/container/out.db');
        await host.closeSql(handle);

        expect(ops.keys, ['backup.container']);
        expect(ops['backup.container'], [
          'open',
          'query',
          'exec',
          'writeBytes',
          'readBytes',
          'close',
        ]);
        expect(ops['backup.container'], isNot(contains('openRoom')));
      },
    );

    test('the container channel refuses the live database and the documents directory', () async {
      final fake = FakeBackupHost(
        openBackupSqlite(),
        containerRoot: Directory.systemTemp.path,
      );
      final host = fake.toHost();
      final dir = await Directory.systemTemp.createTemp('container-guard-');
      addTearDown(() => dir.deleteSync(recursive: true));

      final okPath = '${dir.path}/backup.db';
      final handle = await host.openSql(okPath, write: true);
      await host.closeSql(handle);
      expect(File(okPath).existsSync(), isTrue);

      expect(
        () =>
            fake.confine('${Directory.systemTemp.path}/databases/sager_net.db'),
        throwsA(isA<StateError>()),
      );
      expect(
        () => fake.confine('${dir.path}/sager_net.db-wal'),
        throwsA(isA<StateError>()),
      );
      expect(
        () => fake.confine(
          '${Directory.systemTemp.path}/documents/route_object.json',
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        () => fake.confine(
          '${Directory.systemTemp.path}/routeprofiles/srslist.h',
        ),
        throwsA(isA<StateError>()),
      );
      expect(
        () =>
            fake.confine('${Directory.systemTemp.path}/../elsewhere/backup.db'),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        host.openSql(
          '${Directory.systemTemp.path}/documents/backup.db',
          write: true,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
