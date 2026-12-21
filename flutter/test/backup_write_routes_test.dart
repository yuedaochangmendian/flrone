// Host-backed backup path: the native route document (t25).
//
// The backup carries one `route_object` table (id/json/revision). A restore
// replaces the live `<documents>/route_object.json` whole-set, bumps the
// revision, rolls back on a later failure, and never reads or migrates the
// retired `global_route_rules` table.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show documentsDirFromDatabasePath;
import 'package:flrone/services/backup_store.dart' show thrnDecode;
import 'package:flrone/services/backup_write.dart';
import 'package:flrone/services/route_documents.dart';
import 'package:flrone/data/sqlite.dart' show Sqlite;
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';
import 'support/backup_write_support.dart';

Map<String, Object?> route([String suffix = 'source.test']) =>
    <String, Object?>{
      'rules': <Object?>[
        <String, Object?>{
          'action': 'route',
          'outbound': 'direct',
          'domain_suffix': <String>[suffix],
        },
      ],
      'final': 'proxy',
    };

void writeRoute(String path, Map<String, Object?> value, {int revision = 0}) {
  routeDocuments(path)
      .writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': jsonEncode(value)},
      ], revision: revision);
}

Map<String, Object?> readRoute(String path) {
  final rows = routeDocuments(path).readTable(routeObjectDocumentTable);
  expect(rows, hasLength(1), reason: 'one native route document row');
  return backupRouteFromRow(rows.single['json'] as String);
}

void main() {
  group('host-backed path: the native route document', () {
    // On a stock Android device `Sqlite.open()` answers null: the app may only
    // dlopen public.libraries.txt entries and AOSP has no libsqlite3.so. These
    // tests pass a mock RoomSnapshotHost and NO `sqlite` so create/restore take
    // the host branch; the mock emulates the Kotlin document ops and container
    // transport over real SQL.
    setUp(() => resolveBackupSqlite = () => null);
    tearDown(() => resolveBackupSqlite = Sqlite.open);

    test('the route table is pinned to the desktop DDL', () async {
      final sqlite = openBackupSqlite();
      final dir = await Directory.systemTemp.createTemp('desktop-ddl-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final db = sqlite.openDatabase('${dir.path}/desk.db', readOnly: false)!;
      addTearDown(db.close);
      for (final sql in backupDesktopDdl) {
        db.execute(sql);
      }
      for (final table in const ['profiles', 'groups', 'route_object']) {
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

    test('the route document backs up and restores whole-set', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(source.dispose);
      await seedDocument(source.path, sampleDocument());
      writeRoute(source.path, route());

      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      final embedded = await writeContainerBytes(decoded.database!);
      addTearDown(embedded.close);
      final rows = embedded.query('SELECT json, revision FROM route_object');
      expect(rows, hasLength(1));
      expect(
        backupRouteFromRow(rows.single['json'] as String)['final'],
        'proxy',
      );

      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: (db) {},
      );
      addTearDown(target.dispose);
      writeRoute(target.path, route('stale.test'), revision: 4);
      await restoreBackup(
        env: envFor(target.path),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      final restored = readRoute(target.path);
      expect(
        ((restored['rules'] as List).single as Map)['domain_suffix'],
        <String>['source.test'],
      );
      expect(
        routeDocuments(target.path).readRevision(routeObjectDocumentTable),
        greaterThan(4),
        reason: 'a restore bumps the revision so an old editor save is refused',
      );
    });

    test(
      'a container without the route table leaves the live document alone',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        writeRoute(source.path, route('source.test'));
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: (db) {},
        );
        addTearDown(target.dispose);
        writeRoute(target.path, route('kept.test'), revision: 2);
        await restoreBackup(
          env: envFor(target.path),
          bytes: await withoutRouteObject(envelope),
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        expect(
          ((readRoute(target.path)['rules'] as List).single
              as Map)['domain_suffix'],
          <String>['kept.test'],
        );
        expect(
          routeDocuments(target.path).readRevision(routeObjectDocumentTable),
          2,
          reason: 'null is "do not replace", not "no rules"',
        );
      },
    );

    test('a profiles-only restore keeps the target route document', () async {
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
      writeRoute(source.path, route('source.test'));
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      await seedDocument(target.path, oldCatalogDocument());
      writeRoute(target.path, route('kept.test'));
      await restoreBackup(
        env: envFor(target.path),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'profiles',
        strategy: 'Compatible',
        sqlite: openBackupSqlite(),
      );
      expect(
        (await restoredDocument(target.path)).profiles.map((p) => p.name),
        contains('node-a'),
      );
      expect(
        ((readRoute(target.path)['rules'] as List).single
            as Map)['domain_suffix'],
        <String>['kept.test'],
      );
    });

    test(
      'a later UI failure restores profiles and the route document',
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
        writeRoute(source.path, route('source.test'));
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );

        await seedDocument(target.path, oldCatalogDocument());
        writeRoute(target.path, route('old.test'), revision: 7);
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
                  contains('The previous route document was restored.'),
                )
                .having(
                  (e) => e.message,
                  'message',
                  contains('The previous configuration document was restored.'),
                ),
          ),
        );
        expect(
          ((readRoute(target.path)['rules'] as List).single
              as Map)['domain_suffix'],
          <String>['old.test'],
        );
        expect(
          routeDocuments(target.path).readRevision(routeObjectDocumentTable),
          7,
          reason: 'the rollback puts the exact previous bytes back',
        );
      },
    );

    test('a pre-t25 container (global_route_rules only) is never migrated', () async {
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
      writeRoute(source.path, route('source.test'));
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      await seedDocument(target.path, oldCatalogDocument());
      final legacy =
          File(
            '${documentsDirFromDatabasePath(target.path)}'
            '${Platform.pathSeparator}global_route_rules.json',
          )..writeAsStringSync(
            jsonEncode(<String, Object?>{
              'version': 2,
              'name': 'global_route_rules',
              'rows': <Object?>[
                <String, Object?>{'rule_id': 1, 'name': 'legacy'},
              ],
              'revision': 5,
            }),
          );
      await restoreBackup(
        env: envFor(target.path),
        bytes: await withoutRouteObject(envelope),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      // No route table was carried and nothing migrated: the live route
      // document stays absent, and the retired file is left exactly as it was.
      expect(routeDocuments(target.path).established, isFalse);
      expect(legacy.existsSync(), isTrue);
      expect((jsonDecode(legacy.readAsStringSync()) as Map)['revision'], 5);
    });

    test('a successful restore leaves no temp residue', () async {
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
      writeRoute(source.path, route('source.test'));
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      await seedDocument(target.path, oldCatalogDocument());
      writeRoute(target.path, route('old.test'));
      await restoreBackup(
        env: envFor(target.path),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      expect(
        ((readRoute(target.path)['rules'] as List).single
            as Map)['domain_suffix'],
        <String>['source.test'],
      );
      final names = [
        for (final entry in Directory(
          documentsDirFromDatabasePath(target.path),
        ).listSync())
          entry.uri.pathSegments.last,
      ];
      expect(names.where((name) => name.endsWith('.tmp')), isEmpty);
      expect(
        File(
          '${documentsDirFromDatabasePath(target.path)}'
          '${Platform.pathSeparator}route_object.json',
        ).existsSync(),
        isTrue,
      );
    });
  });
}
