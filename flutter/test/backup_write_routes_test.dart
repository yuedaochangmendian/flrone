// Host-backed backup path: route documents and the global rule pool.
// Split from backup_write_test.dart; assertions and helpers are unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show
        ConfigurationRow,
        NodeRow,
        ProfilesDocument,
        documentsDirFromDatabasePath;
import 'package:flrone/services/route_documents.dart';
import 'package:flrone/data/sqlite.dart' show Sqlite;
import 'package:flrone/services/backup_store.dart'
    show thrnDecode;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';

import 'support/backup_write_support.dart';

void main() {
  group('host-backed path: route documents and global rules', () {
    // On a stock Android device `Sqlite.open()` answers null: the app may only
    // dlopen public.libraries.txt entries and AOSP has no libsqlite3.so. These
    // tests pass a mock RoomSnapshotHost and NO `sqlite` so create/restore take
    // the host branch; the mock emulates the Kotlin document ops and container
    // transport over real SQL.
    setUp(() => resolveBackupSqlite = () => null);
    tearDown(() => resolveBackupSqlite = Sqlite.open);

    test('the host-path live column shape is the desktop DDL, pinned to real SQLite', () async {
      // With no live handle, `_stageTable` validates a container against the DDL
      // parse instead of `PRAGMA table_info` on the database. Pin that parse to
      // SQLite's own reading of the same DDL so the two can not drift.
      final sqlite = openBackupSqlite();
      final dir = await Directory.systemTemp.createTemp('desktop-ddl-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final db = sqlite.openDatabase('${dir.path}/desk.db', readOnly: false)!;
      addTearDown(db.close);
      for (final sql in backupDesktopDdl) {
        db.execute(sql);
      }
      for (final table in const ['profiles', 'groups', 'global_route_rules']) {
        final actual = db
            .query('PRAGMA table_info(`$table`)')
            .where(
              (row) =>
                  row['name'] != 'created_at' && row['name'] != 'updated_at',
            )
            .map(
              (row) => (
                name: '${row['name']}',
                notNull: row['notnull'] == 1,
                defaultSql: row['dflt_value'] as String?,
              ),
            )
            .toList();
        expect(actual, backupDesktopColumnInfo(table), reason: table);
      }
    });

    test('routes back up from the kernel documents and restore into them', () async {
      // ADR 0006 stage A: the live route store is the kernel's documents. A
      // backup must not export a database freeze, and a restore must land where
      // the app reads.
      final source = await RoomFixture.create(openBackupSqlite(), seed: seedRoom);
      addTearDown(source.dispose);
      await seedDocument(source.path, sampleDocument());
      seedRouteDocuments(source.path);

      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      final embedded = await writeContainerBytes(decoded.database!);
      addTearDown(embedded.close);
      final names = embedded
          .query('SELECT name FROM global_route_rules ORDER BY rule_id')
          .map((row) => row.values.first)
          .toList();
      expect(names, contains('kernel-rule'));

      final target = await RoomFixture.create(openBackupSqlite(), seed: seedRoom);
      addTearDown(target.dispose);
      routeDocuments(target.path).writeTable('global_route_rules', [
        {'rule_id': 1, 'rule_order': 0, 'name': 'stale'},
      ]);
      await restoreBackup(
        env: envFor(target.path),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      final restored = routeDocuments(target.path)
          .readTable('global_route_rules');
      expect(restored.map((row) => row['name']), contains('kernel-rule'));
      expect(restored.any((row) => row['name'] == 'stale'), isFalse);
    });

    test(
      'a profiles-only restore clears the surviving routes source_gid',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        final docs = routeDocuments(source.path);
        docs.writeTable('global_route_rules', [
          {'rule_id': 5, 'rule_order': 0, 'name': 'kept'},
        ]);

        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'profiles',
          sqlite: openBackupSqlite(),
        );
        await restoreBackup(
          env: envFor(source.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        );
        final kept = docs.readTable('global_route_rules');
        expect(kept.single['name'], 'kept');
      },
    );

    test(
      'the global added-rules pool round-trips through the backup',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(
          source.path,
          global: [
            {
              'rule_id': 1,
              'rule_order': 0,
              'name': 'global-a',
              'action': 'hijack-dns',
            },
          ],
        );

        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        // The container itself carries the pool — the export side of the claim.
        final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
        final embedded = await writeContainerBytes(decoded.database!);
        addTearDown(embedded.close);
        expect(
          embedded
              .query('SELECT name FROM global_route_rules ORDER BY rule_id')
              .map((row) => row.values.first),
          ['global-a'],
        );
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        routeDocuments(target.path).writeTable('global_route_rules', [
          {'rule_id': 9, 'name': 'stale-global'},
        ]);
        await restoreBackup(
          env: envFor(target.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        final global = routeDocuments(target.path)
            .readTable('global_route_rules');
        expect(global.single['name'], 'global-a');
        expect(global.single['action'], 'hijack-dns');
      },
    );

    test('a container without the global table leaves the live pool alone', () async {
      final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
      addTearDown(source.dispose);
      final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
      addTearDown(target.dispose);
      await seedDocument(source.path, sampleDocument());
      seedRouteDocuments(source.path);
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      await seedDocument(target.path, oldCatalogDocument());
      seedRouteDocuments(
        target.path,
        global: [
          {'rule_id': 9, 'name': 'kept-global'},
        ],
      );
      await restoreBackup(
        env: envFor(target.path),
        bytes: await withoutGlobalRules(envelope),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      // The other two documents were replaced; the pool was not carried, so it
      // survives untouched — null is "do not replace", not "no rules".
      expect(
        routeDocuments(target.path)
            .readTable('global_route_rules')
            .single['name'],
        'kept-global',
      );
    });

    test(
      'a profiles-only restore never resurrects the source global pool',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(
          source.path,
          global: [
            {'rule_id': 1, 'rule_order': 0, 'name': 'source-global'},
          ],
        );
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        seedRouteDocuments(
          target.path,
          global: [
            {'rule_id': 9, 'name': 'kept-global'},
          ],
        );
        await restoreBackup(
          env: envFor(target.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        );
        // Profiles came over; the pool is not part of a one-sided restore.
        expect(
          (await restoredDocument(target.path)).profiles.map((p) => p.name),
          contains('node-a'),
        );
        expect(
          routeDocuments(target.path)
              .readTable('global_route_rules')
              .single['name'],
          'kept-global',
        );
      },
    );

    test(
      'a later UI failure restores the profiles and the route documents',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(
          source.path,
          global: [
            {'rule_id': 1, 'rule_order': 0, 'name': 'source-global'},
          ],
        );
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        seedRouteDocuments(
          target.path,
          global: [
            {'rule_id': 3, 'rule_order': 0, 'name': 'old-global'},
          ],
        );
        await expectLater(
          restoreBackup(
            env: envFor(target.path),
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
            applyUi: (ui) async => throw StateError('ui rejected'),
          ),
          throwsA(
            isA<BackupWriteException>()
                .having(
                  (e) => e.message,
                  'message',
                  contains('The previous configuration document was restored.'),
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('The previous route document was restored.'),
                ),
          ),
        );
        // Both documents are the pre-restore ones, contents included.
        final doc = await restoredDocument(target.path);
        expect(doc.profiles.single.name, 'old-node');
        expect(doc.groups.single.name, 'Old');
        final routes = routeDocuments(target.path);
        expect(
          routes.readTable('global_route_rules').single['name'],
          'old-global',
        );
      },
    );

    test(
      'a later failure puts the previous global route document back',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        routeDocuments(target.path).writeTable('global_route_rules', [
          {'rule_id': 7, 'rule_order': 0, 'name': 'old-global'},
        ]);
        await expectLater(
          restoreBackup(
            env: envFor(target.path),
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
            applyUi: (ui) async => throw StateError('ui rejected'),
          ),
          throwsA(
            isA<BackupWriteException>().having(
              (e) => e.message,
              'message',
              contains('The previous route document was restored.'),
            ),
          ),
        );
        expect(
          routeDocuments(target.path)
              .readTable('global_route_rules')
              .single['name'],
          'old-global',
        );
        expect(
          (await restoredDocument(target.path)).profiles.single.name,
          'old-node',
        );
      },
    );

    test(
      'a restore into an absent document set removes what it created',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        expect(
          Directory(documentsDirFromDatabasePath(target.path)).existsSync(),
          isFalse,
        );

        await expectLater(
          restoreBackup(
            env: envFor(target.path),
            bytes: base64Decode(envelope['thr'] as String),
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
            applyUi: (ui) async => throw StateError('ui rejected'),
          ),
          throwsA(
            isA<BackupWriteException>()
                .having(
                  (e) => e.message,
                  'message',
                  contains(
                    'The configuration document did not exist before this restore',
                  ),
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains(
                    'did not exist before this restore; the one it created was removed',
                  ),
                ),
          ),
        );
        // Nothing was there to put back, so the route files the failed restore
        // created are gone — the kernel's hand-over marker included. The
        // profiles document keeps the asymmetry the note spells out.
        final routes = routeDocuments(target.path);
        expect(routes.established, isFalse);
        for (final table in routeDocumentTables) {
          expect(
            File(
              '${documentsDirFromDatabasePath(target.path)}'
              '${Platform.pathSeparator}$table.json',
            ).existsSync(),
            isFalse,
            reason: table,
          );
        }
        expect(await documentStore(target.path).exists(), isTrue);
        expect(
          (await restoredDocument(target.path)).profiles.map((p) => p.name),
          contains('node-a'),
        );
      },
    );

    test(
      'a successful restore leaves the new route documents and no residue',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(target.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(
          source.path,
          global: [
            {'rule_id': 1, 'rule_order': 0, 'name': 'source-global'},
          ],
        );
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        seedRouteDocuments(
          target.path,
          global: [
            {'rule_id': 3, 'rule_order': 0, 'name': 'old-global'},
          ],
        );
        await restoreBackup(
          env: envFor(target.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        final routes = routeDocuments(target.path);
        expect(
          routes.readTable('global_route_rules').single['name'],
          'source-global',
        );
        final names = [
          for (final entry in Directory(
            documentsDirFromDatabasePath(target.path),
          ).listSync())
            entry.uri.pathSegments.last,
        ];
        expect(names.where((name) => name.endsWith('.tmp')), isEmpty);
      },
    );

    test(
      'a profiles-only restore clears the groups route_id in the document',
      () async {
        final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
        addTearDown(source.dispose);
        await seedDocument(
          source.path,
          ProfilesDocument(
            nextProfileId: 2,
            nextGroupId: 2,
            groups: const [
              ConfigurationRow(
                id: 1,
                name: 'Default',
                displayOrder: 1,
                routeId: 42,
              ),
            ],
            profiles: const [
              NodeRow(
                id: 1,
                type: 'ss',
                name: 'n',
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
        await restoreBackup(
          env: envFor(source.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        );
        final doc = await restoredDocument(source.path);
        expect(doc.groups.single.routeId, -1);
      },
    );

    test('a fresh-install profiles backup carries no profiles part and leaves '
        'the target alone (D-03)', () async {
      final source = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
      addTearDown(source.dispose);
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'profiles',
        sqlite: openBackupSqlite(),
      );
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      expect(decoded.parts.profiles, isFalse);
      final target = await RoomFixture.create(openBackupSqlite(), seed: (db) {});
      addTearDown(target.dispose);
      // A profiles-only container with no profiles part holds nothing to
      // restore: the restore refuses before writing anything.
      await expectLater(
        restoreBackup(
          env: envFor(target.path),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'profiles',
          strategy: 'Compatible',
          sqlite: openBackupSqlite(),
        ),
        throwsA(
          isA<BackupWriteException>().having(
            (error) => error.message,
            'message',
            contains('holds nothing'),
          ),
        ),
      );
      // The old "seed a Default group from an empty container" behaviour is
      // exactly the D-03 overwrite: the target stays a fresh install.
      expect(await documentStore(target.path).exists(), isFalse);
    });
  });
}
