// Dart-side backup write path (ADR 0005 phase 4; ADR 0006 stage C2c2a moved it
// off live Room).
//
// P10 moved the THRN byte codec (`backup_store.dart`) and the WebDAV transport
// (`backup_webdav.dart`) to Dart; this file replaced the two native writers that
// remained. Since C2c2a it is a documents-only pipeline:
//
//  * export builds the container's SQL tables from the live documents —
//    `profiles.json` (profiles/groups), the kernel's `global_route_rules.json`
//    (the one route table), and the host's `settings.json`/`markers.json`
//    snapshots; legacy per-profile route containers are no longer read — a
//    container with only the old per-profile tables and no global table simply
//    carries no routes;
//  * restore stages the container's database into its own temp file (S-07:
//    streamed entry by entry from the container file, never buffered whole)
//    and writes the documents back: the Dart profiles document, the route
//    documents, the host's settings/markers documents. Nothing is read from or
//    written to Room.
//
// The SQL, column order and merge rules remain a literal port of
// `app/src/main/java/io/nekohasekai/sagernet/database/backup/`
// (`BackupExport.kt`, `BackupRestore.kt`, `DesktopSchema.kt`), which in turn
// mirror the Throne desktop's R10 §8.7/§8.8. When changing any of it, change the
// Kotlin source too (until it is deleted) and keep the two in step.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../data/sqlite.dart' show Sqlite, SqliteDatabase, SqlRow;
import 'room_snapshot_host.dart'
    show HostDocumentsSnapshot, HostSqlHandle, RoomSnapshotHost;
import '../data/configuration_store.dart'
    show
        ConfigurationRow,
        NodeRow,
        ProfilesDocument,
        documentsDirFromDatabasePath;
import 'route_documents.dart';
import 'backup_store.dart'
    show
        ThrnContainer,
        ThrnParts,
        thrnAndroidMeta,
        thrnDecode,
        thrnDecodeFromFile,
        thrnEncode,
        thrnPartsFromMeta,
        thrnTextDate;

part 'backup_write/create.dart';
part 'backup_write/restore.dart';
part 'backup_write/staging.dart';
part 'backup_write/routes.dart';
part 'backup_write/journal.dart';

// ---------------------------------------------------------------------------
// Serialising backup writes

/// The tail of the process-wide backup-write queue.
///
/// A restore spans profiles, routes, settings, markers and the UI documents and
/// keeps ONE journal file; an export reads several live documents in sequence.
/// Two of them must not interleave: the second restore's [RestoreJournal] heal
/// cannot tell "in flight" from "crashed", so it would revert the first
/// restore's writes while that restore is still running, and the first
/// restore's failure path would then put back before-images taken before the
/// second, committed restore — the user sees "Restore complete" and loses it.
///
/// The page's own `_locked` flag guards only the page: a `.thrbackup` shared
/// into the app reaches `restoreBackup` through `restoreBackupFile`. The
/// serialisation therefore lives here, next to the journal it protects.
Future<void>? _backupWriteTail;

/// Waits for the previous backup write, then takes the queue slot. The gate
/// never completes with an error, so a failed write cannot break the chain.
Future<Completer<void>> _beginBackupWrite() async {
  final previous = _backupWriteTail;
  final gate = Completer<void>();
  _backupWriteTail = gate.future;
  if (previous != null) await previous;
  return gate;
}

/// Releases the slot taken by [_beginBackupWrite].
void _endBackupWrite(Completer<void>? gate) {
  if (gate == null) return;
  if (!gate.isCompleted) gate.complete();
  if (identical(_backupWriteTail, gate.future)) _backupWriteTail = null;
}

/// Resolves this process's SQLite library. Production is [Sqlite.open].
///
/// Tests override it with `() => null` to simulate a stock Android device,
/// where the app cannot dlopen the platform library (`libsqlite3.so` is absent
/// from AOSP, `libsqlite.so` is not in public.libraries.txt) and the host path
/// must take over. Choosing the backend by "does this host have a loadable
/// library" rather than "which platform is this" is what keeps the desktop/CI
/// ffi path and the device host path testable on one machine.
Sqlite? Function() resolveBackupSqlite = Sqlite.open;

/// Test seam for the route-document replace. Production always null: the
/// isolate-backed [RouteDocuments.restore] runs. A test can inject a throwing
/// function to fail the route write after settings/markers were applied and
/// assert that every section rolls back.
Future<void> Function(
  String databasePath,
  List<Map<String, Object?>> globalRules,
)?
restoreRouteDocumentsOverride;

// ---------------------------------------------------------------------------
// Envelope / environment

/// Room's `settings` device-local keys (SettingsRegistry.DEVICE_LOCAL_KEYS):
/// never exported, never overwritten by a restore.
///
/// The same set also filters the UI preferences document ([backupUiDocument],
/// [BackupEnvironment.uiPayload]): a key that describes *this* install's state
/// is not user data, so it belongs in neither direction of a backup.
///
/// Three siblings have to agree here, and
/// `tools/diagnostics/settings_key_lists_contract.py` is the gate: this set, the
/// Kotlin authority `SettingsRegistry.DEVICE_LOCAL_KEYS` and the restore merge's
/// `FlroneRoomSnapshot.DEVICE_LOCAL_SETTINGS`. This copy is the authority set
/// plus the four keys below that are preference-document values rather than
/// settings rows — the gate pins exactly that difference instead of trusting
/// comments (D-06: the retired `room_snapshot_audit.py` used to, and the three
/// lists had already drifted).
const Set<String> backupDeviceLocalKeys = <String>{
  'webdavServer', 'webdavUsername', 'webdavPassword', 'webdavPath',
  'deviceId', 'deviceName', 'batteryPromptShown', 'hwidFallback',
  'resumeAfterUpdate', 'updateSkippedVersionCode', 'wifiPermissionAsked',
  'serviceError', 'serviceErrorDns', 'serviceErrorGeo', 'serviceErrorRuleSets',
  'startWithoutRuleSets', 'runningProfiles', 'runningRoute',
  'core_box_api_port',
  // Launch bookkeeping (`BootGuard.preferenceKey`), not user data: a backup
  // restored on another install would otherwise hand it a marker that says the
  // previous launch died. The freshness window neutralises a stale marker, but
  // a first launch should never have to rely on that.
  'bootGuardRecord',
  // S-02/D-05: the WebDAV account is Keystore-sealed per device — its ciphertext
  // from another install is undecryptable here, and a restore must never
  // overwrite this device's account. Dart is the only writer; this entry closes
  // the restore direction the Kotlin export-side filter could not cover.
  'webdavAccount',
  // Runtime records of the last applied config (AppliedConfigStore): the
  // fingerprint never survives a mtime/length check anyway and the options
  // embed the whole coreConfig (node credentials, API secret). Neither is user
  // data, so neither travels in either direction of a backup.
  'kernel_applied_fingerprint', 'kernel_applied_options',
};

/// S-02: settings a restore refuses to take from a container. A malicious or
/// foreign `.thrbackup` could otherwise flip the LAN/inbound exposure, swap the
/// service mode or plant a known `core_box_api_secret` while the confirmation
/// dialog only talked about profiles. The restore drops these keys and reports
/// them, so this device keeps its own values.
const Set<String> backupSensitiveSettingKeys = <String>{
  'allowLan',
  'inboundAuth',
  'serviceMode',
  'core_box_api_secret',
};

/// Android-only keys of the same table (SettingsRegistry.ANDROID_KEYS): a
/// desktop backup keeps this device's values for these; an Android backup
/// replaces them. The restore's merge runs on the host
/// (`FlroneRoomSnapshot.restoreSettings`, stage C2c2a); this copy is the Dart half
/// of the three-way contract `tools/diagnostics/settings_key_lists_contract.py`
/// checks (D-06: its predecessor `room_snapshot_audit.py` was retired with Room,
/// and the lists had already drifted).
const Set<String> backupAndroidKeys = <String>{
  'serviceMode',
  'proxyApps',
  'bypassMode',
  'individual',
  'appendHttpProxy',
  'httpProxyBypass',
  'meteredNetwork',
  'vpnAllowBypass',
  'wakeResetConnections',
  'networkChangeResetConnections',
  'showDirectSpeed',
  'showProxySpeed',
  'showGroupInNotification',
  'notificationActions',
  'notificationTitlePrefix',
  'notificationTitleTemplate',
  'notificationContentTemplate',
  'showTrafficTotal',
  'useSystemTheme',
  'appTheme',
  'nightTheme',
  'amoledTheme',
  'appLanguage',
  'groupLayoutMode',
  'compactProfileRows',
  'compactGroupCards',
  'hideFromRecentApps',
  'logBufSize',
  'logFontSize',
  'appTLSVersion',
  'webdavServer',
  'webdavUsername',
  'webdavPassword',
  'webdavPath',
  'deviceId',
  'deviceName',
  'profileCurrent',
  'runningProfiles',
  'runningRoute',
  'profileId',
  'previewHintDismissedVersion',
  'updateCheckAuto',
  'updateSkippedVersionCode',
  'resumeAfterUpdate',
  'batteryPromptShown',
  'logExportRedact',
  'hwidFallback',
  'wifiPermissionAsked',
  'serviceError',
  'serviceErrorDns',
  'serviceErrorGeo',
  'serviceErrorRuleSets',
  'startWithoutRuleSets',
};

const String _rememberId = 'remember_id';
const String _currentGroup = 'current_group';
const String _profileId = 'profileId'; // Key.PROFILE_ID
const String _profileCurrent = 'profileCurrent'; // Key.PROFILE_CURRENT
const int _noProfileId = -1919;
const String _tunPrivateRangesIpv6 = 'migration.tun_private_ranges_ipv6';

/// Host facts and document I/O a backup needs but Dart cannot derive on a
/// stock device: app version, device id/name, the document directory (through
/// [databasePath]) and the four settings/markers seams.
class BackupEnvironment {
  const BackupEnvironment({
    required this.databasePath,
    required this.appVersion,
    required this.deviceId,
    required this.deviceName,
    required this.defaultGroupName,
    required this.preferences,
    required this.settingsDocument,
    required this.qualityDocument,
    this.now,
    this.profileDocument,
    this.applyRestoredProfiles,
    this.settingsSnapshot,
    this.markersSnapshot,
    this.restoreSettings,
    this.restoreMarkers,
    this.restoreGlobalRules,
  });

  final String databasePath;
  final String appVersion;
  final String deviceId;
  final String deviceName;
  final String defaultGroupName;

  /// The host's preferences document minus the WebDAV account (a credential).
  final Map<String, Object?> preferences;

  /// The legacy UI settings document (`readJsonMap(SETTINGS_KEY)`).
  final Map<String, Object?> settingsDocument;

  /// The IP-quality cache document (`readJsonMap(QUALITY_KEY)`).
  final Map<String, Object?> qualityDocument;
  final DateTime Function()? now;

  /// ADR 0005: Dart is the sole writer of profiles/groups, so a backup MUST
  /// export the document, not a database copy. When supplied, [profileDocument]
  /// is the profiles/groups source; null means no document yet (a fresh install)
  /// and those two tables export empty.
  final Future<ProfilesDocument?> Function()? profileDocument;

  /// ADR 0006 stage B: the restore's ONLY profiles/groups sink. The staged rows
  /// become the whole document here (production: `ConfigurationStore.replaceAll` —
  /// one atomic temp+rename write), so the app reads them without a Room hop.
  final Future<void> Function(ProfilesDocument doc)? applyRestoredProfiles;

  /// C2c2a: the live `settings.json` document over the host channel
  /// (`settings.snapshot`). Null in a bridge/desktop environment with no host;
  /// a returned map is the export's settings source.
  final Future<Map<String, String>?> Function()? settingsSnapshot;

  /// C2c2a: the live `markers.json` document (`markers.snapshot`), as
  /// `{key, marked_at}` rows.
  final Future<List<SqlRow>?> Function()? markersSnapshot;

  /// C2c2a: one host call that merges the container's settings and repairs the
  /// selection keys (`settings.restore`). Null means this install cannot write
  /// the settings document: a settings restore then refuses before writing.
  final Future<List<String>> Function(SettingsRestore request)? restoreSettings;

  /// C2c2a: one host call that replaces the markers document
  /// (`markers.restore`).
  final Future<void> Function(List<SqlRow> rows)? restoreMarkers;

  /// The kernel's `restoreGlobalRules` action: the backup restore's route
  /// replace goes through Go's writer so `routeStoreMu` serialises it against
  /// concurrent saves and the rows pass through the same normalisation the
  /// editor path uses. The closure answers null ONLY when this environment has
  /// no kernel bus at call time (`kernel.attached == null`, D-02): the restore
  /// then falls back to [RouteDocuments.restore]'s direct file write — the
  /// pre-kernel path, kept explicitly because there is no running Go writer to
  /// race (the bus is down). A null used to be swallowed, which silently
  /// skipped the route restore while reporting "Restore complete".
  final Future<Object?> Function(List<Map<String, Object?>> rows)?
  restoreGlobalRules;

  Map<String, Object?> get uiPayload => backupUiDocument(<String, Object?>{
    'preferences': preferences,
    'settings': settingsDocument,
    'quality': qualityDocument,
  });
}

/// The settings half of a restore, as `settings.restore` receives it.
class SettingsRestore {
  const SettingsRestore({
    required this.settings,
    required this.fromAndroid,
    required this.restoredProfiles,
    this.groupIds,
    this.profileIds,
  });

  /// Null: the container carried no settings block — keep the live values and
  /// only run the selection repair.
  final Map<String, String>? settings;
  final bool fromAndroid;

  /// Whether this restore replaced the profiles document (enables the desktop
  /// `remember_id` translation).
  final bool restoredProfiles;

  /// The catalog the selection keys may point at. Null = no document to compare
  /// with, so that key is left alone.
  final List<int>? groupIds;
  final List<int>? profileIds;
}

/// The UI documents as a backup carries them: the same map with the
/// device-local preferences removed ([backupDeviceLocalKeys]).
///
/// One filter for both directions, because both used to bypass it:
///
///  * export wrote the preferences document verbatim, so launch bookkeeping
///    (`bootGuardRecord`) travelled inside the container;
///  * restore hands the container's `flrone_ui` to the host writer wholesale, so
///    a container made by an older build would put that key back.
///
/// A restore therefore never has to trust the container for install-local state:
/// the freshness window in `boot_guard.dart` still protects a marker that a
/// device wrote itself, and this keeps a foreign one from arriving at all.
Map<String, Object?> backupUiDocument(Map<String, Object?> ui) {
  final preferences = ui['preferences'];
  if (preferences is! Map) return ui;
  final filtered = <String, Object?>{
    for (final entry in preferences.entries)
      if (!backupDeviceLocalKeys.contains('${entry.key}'))
        '${entry.key}': entry.value,
  };
  return <String, Object?>{...ui, 'preferences': filtered};
}

/// Resolves the host facts a backup needs. The default reads them from the
/// `data.path` reply (a retained data-plane fact); tests inject a synthetic one.
typedef BackupEnvironmentFactory = Future<BackupEnvironment> Function();

/// Why a backup write failed. Carries the user-facing message the bridge used
/// to emit (`backup_error_*` / `backup_warn_*` strings).
class BackupWriteException implements Exception {
  const BackupWriteException(this.message);
  final String message;
  @override
  String toString() => 'BackupWriteException: $message';
}

/// A handle to a **backup container** file: a thin wrapper so the merge logic
/// can be exercised with a synthetic file. Production opens the temp snapshot
/// (export) or the staged database (restore); it never opens the live database
/// (ADR 0006 stage C2c2a — the data plane reads/writes documents only).
class BackupDatabase {
  BackupDatabase._(this._ffi, this._host, this._handle);

  /// Desktop/CI: a dart:ffi connection. Null on Android (no public libsqlite).
  final SqliteDatabase? _ffi;

  /// Android: the host that owns the framework SQLite, reached over MethodChannel.
  final RoomSnapshotHost? _host;

  /// Android: the opaque handle of the host-opened **container** database.
  final HostSqlHandle? _handle;

  /// Opens [path]. Prefers dart:ffi (desktop/CI); on Android, where the app
  /// cannot dlopen SQLite, falls back to the host's container transport.
  ///
  /// C2c1/C2c2a: this only ever opens a backup container file. There is no
  /// live-database op on the channel (`data.roomSql`'s `openRoom` and the
  /// `data.roomSnapshot`/`data.applyRoomSnapshot` DAO pumps are gone).
  ///
  /// [sqlite] lets tests inject a library from an explicit path; [host] lets
  /// the production caller / tests inject the MethodChannel backend. Callers
  /// that need the host must inject it — no global channel dependency here.
  static Future<BackupDatabase?> open(
    String path, {
    bool readOnly = true,
    Sqlite? sqlite,
    RoomSnapshotHost? host,
  }) async {
    final lib = sqlite ?? resolveBackupSqlite();
    if (lib != null) {
      final db = lib.openDatabase(path, readOnly: readOnly);
      if (db != null) return BackupDatabase._(db, null, null);
    }
    if (host == null) return null;
    final handle = await host.openSql(path, write: !readOnly);
    return BackupDatabase._(null, host, handle);
  }

  Future<List<SqlRow>> query(
    String sql, [
    List<Object?> params = const [],
  ]) async {
    final ffi = _ffi;
    if (ffi != null) return ffi.query(sql, params);
    return _host!.sqlQuery(_handle!, sql, params);
  }

  Future<int> execute(String sql, [List<Object?> params = const []]) async {
    final ffi = _ffi;
    if (ffi != null) return ffi.execute(sql, params);
    return _host!.sqlExec(_handle!, sql, params);
  }

  Future<void> close() async {
    final ffi = _ffi;
    if (ffi != null) {
      ffi.close();
      return;
    }
    await _host!.closeSql(_handle!);
  }
}

// ---------------------------------------------------------------------------
// SQL DDL of the desktop snapshot (DesktopSchema.DDL), verbatim.

const List<String> desktopDdl = <String>[
  '''CREATE TABLE IF NOT EXISTS entity_ids (
    profile_last_id INTEGER NOT NULL DEFAULT 0,
    group_last_id INTEGER NOT NULL DEFAULT 0,
    otp_profile_last_id INTEGER NOT NULL DEFAULT 0
  )''',
  '''CREATE TABLE IF NOT EXISTS profiles (
    id INTEGER PRIMARY KEY,
    type TEXT NOT NULL,
    name TEXT,
    gid INTEGER NOT NULL DEFAULT 0,
    latency INTEGER NOT NULL DEFAULT 0,
    dl_speed TEXT,
    ul_speed TEXT,
    test_country TEXT,
    ip_out TEXT,
    outbound_json TEXT NOT NULL,
    traffic_dl INTEGER NOT NULL DEFAULT 0,
    traffic_up INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
    updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
    FOREIGN KEY(gid) REFERENCES groups(id) ON DELETE CASCADE
  )''',
  'ALTER TABLE profiles ADD COLUMN latency_at INTEGER NOT NULL DEFAULT 0',
  'CREATE INDEX IF NOT EXISTS idx_profiles_name ON profiles(name)',
  '''CREATE TABLE IF NOT EXISTS groups (
    id INTEGER PRIMARY KEY,
    archive INTEGER NOT NULL DEFAULT 0,
    skip_auto_update INTEGER NOT NULL DEFAULT 0,
    name TEXT NOT NULL DEFAULT '',
    url TEXT,
    info TEXT,
    sub_last_update INTEGER NOT NULL DEFAULT 0,
    front_proxy_id INTEGER NOT NULL DEFAULT -1,
    landing_proxy_id INTEGER NOT NULL DEFAULT -1,
    column_width_json TEXT,
    profiles_json TEXT NOT NULL DEFAULT '[]',
    scroll_last_profile INTEGER NOT NULL DEFAULT -1,
    auto_clear_unavailable INTEGER NOT NULL DEFAULT 0,
    test_sort_by INTEGER NOT NULL DEFAULT 0,
    traffic_sort_by INTEGER NOT NULL DEFAULT 0,
    test_items_to_show INTEGER NOT NULL DEFAULT 0,
    type_sort_by INTEGER NOT NULL DEFAULT 0,
    sub_options_json TEXT NOT NULL DEFAULT '{}',
    sub_metadata_json TEXT NOT NULL DEFAULT '{}',
    sort_method INTEGER NOT NULL DEFAULT 0,
    sort_descending INTEGER NOT NULL DEFAULT 0,
    route_id INTEGER NOT NULL DEFAULT -1,
    import_sub_route INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
    updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now'))
  )''',
  '''CREATE TABLE IF NOT EXISTS groups_order (
    group_id INTEGER NOT NULL PRIMARY KEY,
    display_order INTEGER NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS global_route_rules (
    rule_id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL,
    rule_order INTEGER NOT NULL,
    name TEXT NOT NULL DEFAULT '',
    type INTEGER NOT NULL DEFAULT 0,
    ip_version TEXT,
    network TEXT,
    protocol TEXT,
    inbound_json TEXT,
    domain_json TEXT,
    domain_suffix_json TEXT,
    domain_keyword_json TEXT,
    domain_regex_json TEXT,
    source_ip_cidr_json TEXT,
    source_ip_is_private INTEGER NOT NULL DEFAULT 0,
    ip_cidr_json TEXT,
    ip_is_private INTEGER NOT NULL DEFAULT 0,
    source_port_json TEXT,
    source_port_range_json TEXT,
    port_json TEXT,
    port_range_json TEXT,
    process_name_json TEXT,
    process_path_json TEXT,
    process_path_regex_json TEXT,
    rule_set_json TEXT,
    invert INTEGER NOT NULL DEFAULT 0,
    outbound_id INTEGER NOT NULL DEFAULT -2,
    action TEXT NOT NULL DEFAULT 'route',
    reject_method TEXT,
    no_drop INTEGER NOT NULL DEFAULT 0,
    override_address TEXT,
    override_port TEXT,
    sniffers_json TEXT,
    sniff_override_dest INTEGER NOT NULL DEFAULT 0,
    strategy TEXT,
    wifi_ssid_json TEXT,
    wifi_bssid_json TEXT,
    tls_spoof TEXT,
    tls_spoof_method TEXT,
    package_name_json TEXT,
    tls_fragment INTEGER NOT NULL DEFAULT 0,
    tls_fragment_fallback_delay TEXT,
    tls_record_fragment INTEGER NOT NULL DEFAULT 0,
    disabled INTEGER NOT NULL DEFAULT 0,
    network_type_json TEXT,
    network_is_expensive INTEGER NOT NULL DEFAULT 0,
    package_name_regex_json TEXT
  )''',
  '''CREATE TABLE IF NOT EXISTS otp_profiles (
    id INTEGER PRIMARY KEY,
    name TEXT NOT NULL DEFAULT '',
    issuer TEXT NOT NULL DEFAULT '',
    secret TEXT NOT NULL DEFAULT '',
    algorithm INTEGER NOT NULL DEFAULT 0,
    type INTEGER NOT NULL DEFAULT 0,
    digits INTEGER NOT NULL DEFAULT 6,
    period INTEGER NOT NULL DEFAULT 30,
    counter INTEGER NOT NULL DEFAULT 0,
    sort_order INTEGER NOT NULL DEFAULT 0,
    created_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now')),
    updated_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now'))
  )''',
  '''CREATE TABLE IF NOT EXISTS settings (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
  )''',
  '''CREATE TABLE IF NOT EXISTS markers (
    key TEXT PRIMARY KEY,
    marked_at INTEGER NOT NULL DEFAULT (strftime('%s', 'now'))
  )''',
];

// ---------------------------------------------------------------------------
// Shared helpers

class _SqlTable {
  _SqlTable(this.columns, [List<List<Object?>>? rows])
    : rows = rows ?? <List<Object?>>[];

  final List<String> columns;
  final List<List<Object?>> rows;

  int index(String column) => columns.indexOf(column);
}

/// A staged table built from the kernel documents' row maps: the desktop
/// columns the rows actually carry (empty rows keep the full shape), sorted by
/// [sortKeys] like the SQL `copy` orders, cells positionally aligned and bools
/// flattened to 0/1 for the SQLite bind — Go's rowBool/rowInt64 accept both
/// spellings on the way back into a document.
_SqlTable _docTable(
  List<String> columns,
  List<Map<String, Object?>> rows,
  List<String> sortKeys,
) {
  final ordered = List<Map<String, Object?>>.from(rows)
    ..sort((a, b) {
      for (final key in sortKeys) {
        final c = _toId(a[key]).compareTo(_toId(b[key]));
        if (c != 0) return c;
      }
      return 0;
    });
  final cols = ordered.isEmpty
      ? List<String>.from(columns)
      : columns.where((c) => ordered.any((r) => r.containsKey(c))).toList();
  return _SqlTable(cols, [
    for (final row in ordered)
      [
        for (final col in cols)
          row[col] is bool ? ((row[col] as bool) ? 1 : 0) : row[col],
      ],
  ]);
}

/// The staged rows back into the document shape (column-keyed maps).
List<SqlRow> _tableToMaps(_SqlTable? table) {
  if (table == null) return const [];
  return [
    for (final row in table.rows)
      {for (var i = 0; i < table.columns.length; i++) table.columns[i]: row[i]},
  ];
}

/// Quotes identifiers the Kotlin way (backticks, doubled inside a name).
String _sqlName(String name) => '`${name.replaceAll('`', '``')}`';
String _quoted(Iterable<String> columns) => columns.map(_sqlName).join(',');

Future<List<String>> _columnsOf(BackupDatabase db, String table) async =>
    (await db.query('PRAGMA table_info(${_sqlName(table)})'))
        .map((row) => '${row['name']}')
        .toList();

Future<bool> _hasTable(BackupDatabase db, String table) async =>
    (await db.query(
      "SELECT 1 FROM sqlite_master WHERE type='table' AND name=?",
      <Object?>[table],
    )).isNotEmpty;

Future<int?> _longQuery(
  BackupDatabase db,
  String sql, [
  List<Object?> params = const [],
]) async {
  final rows = await db.query(sql, params);
  if (rows.isEmpty) return null;
  final value = rows.first.values.first;
  if (value is int) return value;
  if (value is num) return value.toInt();
  return null;
}

Future<void> _insertRows(
  BackupDatabase db,
  String table,
  List<String> columns,
  Iterable<List<Object?>> rows,
) async {
  if (rows.isEmpty) return;
  final sql =
      'INSERT INTO ${_sqlName(table)} (${_quoted(columns)}) '
      'VALUES (${columns.map((_) => '?').join(',')})';
  for (final row in rows) {
    await db.execute(sql, row.toList());
  }
}

List<Object?> _jsonArrayIds(String text) {
  try {
    final value = jsonDecode(text);
    if (value is! List) return const <Object?>[];
    return value.map((item) {
      if (item is int) return item;
      if (item is num) return item.toInt();
      return null;
    }).toList();
  } catch (_) {
    return const <Object?>[];
  }
}

String _jsonArrayOf(Iterable<int> ids) =>
    '[${ids.map((id) => id.toString()).join(',')}]';

int _toId(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value.trim()) ?? 0;
  return 0;
}

bool _isTrue(Object? value) => value == 1 || value == true;

// ---------------------------------------------------------------------------
// Introspection used by tests (not part of the production surface).

/// Exported for parity tests: the desktop column list of a table.
List<String> backupDesktopColumns(String table) => _desktopColumnsFor(table);

/// Exported for parity tests: the DDL-derived column metadata of a table (the
/// restore's stand-in for `PRAGMA table_info`).
List<({String name, bool notNull, String? defaultSql})> backupDesktopColumnInfo(
  String table,
) => [
  for (final column in _desktopColumnsInfo(table))
    (name: column.name, notNull: column.notNull, defaultSql: column.defaultSql),
];

/// Exported for parity tests: the DDL list.
List<String> get backupDesktopDdl => desktopDdl;
