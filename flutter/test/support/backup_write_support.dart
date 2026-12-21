// Shared fixtures/helpers for the backup-write suites.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart'
    show ProfilesDocument, documentsDirFromDatabasePath;
import 'package:flrone/data/sqlite.dart' show Sqlite, SqliteDatabase;
import 'package:flrone/services/backup_store.dart' show thrnDecode, thrnEncode;
import 'package:flrone/services/backup_write.dart';
import 'package:flrone/services/room_snapshot_host.dart' show RoomSnapshotHost;
import 'package:flrone/services/route_documents.dart';

import 'package:flutter_test/flutter_test.dart';

import 'backup_fixture.dart';

Sqlite? _sqlite;
String? get _hostPath => Platform.environment['BACKUP_TEST_SQLITE'];

Sqlite openBackupSqlite() {
  final cached = _sqlite;
  if (cached != null) return cached;
  final path = _hostPath;
  final sqlite = path == null ? Sqlite.open() : Sqlite.openPath(path);
  if (sqlite == null) {
    throw StateError(
      'No sqlite3 available for the backup write tests. For a host without '
      'libsqlite3.so, set BACKUP_TEST_SQLITE to a sqlite3.dll path.',
    );
  }
  return _sqlite = sqlite;
}

String? scalar(RoomFixture f, String sql, [List<Object?> params = const []]) {
  final db = f.open(readOnly: true);
  try {
    final rows = db.query(sql, params);
    if (rows.isEmpty) return null;
    return '${rows.first.values.first}';
  } finally {
    db.close();
  }
}

List<Object?> column(RoomFixture f, String sql) {
  final db = f.open(readOnly: true);
  try {
    return db.query(sql).map((row) => row.values.first).toList();
  } finally {
    db.close();
  }
}

/// Writes the profiles document the production reader would see on disk.
///
/// The write is one atomic temp+rename; Windows can transiently lock a fresh
/// temp file (Defender/indexer) and fail the rename, so the fixture retries
/// with a fresh temp before giving up — a test flake here would otherwise look
/// like a backup-restore regression.
Future<void> seedDocument(String databasePath, ProfilesDocument doc) async {
  final store = documentStore(databasePath);
  for (var attempt = 0; ; attempt++) {
    try {
      await store.replaceAll(doc);
      return;
    } on Object {
      if (attempt >= 2) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

/// The kernel's native route document a previous (live) session left behind.
void seedRouteDocuments(
  String databasePath, {
  Map<String, Object?> route = const <String, Object?>{
    'rules': <Object?>[
      <String, Object?>{
        'action': 'route',
        'outbound': 'direct',
        'domain_suffix': <String>['kernel.test'],
      },
    ],
    'final': 'proxy',
  },
}) {
  RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath))).restore(
    routeObject: <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route), 'revision': 0},
    ],
  );
}

RouteDocuments routeDocuments(String databasePath) =>
    RouteDocuments(Directory(documentsDirFromDatabasePath(databasePath)));

/// The native route object the backup row carries: the row's `json` is a v2
/// library, so pick the selected profile (the first one when the settings
/// document names no current id).
Map<String, Object?> backupRouteFromRow(String json) {
  final decoded = jsonDecode(json) as Map<String, Object?>;
  final profiles = decoded['profiles'];
  if (profiles is List && profiles.isNotEmpty) {
    final current = decoded['current_route_id'];
    for (final entry in profiles) {
      if (entry is! Map) continue;
      if (current is num && entry['id'] is num) {
        if ((entry['id'] as num).toInt() != current.toInt()) continue;
      } else if (entry != profiles.first) {
        continue;
      }
      final route = entry['route'];
      if (route is Map) return Map<String, Object?>.from(route);
    }
    final first = profiles.first;
    if (first is Map) {
      final route = first['route'];
      if (route is Map) return Map<String, Object?>.from(route);
    }
  }
  // A legacy v1 envelope still carries a bare route.
  final route = decoded['route'];
  return route is Map ? Map<String, Object?>.from(route) : <String, Object?>{};
}

/// The container's embedded database as a queryable file.
Future<SqliteDatabase> writeContainerBytes(List<int> bytes) async {
  final dir = await Directory.systemTemp.createTemp('thrn-inspect-');
  addTearDown(() => dir.deleteSync(recursive: true));
  final path = '${dir.path}/snapshot.db';
  File(path).writeAsBytesSync(bytes);
  return openBackupSqlite().openDatabase(path, readOnly: true)!;
}

/// Re-encodes an envelope with the native route table dropped (a container
/// from before the route object was backed up).
Future<List<int>> withoutRouteObject(Map<String, Object?> envelope) async {
  final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
  final dir = await Directory.systemTemp.createTemp('thrn-old-');
  final path = '${dir.path}/snapshot.db';
  File(path).writeAsBytesSync(decoded.database!);
  final db = openBackupSqlite().openDatabase(path, readOnly: false)!;
  db.execute('DROP TABLE route_object');
  db.close();
  final bytes = File(path).readAsBytesSync();
  dir.deleteSync(recursive: true);
  return thrnEncode(decoded.meta, {'database': bytes});
}

/// Re-encodes an envelope with the settings table blank (a container that
/// carries no settings block).
Future<List<int>> withoutSettings(Map<String, Object?> envelope) async {
  final decoded = thrnDecode(base64Decode(envelope['thr'] as String));
  final dir = await Directory.systemTemp.createTemp('thrn-blank-');
  final path = '${dir.path}/snapshot.db';
  File(path).writeAsBytesSync(decoded.database!);
  final db = openBackupSqlite().openDatabase(path, readOnly: false)!;
  db.execute('DELETE FROM settings');
  db.close();
  final bytes = File(path).readAsBytesSync();
  dir.deleteSync(recursive: true);
  return thrnEncode(decoded.meta, {'database': bytes});
}

BackupEnvironment hostEnv(
  String path,
  RoomSnapshotHost host, {
  void Function(ProfilesDocument doc)? onRestored,
}) => BackupEnvironment(
  documentsDir: documentsDirFromDatabasePath(path),
  appVersion: 'test',
  deviceId: 'test-device',
  deviceName: 'Test',
  defaultGroupName: 'Default',
  preferences: const <String, Object?>{'theme': 'system'},
  profileDocument: () async {
    final store = documentStore(path);
    return await store.exists() ? await store.readFresh() : null;
  },
  applyRestoredProfiles: (doc) async {
    await documentStore(path).replaceAll(doc);
    onRestored?.call(doc);
  },
  settingsSnapshot: () => host.settingsSnapshot(),
  markersSnapshot: () => host.markersSnapshot(),
  restoreSettings: (request) => host.restoreSettings(
    settings: request.settings,
    fromAndroid: request.fromAndroid,
    restoredProfiles: request.restoredProfiles,
    groupIds: request.groupIds,
    profileIds: request.profileIds,
  ),
  restoreMarkers: (rows) => host.restoreMarkers(rows),
);
