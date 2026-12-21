// Restore journal phases (BK-1/BK-2).
// Split from backup_write_test.dart; assertions and helpers are unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show ProfilesDocument, documentsDirFromDatabasePath;
import 'package:flrone/services/backup_store.dart' show thrnDecode, thrnEncode;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';

import 'support/backup_write_support.dart';

void main() {
  group('PH-D BK-1/BK-2 restore journal phases', () {
    Map<String, Object?> routeWith(String suffix) => <String, Object?>{
      'rules': <Object?>[
        <String, Object?>{
          'action': 'route',
          'outbound': 'direct',
          'domain_suffix': <String>[suffix],
        },
      ],
      'final': 'proxy',
    };

    String journalFile(String databasePath) =>
        '${Directory(documentsDirFromDatabasePath(databasePath)).path}'
        '${Platform.pathSeparator}.restore-journal';

    Map<String, dynamic> readJournal(String databasePath) =>
        Map<String, dynamic>.from(
          jsonDecode(File(journalFile(databasePath)).readAsStringSync()) as Map,
        );

    /// A temp database path seeded with the pre-restore catalog and route
    /// document — the state a journal's before-images describe.
    Future<String> journalTarget() async {
      final root = await Directory.systemTemp.createTemp('thrn-journal-');
      addTearDown(() {
        try {
          root.deleteSync(recursive: true);
        } on Object {
          // best-effort cleanup
        }
      });
      final databasePath = '${root.path}/databases/sager_net.db';
      await seedDocument(databasePath, oldCatalogDocument());
      seedRouteDocuments(databasePath, route: routeWith('before-rule'));
      return databasePath;
    }

    Future<RestoreJournalHeal> heal(
      String databasePath, {
      Future<void> Function(ProfilesDocument doc)? applyProfiles,
    }) => RestoreJournal.rollBackIfPending(
      documentsDir: documentsDirFromDatabasePath(databasePath),
      applyProfiles:
          applyProfiles ?? (doc) => documentStore(databasePath).replaceAll(doc),
    );

    // The phase→scope contract: a document is reverted unless the phase proves
    // the interrupted restore never reached it, and a committed restore is not
    // reverted at all.
    const phaseScopes = <(String, bool, bool)>[
      (RestoreJournal.startedPhase, true, false),
      (RestoreJournal.profilesPhase, true, false),
      (RestoreJournal.settingsPhase, true, true),
      (RestoreJournal.routesPhase, true, true),
      (RestoreJournal.uiPhase, false, false),
    ];
    for (final (phase, profilesRolledBack, routesRolledBack) in phaseScopes) {
      test('BK-2: a journal in phase "$phase" reverts profiles='
          '$profilesRolledBack routes=$routesRolledBack', () async {
        final databasePath = await journalTarget();
        RestoreJournal.start(
          documentsDir: documentsDirFromDatabasePath(databasePath),
          profilesBefore: jsonEncode(oldCatalogDocument().toJson()),
          routesBefore: routeDocuments(databasePath).snapshot().contents,
        );
        // The interrupted restore wrote the newer catalog; the kernel then
        // wrote the routes itself, which is why a phase that predates the
        // route write must leave them alone.
        await seedDocument(databasePath, sampleDocument());
        seedRouteDocuments(databasePath, route: routeWith('later-rule'));
        RestoreJournal.advance(
          documentsDirFromDatabasePath(databasePath),
          phase,
        );

        final healed = await heal(databasePath);

        expect(healed.incomplete, isFalse);
        expect(
          (await documentStore(databasePath).readFresh()).profiles.first.name,
          profilesRolledBack ? 'old-node' : 'node-a',
          reason: 'phase "$phase"',
        );
        final route = backupRouteFromRow(
          routeDocuments(databasePath).readTable('route_object').single['json']
              as String,
        );
        expect(
          ((route['rules'] as List).single as Map)['domain_suffix'],
          <String>[routesRolledBack ? 'before-rule' : 'later-rule'],
          reason: 'phase "$phase"',
        );
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
          isFalse,
        );
        if (profilesRolledBack || routesRolledBack) {
          expect(healed.note, contains('previous restore was interrupted'));
        } else {
          expect(
            healed.note,
            isNull,
            reason: 'a finished restore has no heal to report',
          );
        }
      });
    }

    test(
      'BK-1: a failed profile rollback keeps the journal and the retry heals',
      () async {
        final databasePath = await journalTarget();
        RestoreJournal.start(
          documentsDir: documentsDirFromDatabasePath(databasePath),
          profilesBefore: jsonEncode(oldCatalogDocument().toJson()),
          routesBefore: routeDocuments(databasePath).snapshot().contents,
        );
        await seedDocument(databasePath, sampleDocument());
        RestoreJournal.advance(
          documentsDirFromDatabasePath(databasePath),
          RestoreJournal.profilesPhase,
        );

        var attempts = 0;
        final failed = await heal(
          databasePath,
          applyProfiles: (doc) async {
            attempts++;
            throw StateError('the document is locked');
          },
        );

        expect(attempts, 1);
        expect(failed.incomplete, isTrue);
        expect(failed.note, contains('could not be rolled back'));
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
          isTrue,
          reason: 'the before-images are the only copy of the old state',
        );
        expect(
          (await documentStore(databasePath).readFresh()).profiles.first.name,
          'node-a',
          reason: 'the failed rollback left the restored catalog in place',
        );

        // The next restore retries the same before-images and heals.
        final healed = await heal(databasePath);
        expect(healed.incomplete, isFalse);
        expect(
          (await documentStore(databasePath).readFresh()).profiles.single.name,
          'old-node',
        );
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
          isFalse,
        );
      },
    );

    test('BK-1: a failed route rollback keeps the journal too', () async {
      final databasePath = await journalTarget();
      final raw = routeDocuments(databasePath)
          .snapshot()
          .contents['route_object']!;
      // A directory where the document belongs: the rollback write cannot
      // replace it, which is the retryable failure the journal must survive.
      final routePath =
          '${Directory(documentsDirFromDatabasePath(databasePath)).path}'
          '${Platform.pathSeparator}route_object.json';
      File(routePath).deleteSync();
      Directory(routePath).createSync(recursive: true);

      RestoreJournal.start(
        documentsDir: documentsDirFromDatabasePath(databasePath),
        profilesBefore: jsonEncode(sampleDocument().toJson()),
        routesBefore: {'route_object': raw},
      );
      RestoreJournal.advance(
        documentsDirFromDatabasePath(databasePath),
        RestoreJournal.routesPhase,
      );

      final failed = await heal(databasePath);
      expect(failed.incomplete, isTrue);
      expect(failed.note, contains('route documents could not be rolled back'));
      expect(
        RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
        isTrue,
      );

      // The blocker clears: the retry puts the document back and drops the
      // journal.
      Directory(routePath).deleteSync(recursive: true);
      final healed = await heal(databasePath);
      expect(healed.incomplete, isFalse);
      expect(
        RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
        isFalse,
      );
      expect(
        (backupRouteFromRow(
                  routeDocuments(databasePath)
                          .readTable('route_object')
                          .single['json']
                      as String,
                )['rules']
                as List)
            .single,
        isA<Map>().having(
          (rule) => rule['domain_suffix'],
          'domain_suffix',
          <String>['before-rule'],
        ),
      );
    });

    test('BK-1: an unhealed journal makes the next restore refuse instead of '
        'overwriting its before-images', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(source.dispose);
      await seedDocument(source.path, sampleDocument());
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      final bytes = base64Decode(envelope['thr'] as String);

      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(target.dispose);
      await seedDocument(target.path, oldCatalogDocument());
      RestoreJournal.start(
        documentsDir: documentsDirFromDatabasePath(target.path),
        profilesBefore: jsonEncode(oldCatalogDocument().toJson()),
        routesBefore: routeDocuments(target.path).snapshot().contents,
      );
      await seedDocument(target.path, sampleDocument());
      RestoreJournal.advance(
        documentsDirFromDatabasePath(target.path),
        RestoreJournal.profilesPhase,
      );

      Object? failed;
      try {
        await restoreBackup(
          env: envFor(
            target.path,
            applyProfiles: (doc) async =>
                throw StateError('the document is locked'),
          ),
          bytes: bytes,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
      } on Object catch (error) {
        failed = error;
      }

      expect(failed, isA<BackupWriteException>());
      expect('$failed', contains('was not started'));
      expect(
        RestoreJournal.exists(documentsDirFromDatabasePath(target.path)),
        isTrue,
        reason: 'starting would overwrite the only copy of the before-images',
      );
      expect(
        readJournal(target.path)['phase'],
        RestoreJournal.profilesPhase,
        reason: 'the interrupted journal is untouched',
      );
      expect(
        (await documentStore(target.path).readFresh()).profiles.first.name,
        'node-a',
        reason: 'the restore did not start, so the restored catalog stays',
      );
    });

    test(
      'PR-01: a refused restore leaves no staged temp directory behind',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final bytes = base64Decode(envelope['thr'] as String);

        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(target.dispose);
        await seedDocument(target.path, oldCatalogDocument());
        final stagingRoot = Directory.systemTemp.createTempSync(
          'thrn-restore-root-',
        );
        addTearDown(() => stagingRoot.deleteSync(recursive: true));
        // An interrupted restore whose rollback cannot run, so the next restore
        // is refused by the journal gate — after the staged container was
        // written and before any document is touched.
        RestoreJournal.start(
          documentsDir: documentsDirFromDatabasePath(target.path),
          profilesBefore: jsonEncode(oldCatalogDocument().toJson()),
          routesBefore: routeDocuments(target.path).snapshot().contents,
        );
        await seedDocument(target.path, sampleDocument());
        RestoreJournal.advance(
          documentsDirFromDatabasePath(target.path),
          RestoreJournal.profilesPhase,
        );

        Set<String> stagedDirs() => {
          for (final entity in stagingRoot.listSync())
            if (entity is Directory && entity.path.contains('thrn-restore-'))
              entity.path,
        };

        final before = stagedDirs();
        Object? failed;
        try {
          await restoreBackup(
            env: envFor(
              target.path,
              applyProfiles: (doc) async =>
                  throw StateError('the document is locked'),
            ),
            bytes: bytes,
            stagingRoot: stagingRoot,
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
          );
        } on Object catch (error) {
          failed = error;
        }

        expect(failed, isA<BackupWriteException>());
        expect(
          stagedDirs().difference(before),
          isEmpty,
          reason:
              'the refused restore must not leave its staged container (the '
              'backup database) behind: the throw happens before the cleanup '
              'only if the directory was created outside the try',
        );
      },
    );

    test(
      'S-07: a restore consumes a staged container file without buffering it',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final containerBytes = base64Decode(envelope['thr'] as String);

        // The container the WebDAV staging (or the host) hands over is a file,
        // not bytes: the restore streams its database entry into the staging
        // file instead of decoding the whole container into memory.
        final staged = Directory.systemTemp.createTempSync('thrn-staged-');
        addTearDown(() => staged.deleteSync(recursive: true));
        final containerFile = File('${staged.path}/download.thrbackup');
        await containerFile.writeAsBytes(containerBytes, flush: true);

        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(target.dispose);
        await seedDocument(target.path, oldCatalogDocument());

        await restoreBackup(
          env: envFor(target.path),
          containerPath: containerFile.path,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );

        // The same outcome the bytes path produces: the catalog is replaced.
        final doc = await restoredDocument(target.path);
        expect(
          doc.profiles.map((p) => p.name),
          containsAll(['node-a', 'dart-only']),
        );
        expect(doc.groups.map((g) => g.name), containsAll(['Default', 'Sub']));
        // The consumer owns the staged container file; the restore itself only
        // cleans its own staging directory.
        expect(await containerFile.exists(), isTrue);
      },
    );

    test('S-07: a refused containerPath restore cleans its staging file and reports', () async {
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(target.dispose);
      await seedDocument(target.path, oldCatalogDocument());
      final staged = Directory.systemTemp.createTempSync('thrn-staged-');
      addTearDown(() => staged.deleteSync(recursive: true));
      final stagingRoot = Directory.systemTemp.createTempSync(
        'thrn-restore-root-',
      );
      addTearDown(() => stagingRoot.deleteSync(recursive: true));
      // Truncated after the magic: the streamed decode refuses mid-entry.
      final broken = File('${staged.path}/broken.thrbackup');
      await broken.writeAsBytes([0x54, 0x48, 0x52, 0x4E, 1, 0], flush: true);

      Set<String> stagedDirs() => {
        for (final entity in stagingRoot.listSync())
          if (entity is Directory && entity.path.contains('thrn-restore-'))
            entity.path,
      };
      final before = stagedDirs();

      Object? failed;
      try {
        await restoreBackup(
          env: envFor(target.path),
          containerPath: broken.path,
          stagingRoot: stagingRoot,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
      } on Object catch (error) {
        failed = error;
      }
      expect(failed, isA<Exception>());
      // The streamed decode reports the same corruption kinds the in-memory
      // decode does.
      expect('$failed', contains('Damaged backup file'));
      // Nothing was restored, and the restore's own staging is gone.
      final kept = await restoredDocument(target.path);
      expect(kept.profiles.single.name, 'old-node');
      expect(stagedDirs().difference(before), isEmpty);
    });

    test('S-07: restoreBackup requires exactly one container source', () async {
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(target.dispose);
      await expectLater(
        restoreBackup(
          env: envFor(target.path),
          scope: 'profiles',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        ),
        throwsArgumentError,
      );
    });

    test(
      'BK-2: a settings-only restore journal keeps the live route document',
      () async {
        final databasePath = await journalTarget();
        // A container that carries settings only: the restore plans no
        // profile and no route write, so the journal must not carry
        // before-images for them.
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(
            source.path,
            sink: BackupSink(settings: {'appTheme': 'dark'}),
          ),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
        final settingsOnly = thrnEncode(
          {
            ...decoded.meta,
            'parts': <String, Object?>{
              'icons': false,
              'otp': false,
              'profiles': false,
              'routes': false,
              'settings': true,
            },
          },
          {'database': decoded.database!},
        );

        // The UI write fails after settings/markers committed, which leaves
        // the journal on disk for the next restore to heal.
        Object? failed;
        try {
          await restoreBackup(
            env: envFor(databasePath),
            bytes: settingsOnly,
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
            applyUi: (_) async => throw StateError('ui write failed'),
          );
        } on Object catch (error) {
          failed = error;
        }
        expect(failed, isA<BackupWriteException>());
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
          isTrue,
        );

        // The next restore heals the journal. The route document was never
        // written by the settings-only restore, so the kernel's rows survive.
        final healed = await heal(databasePath);
        expect(healed.incomplete, isFalse);
        expect(
          (backupRouteFromRow(
                    routeDocuments(databasePath)
                            .readTable('route_object')
                            .single['json']
                        as String,
                  )['rules']
                  as List)
              .single,
          isA<Map>().having(
            (rule) => rule['domain_suffix'],
            'domain_suffix',
            <String>['before-rule'],
          ),
        );
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(databasePath)),
          isFalse,
        );
      },
    );
  });
}
