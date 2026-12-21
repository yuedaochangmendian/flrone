// Backup restore consistency (WS-P2-10).
// Split from backup_write_test.dart; assertions and helpers are unchanged.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show documentsDirFromDatabasePath;
import 'package:flrone/services/backup_store.dart' show thrnDecode, thrnEncode;
import 'package:flrone/services/backup_write.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/backup_fixture.dart';

import 'support/backup_write_support.dart';

void main() {
  group('PH-B WS-P2-10 backup restore consistency', () {
    test('S-02/D-05: a hostile container cannot restore device-local UI keys '
        'or sensitive settings', () async {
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

      final sourceSink = BackupSink(
        settings: const <String, String>{
          'remote_dns': 'https://dns.test/query',
          'appTheme': 'dark',
          'allowLan': 'true',
          'inboundAuth': 'true',
          'serviceMode': 'vpn',
          'core_box_api_secret': 'planted',
        },
      );
      await seedDocument(source.path, sampleDocument());
      final envelope = await createBackup(
        env: envFor(source.path, sink: sourceSink),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );

      // A hostile/old-build container whose flrone_ui carries the account
      // and runtime records an export would have stripped.
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      final meta = Map<String, Object?>.from(decoded.meta);
      meta['flrone_ui'] = <String, Object?>{
        'preferences': <String, Object?>{
          'theme': 'dark',
          'webdavAccount': 'enc:v1:hostile',
          'kernel_applied_options': 'planted-core-config',
        },
        'settings': <String, Object?>{},
      };
      final hostileBytes = thrnEncode(meta, {'database': decoded.database!});

      final targetSink = _RecordingSink(
        settings: const <String, String>{
          'remote_dns': 'local-dns',
          'allowLan': 'false',
          'inboundAuth': 'false',
          'serviceMode': 'proxy',
          'core_box_api_secret': 'local-secret',
        },
      );
      Map<String, Object?>? appliedUi;
      final result = await restoreBackup(
        env: envFor(target.path, sink: targetSink),
        bytes: hostileBytes,
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
        applyUi: (ui) async => appliedUi = ui,
      );

      // The account and runtime records never reach the UI writer; the
      // legitimate user preference still does.
      final preferences = appliedUi!['preferences'] as Map;
      expect(preferences.containsKey('webdavAccount'), isFalse);
      expect(preferences.containsKey('kernel_applied_options'), isFalse);
      expect(preferences['theme'], 'dark');

      // The security-sensitive settings are dropped and reported; this
      // device keeps its own values.
      final restored = targetSink.lastRestore!.settings!;
      for (final key in const [
        'allowLan',
        'inboundAuth',
        'serviceMode',
        'core_box_api_secret',
      ]) {
        expect(restored.containsKey(key), isFalse, reason: key);
      }
      expect(targetSink.settings['allowLan'], 'false');
      expect(targetSink.settings['core_box_api_secret'], 'local-secret');
      expect(targetSink.settings['appTheme'], 'dark');
      expect(
        result.warnings.join(' '),
        contains('security-sensitive settings'),
      );
      expect(result.warnings.join(' '), contains('allowLan'));
    });

    test(
      'D-02: a no-bus null reply falls back to the direct route write',
      () async {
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
        seedRouteDocuments(
          source.path,
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{
                'action': 'route',
                'outbound': 'direct',
                'domain_suffix': <String>['from-source'],
              },
            ],
            'final': 'proxy',
          },
        );
        seedRouteDocuments(
          target.path,
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{
                'action': 'route',
                'outbound': 'direct',
                'domain_suffix': <String>['stale-target'],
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

        // The production closure answers null when the kernel bus is down. The
        // old restore swallowed that null and reported "Restore complete" with
        // the route document untouched.
        final result = await restoreBackup(
          env: envFor(target.path, restoreRouteObject: (_) async => null),
          bytes: base64Decode(envelope['thr'] as String),
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );

        expect(
          result.warnings.join(' '),
          contains('kernel action bus was unavailable'),
        );
        final route = backupRouteFromRow(
          routeDocuments(target.path).readTable('route_object').single['json']
              as String,
        );
        expect(
          ((route['rules'] as List).single as Map)['domain_suffix'],
          <String>['from-source'],
        );
      },
    );

    test('D-03: a fresh-install export does not claim a profiles part and '
        'cannot wipe the target', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(source.dispose);
      // No profiles.json on the source: profileDocument answers null.
      final envelope = await createBackup(
        env: envFor(source.path),
        scope: 'all',
        sqlite: openBackupSqlite(),
      );
      final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
      expect(decoded.parts.profiles, isFalse);

      // Restoring it must leave a populated target catalog untouched.
      final target = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(target.dispose);
      await seedDocument(target.path, sampleDocument());
      await restoreBackup(
        env: envFor(target.path),
        bytes: base64Decode(envelope['thr'] as String),
        scope: 'all',
        strategy: 'Override',
        sqlite: openBackupSqlite(),
      );
      final doc = await documentStore(target.path).readFresh();
      expect(doc.groups.map((g) => g.name), [
        'Default',
        'Sub',
      ], reason: 'the fresh-install container carries no profiles part');
      expect(doc.profiles, hasLength(3));
    });

    test('D-03: an unreadable profiles document fails the export', () async {
      final source = await RoomFixture.create(
        openBackupSqlite(),
        seed: seedRoom,
      );
      addTearDown(source.dispose);
      await seedDocument(source.path, sampleDocument());
      // The document exists but cannot be parsed: the old export turned this
      // into an empty-catalog container with parts.profiles=true.
      final documents = Directory(documentsDirFromDatabasePath(source.path))
        ..createSync(recursive: true);
      File('${documents.path}${Platform.pathSeparator}profiles.json')
          .writeAsStringSync('{ broken', flush: true);

      await expectLater(
        createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        ),
        throwsA(isA<Object>()),
      );
    });

    test(
      'D-03: a settings scope without a settings source fails the export',
      () async {
        final source = await RoomFixture.create(
          openBackupSqlite(),
          seed: seedRoom,
        );
        addTearDown(source.dispose);
        await seedDocument(source.path, sampleDocument());
        final env = BackupEnvironment(
          documentsDir: documentsDirFromDatabasePath(source.path),
          appVersion: 'test',
          deviceId: 'test-device',
          deviceName: 'Test',
          defaultGroupName: 'Default',
          preferences: const <String, Object?>{'theme': 'system'},
          // No settingsSnapshot: the environment has no settings document.
        );

        await expectLater(
          createBackup(env: env, scope: 'all', sqlite: openBackupSqlite()),
          throwsA(isA<BackupWriteException>()),
        );
      },
    );

    test(
      'D-08: an interrupted restore leaves a journal the next restore heals',
      () async {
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
        await seedDocument(target.path, oldCatalogDocument());
        await seedDocument(source.path, sampleDocument());
        seedRouteDocuments(source.path);
        final envelope = await createBackup(
          env: envFor(source.path),
          scope: 'all',
          sqlite: openBackupSqlite(),
        );
        final bytes = base64Decode(envelope['thr'] as String);

        restoreRouteObjectOverride = (path, routeObject) async {
          throw StateError('the kernel died mid-restore');
        };
        addTearDown(() => restoreRouteObjectOverride = null);
        Object? failed;
        try {
          await restoreBackup(
            env: envFor(target.path),
            bytes: bytes,
            scope: 'all',
            strategy: 'Override',
            sqlite: openBackupSqlite(),
          );
        } on Object catch (error) {
          failed = error;
        }
        expect(failed, isA<BackupWriteException>());
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(target.path)),
          isTrue,
        );
        // The synchronous rollback already put the old catalog back.
        final rolledBack = await documentStore(target.path).readFresh();
        expect(rolledBack.profiles.single.name, contains('old'));

        // The next restore heals the leftover journal and applies normally.
        restoreRouteObjectOverride = null;
        final result = await restoreBackup(
          env: envFor(target.path),
          bytes: bytes,
          scope: 'all',
          strategy: 'Override',
          sqlite: openBackupSqlite(),
        );
        expect(
          result.warnings.join(' '),
          contains('previous restore was interrupted'),
        );
        expect(
          RestoreJournal.exists(documentsDirFromDatabasePath(target.path)),
          isFalse,
        );
        final doc = await documentStore(target.path).readFresh();
        expect(doc.groups.map((g) => g.name), ['Default', 'Sub']);
      },
    );
  });
}

/// A sink that records the settings restore request, so a test can assert the
/// keys the host merge actually received.
class _RecordingSink extends BackupSink {
  _RecordingSink({required Map<String, String> settings})
    : super(settings: settings);

  SettingsRestore? lastRestore;

  @override
  List<String> restoreSettings(SettingsRestore request) {
    lastRestore = request;
    return super.restoreSettings(request);
  }
}
