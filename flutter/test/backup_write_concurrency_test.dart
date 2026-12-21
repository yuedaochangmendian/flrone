// Two backup writes at once (WS-P2-10 follow-up).
//
// A restore spans several documents and one shared journal; a second restore
// that starts while the first is in flight heals the first's journal (the
// `rollBackIfPending` gate cannot tell "in flight" from "crashed") and then
// the first one's failure path rolls the documents back to an image taken
// before the second, committed restore. The user sees "Restore complete" for
// the second restore and then loses it.
//
// The two entry points that can overlap in production are the backup page
// (`restorePayload`) and a `.thrbackup` shared into the app (`app.dart` ->
// `restoreBackupFile`); the page's own `_locked` flag guards only the page.

import 'dart:async';
import 'dart:convert';

import 'package:flrone/data/configuration_store.dart'
    show ConfigurationRow, NodeRow, ProfilesDocument;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';
import 'support/backup_write_support.dart';

void main() {
  group('backup writes are serialised', () {
    ProfilesDocument catalog(String name) => ProfilesDocument(
      nextProfileId: 2,
      nextGroupId: 2,
      groups: [ConfigurationRow(id: 1, name: '$name-Group', displayOrder: 1)],
      profiles: [
        NodeRow(
          id: 1,
          type: 'socks',
          name: '$name-node',
          gid: 1,
          outboundJson: '{}',
        ),
      ],
    );

    Future<List<int>> containerFor(String name) async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(source.dispose);
      await seedDocument(source.path, catalog(name));
      seedRouteDocuments(
        source.path,
        route: <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{
              'action': 'route',
              'outbound': 'direct',
              'domain_suffix': <String>['$name-rule'],
            },
          ],
          'final': 'proxy',
        },
      );
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      return base64Decode(envelope['thr'] as String);
    }

    test(
      'a restore that fails cannot roll a later committed restore back',
      () async {
        final bytesA = await containerFor('A');
        final bytesB = await containerFor('B');

        final target = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(target.dispose);
        await seedDocument(target.path, oldCatalogDocument());
        seedRouteDocuments(
          target.path,
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{
                'action': 'route',
                'outbound': 'direct',
                'domain_suffix': <String>['before-rule'],
              },
            ],
            'final': 'proxy',
          },
        );

        // Restore A parks inside its route write: the journal is on disk in
        // phase `settings`, and every document it planned to write is upstream.
        final reachedRouteWrite = Completer<void>();
        final releaseA = Completer<void>();
        final futureA = restoreBackup(
          env: envFor(
            target.path,
            restoreRouteObject: (rows) async {
              if (!reachedRouteWrite.isCompleted) reachedRouteWrite.complete();
              await releaseA.future;
              throw StateError('the route write failed');
            },
          ),
          bytes: bytesA,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        await reachedRouteWrite.future;

        // Restore B is started while A is still running.
        var bFinished = false;
        final futureB = restoreBackup(
          env: envFor(target.path),
          bytes: bytesB,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        unawaited(
          futureB.then(
            (_) {
              bFinished = true;
            },
            onError: (Object _) {
              bFinished = true;
            },
          ),
        );
        for (var i = 0; i < 50 && !bFinished; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }

        releaseA.complete();
        await expectLater(futureA, throwsA(isA<BackupWriteException>()));
        await futureB;

        // B committed after A's failure, so B's catalog and routes are the ones
        // on disk. Before the writes were serialised, B committed first and A's
        // rollback then put the pre-restore documents back.
        final doc = await restoredDocument(target.path);
        expect(doc.profiles.single.name, 'B-node');
        expect(doc.groups.single.name, 'B-Group');
        final route = backupRouteFromRow(
          routeDocuments(target.path).readTable('route_object').single['json']
              as String,
        );
        expect(
          ((route['rules'] as List).single as Map)['domain_suffix'],
          <String>['B-rule'],
        );
        expect(RestoreJournal.exists(target.path), isFalse);
      },
    );
  });
}
