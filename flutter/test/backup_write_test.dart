// Dart backup write path: documents -> THRN -> documents.
// Split from backup_write_test.dart; assertions and helpers are unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show ConfigurationRow, NodeRow, ProfilesDocument;
import 'package:flrone/services/backup_store.dart'
    show thrnDecode, thrnEncode, thrnAndroidMeta, ThrnParts;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';

import 'support/backup_write_support.dart';

void main() {
  group('Dart backup write path (documents -> THRN -> documents)', () {
    test('export reads the Dart document, not the legacy database', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(source.dispose);
      await seedDocument(source.path, sampleDocument());

      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'profiles',
        sqlite: openBackupSqlite(),
      );

      // The preview and the embedded snapshot both carry the document's rows.
      expect(envelope['profiles'], hasLength(2));
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      final embedded = await writeContainerBytes(decoded.database!);
      addTearDown(embedded.close);
      expect(
        embedded.query('SELECT COUNT(*) FROM profiles').first.values.first,
        3,
      );
      expect(
        embedded
            .query("SELECT name FROM profiles WHERE id = 4")
            .first
            .values
            .first,
        'dart-only',
      );
      // Room's stale rows never enter: node-b exists only in the legacy file.
      expect(
        embedded.query("SELECT name FROM profiles WHERE name = 'node-b'"),
        isEmpty,
      );
    });

    test('create -> restore round-trips profiles, routes, settings and markers', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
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
        settings: {
          'remote_dns': 'https://8.8.8.8/dns-query',
          'appTheme': 'dark',
          'profileCurrent': '4',
          'deviceId': 'source-device',
          'webdavServer': 'https://private.test/',
        },
        markers: [
          {'key': 'seen-1', 'marked_at': 1700000000},
        ],
      );
      final envelope = await createBackup(
        env: envFor(source.path, sink: sourceSink),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      // The target has its own catalog, documents and selection.
      await seedDocument(target.path, oldCatalogDocument());
      routeDocuments(target.path).writeTable('route_object', [
        <String, Object?>{
          'id': 1,
          'json': jsonEncode(<String, Object?>{
            'rules': <Object?>[
              <String, Object?>{'action': 'reject'},
            ],
            'final': 'proxy',
          }),
          'revision': 0,
        },
      ]);
      final targetSink = BackupSink(
        settings: {
          'deviceId': 'target-device',
          'webdavServer': 'local',
          'remote_dns': 'old',
          'appTheme': 'light',
          'current_group': '99',
          'profileId': '99',
        },
        markers: [
          {'key': 'old-marker', 'marked_at': 1},
        ],
      );
      final before = scalar(target, 'SELECT COUNT(*) FROM profiles');

      await restoreBackup(
        env: envFor(target.path, sink: targetSink),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );

      // Profiles/groups: the document is the only copy.
      final doc = await restoredDocument(target.path);
      expect(
        doc.profiles.map((p) => p.name),
        containsAll(['node-a', 'dart-only', 'node-c']),
      );
      expect(doc.groups.map((g) => g.name), containsAll(['Default', 'Sub']));
      expect(doc.nextProfileId, greaterThanOrEqualTo(5));

      // Routes: the native route document was replaced whole-set.
      final route = backupRouteFromRow(
        routeDocuments(target.path).readTable('route_object').single['json']
            as String,
      );
      final routeRules = route['rules'] as List;
      expect(routeRules, hasLength(1));
      expect((routeRules.single as Map)['action'], 'route');

      // Settings: merged through the sink, device-local untouched.
      expect(targetSink.settings['remote_dns'], 'https://8.8.8.8/dns-query');
      expect(targetSink.settings['appTheme'], 'dark');
      expect(targetSink.settings['deviceId'], 'target-device');
      expect(targetSink.settings['webdavServer'], 'local');
      expect(targetSink.settings['current_group'], '1');
      expect(targetSink.settings['profileCurrent'], '4');
      expect(targetSink.settings['profileId'], isNull);
      expect(targetSink.settingsRestores, 1);

      // Markers: whole-set replacement plus the one-time IPv6 migration marker.
      expect(targetSink.markerRestores, 1);
      expect(targetSink.markers.map((r) => r['key']), contains('seen-1'));
      expect(targetSink.markers.any((r) => r['key'] == 'old-marker'), isFalse);
      expect(
        targetSink.markers.map((r) => r['key']),
        contains('migration.tun_private_ranges_ipv6'),
      );

      // Nothing reads or writes the legacy database.
      expect(scalar(target, 'SELECT COUNT(*) FROM profiles'), before);
    });

    test(
      'restore keeps the highest id and raises the document counter',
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
        await seedDocument(
          source.path,
          ProfilesDocument(
            nextProfileId: 9,
            nextGroupId: 2,
            groups: const [
              ConfigurationRow(id: 1, name: 'Default', displayOrder: 1),
            ],
            profiles: const [
              NodeRow(
                id: 8,
                type: 'ss',
                name: 'high',
                gid: 1,
                userOrder: 0,
                outboundJson: '{}',
              ),
            ],
          ),
        );
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'profiles',
          sqlite: openBackupSqlite(),
        );
        await seedDocument(
          target.path,
          ProfilesDocument(
            nextProfileId: 2,
            nextGroupId: 2,
            groups: const [
              ConfigurationRow(id: 1, name: 'Old', displayOrder: 1),
            ],
            profiles: const [
              NodeRow(
                id: 1,
                type: 'ss',
                name: 'old',
                gid: 1,
                userOrder: 0,
                outboundJson: '{}',
              ),
            ],
          ),
        );
        await restoreBackup(
          env: envFor(target.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        );
        final doc = await restoredDocument(target.path);
        expect(doc.profiles.single.id, 8);
        expect(doc.nextProfileId, 9);
      },
    );

    test(
      'a container with a blank settings table does not wipe the live settings',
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
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final blank = await withoutSettings(envelope);

        final targetSink = BackupSink(
          settings: {'remote_dns': 'mine', 'appTheme': 'light'},
        );
        await seedDocument(target.path, oldCatalogDocument());
        await restoreBackup(
          env: envFor(target.path, sink: targetSink),
          bytes: blank,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        // Nothing to apply: the live values stay and only the selection is repaired.
        expect(targetSink.settings['remote_dns'], 'mine');
        expect(targetSink.settings['appTheme'], 'light');
        expect(targetSink.settings['current_group'], '1');
      },
    );

    test(
      'profiles-only scope does not touch routes, settings or markers',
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
        final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
        expect(decoded.parts.routes, isFalse);
        expect(decoded.parts.settings, isFalse);

        await seedDocument(target.path, oldCatalogDocument());
        routeDocuments(target.path).writeTable('route_object', [
          <String, Object?>{
            'id': 1,
            'json': jsonEncode(<String, Object?>{
              'rules': <Object?>[
                <String, Object?>{'action': 'sniff'},
              ],
              'final': 'proxy',
            }),
            'revision': 0,
          },
        ]);
        final targetSink = BackupSink(
          settings: {'remote_dns': 'mine'},
          markers: [
            {'key': 'keep', 'marked_at': 3},
          ],
        );
        await restoreBackup(
          env: envFor(target.path, sink: targetSink),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        );
        expect(targetSink.settings['remote_dns'], 'mine');
        expect(targetSink.markers.single['key'], 'keep');
        expect(targetSink.markerRestores, 0);
        final route = backupRouteFromRow(
          routeDocuments(target.path).readTable('route_object').single['json']
              as String,
        );
        expect(((route['rules'] as List).single as Map)['action'], 'sniff');
      },
    );

    test('an empty store exports without a profiles part; the restore touches '
        'no catalog (D-03)', () async {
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
      // No document, no route documents, no settings: a fresh install.
      final envelope = await createBackup(
        env: envFor(source.path, sink: BackupSink()),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      expect(envelope['profiles'], isEmpty);
      // D-03: an empty catalog must not be advertised as a profiles part —
      // restoring it used to replace the target's catalog with a single
      // Default group.
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      expect(decoded.parts.profiles, isFalse);

      final sink = BackupSink();
      await restoreBackup(
        env: envFor(target.path, sink: sink),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      // The target stays a fresh install: no Default group is synthesised
      // over it, and no profiles part was advertised.
      expect(await documentStore(target.path).exists(), isFalse);
      // No route part content in the container: the live global document is
      // untouched (still absent).
      expect(routeDocuments(target.path).readTable('route_object'), isEmpty);
    });

    test('table repair: orphan profiles are moved and untabbed groups get an order', () async {
      final dir = await Directory.systemTemp.createTemp('thrn-repair-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final path = '${dir.path}/malformed.db';
      final db = openBackupSqlite().openDatabase(path, readOnly: false)!;
      for (final sql in backupDesktopDdl) {
        db.execute(sql);
      }
      db.execute("INSERT INTO groups (id, name) VALUES (1, 'Only')");
      db.execute(
        "INSERT INTO profiles (id, type, name, gid, outbound_json) VALUES (7, 'socks', 'orphan', 999, '{}')",
      );
      db.execute("UPDATE groups SET profiles_json = '[7]' WHERE id = 1");
      db.execute(
        "INSERT INTO entity_ids (profile_last_id, group_last_id, otp_profile_last_id) VALUES (7, 1, 0)",
      );
      db.close();
      final container = thrnEncode(
        thrnAndroidMeta(
          parts: const ThrnParts(
            profiles: true,
            routes: false,
            settings: false,
          ),
          appVersion: 'x',
          deviceId: 'x',
          deviceName: 'x',
          createdAt: 'x',
        ),
        {'database': File(path).readAsBytesSync()},
      );
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      final result = await restoreBackup(
        env: envFor(target.path),
        bytes: container,
        scope: 'profiles',
        strategy: 'Compatible',
        sqlite: openBackupSqlite(),
      );
      final doc = await restoredDocument(target.path);
      expect(doc.profiles.single.gid, 1);
      expect(
        result.warnings,
        contains(
          matches(RegExp(r'profiles whose group is missing were moved')),
        ),
      );
      expect(
        result.warnings,
        contains(matches(RegExp(r'groups without a tab position were added'))),
      );
    });

    test(
      'a damaged container is refused before touching the documents',
      () async {
        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        final sink = BackupSink(settings: {'remote_dns': 'mine'});
        final bytes = thrnEncode(
          thrnAndroidMeta(
            parts: const ThrnParts(
              profiles: true,
              routes: true,
              settings: true,
            ),
            appVersion: 'x',
            deviceId: 'x',
            deviceName: 'x',
            createdAt: 'x',
          ),
          {'database': utf8.encode('SQLite format 3\u0000')},
        );
        final damaged = bytes.sublist(0, bytes.length - 5);
        await expectLater(
          restoreBackup(
            env: envFor(target.path, sink: sink),
            bytes: damaged,
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
          ),
          throwsA(isA<Exception>()),
        );
        expect(await documentStore(target.path).exists(), isFalse);
        expect(sink.settingsRestores, 0);
        expect(sink.settings['remote_dns'], 'mine');
      },
    );

    test(
      'an old (v1) container without parts restores every document part',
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
          settings: {'remote_dns': 'https://8.8.8.8/dns-query'},
        );
        final envelope = await createBackup(
          env: envFor(source.path, sink: sourceSink),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
        final v1 = thrnEncode(
          {'platform': 'android', 'created_at': 'old'},
          {'database': decoded.database!},
          version: 1,
        );
        final sink = BackupSink();
        await restoreBackup(
          env: envFor(target.path, sink: sink),
          bytes: v1,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        expect((await restoredDocument(target.path)).profiles, hasLength(3));
        expect(
          routeDocuments(target.path).readTable('route_object'),
          hasLength(1),
        );
        expect(sink.settings['remote_dns'], 'https://8.8.8.8/dns-query');
      },
    );

    test(
      'desktop DDL and column mapping match the Kotlin DesktopSchema contract',
      () {
        expect(backupDesktopDdl, hasLength(10)); // 8 CREATE + 1 ALTER + 1 index
        expect(
          backupDesktopColumns('profiles'),
          containsAll(['latency_at', 'outbound_json', 'traffic_dl']),
        );
        expect(backupDesktopColumns('profiles'), hasLength(15));
        expect(
          backupDesktopColumns('groups'),
          containsAll([
            'profiles_json',
            'route_id',
            'sub_metadata_json',
            'sort_method',
          ]),
        );
        expect(backupDesktopColumns('groups'), hasLength(25));
        expect(backupDesktopColumns('route_object'), [
          'id',
          'json',
          'revision',
        ]);
        expect(backupDesktopColumns('settings'), ['key', 'value']);
        expect(backupDesktopColumns('markers'), ['key', 'marked_at']);
      },
    );

    test(
      'a container whose parts do not match the scope restores what it can',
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
        final sink = BackupSink();
        await restoreBackup(
          env: envFor(target.path, sink: sink),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        expect((await restoredDocument(target.path)).profiles, hasLength(3));
        // No routes/settings part in the container: the live ones stay.
        expect(sink.settingsRestores, 1);
        expect(sink.markerRestores, 0);
      },
    );
  });
}
