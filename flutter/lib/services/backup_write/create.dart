// Part of `backup_write.dart`: the export path (documents -> desktop SQL -> THRN).
part of '../backup_write.dart';

// ---------------------------------------------------------------------------
// export: the live documents -> the desktop SQLite -> THRN

/// The parts to export; `profiles` is always on (FlroneBackup.selection).
class BackupSelection {
  const BackupSelection({
    required this.profiles,
    required this.routes,
    required this.settings,
  });

  final bool profiles;
  final bool routes;
  final bool settings;

  bool get any => profiles || routes || settings;
}

class _Snapshot {
  _SqlTable? profiles;
  _SqlTable? groups;
  _SqlTable? globalRouteRules;
  _SqlTable? markers;
  Map<String, String>? settings;

  final Map<int, List<int>> members = <int, List<int>>{};
  final List<_Tab> tabs = <_Tab>[];
  final Map<String, int> counters = <String, int>{};
}

class _Tab {
  const _Tab(this.id, this.order);
  final int id;
  final int order;
}

/// Creates a THRN envelope from the live documents and the settings/markers
/// snapshots — no live database is opened (ADR 0006 stage C2c2a).
///
/// [enrichUi] builds the `ui` map from the current host documents; it is called
/// once at the start so a backup never embeds the WebDAV password.
Future<Map<String, Object?>> createBackup({
  required BackupEnvironment env,
  required String scope,
  Sqlite? sqlite,
  Future<BackupDatabase?> Function(
    String path, {
    bool readOnly,
    Sqlite? sqlite,
    RoomSnapshotHost? host,
  })?
  open,
  RoomSnapshotHost? host,
  Map<String, Object?> Function()? enrichUi,
}) async {
  final selection = BackupSelection(
    profiles: true,
    routes: scope != 'profiles',
    settings: scope != 'profiles',
  );
  if (!selection.any) {
    throw const BackupWriteException('Nothing was selected for backup');
  }

  final opener = open ?? BackupDatabase.open;
  // Use the host only when dart:ffi genuinely cannot load SQLite (stock
  // Android). Desktop/CI always takes the ffi path even though a host is wired.
  final useHost = (sqlite ?? resolveBackupSqlite()) == null && host != null;
  final effectiveHost = useHost ? host : null;
  final dir = await Directory.systemTemp.createTemp('thrn-export-');
  final snapshotPath = '${dir.path}/backup.db';
  BackupDatabase? target;
  Completer<void>? gate;
  try {
    // One backup write at a time (see `_beginBackupWrite`): an export that
    // interleaved with a restore would carry documents from two states.
    gate = await _beginBackupWrite();
    final ui = backupUiDocument(enrichUi?.call() ?? env.uiPayload);
    // The export's own container is the only database this side opens: the
    // source tables are the documents (profiles.json, route_*.json, the host's
    // settings/markers snapshots).
    target = await opener(
      snapshotPath,
      readOnly: false,
      sqlite: sqlite,
      host: effectiveHost,
    );
    if (target == null) {
      throw const BackupWriteException('The backup database cannot be created');
    }
    final profileDoc = await env.profileDocument?.call();
    // D-03: `profileDocument == null` means the document does not exist (a
    // fresh install) — that is a legitimate "empty catalog" backup, but it
    // must NOT declare a profiles part: a container that claims profiles while
    // carrying empty tables replaces the target's catalog with a single
    // Default group on restore. An unreadable document throws from the
    // closure instead, failing the export rather than disguising itself as an
    // empty catalog.
    final profilesPresent = profileDoc != null;
    final snapshot = await _snapshot(selection, profileDoc, env);
    await _buildDatabase(target, snapshot, selection);
    await _verify(target, selection);
    final bytes = (effectiveHost != null)
        ? await effectiveHost.readBytes(snapshotPath)
        : File(snapshotPath).readAsBytesSync();
    final containerBytes = thrnEncode(
      thrnAndroidMeta(
        parts: ThrnParts(
          profiles: profilesPresent,
          routes: selection.routes,
          settings: selection.settings,
        ),
        appVersion: env.appVersion,
        deviceId: env.deviceId,
        deviceName: env.deviceName,
        createdAt: thrnTextDate((env.now ?? DateTime.now)()),
      )..['flrone_ui'] = ui,
      <String, List<int>>{'database': bytes},
    );
    final groups = _profileNames(snapshot);
    return <String, Object?>{
      'format': 2,
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'scope': scope,
      'profiles': groups,
      'thr': base64Encode(containerBytes),
      'ui': ui,
    };
  } finally {
    await target?.close();
    try {
      dir.deleteSync(recursive: true);
    } on Object {
      // best-effort cleanup
    }
    _endBackupWrite(gate);
  }
}

/// A Dart [NodeRow] as a desktop `profiles` row. Only the columns the
/// document carries are filled; `created_at`/`updated_at` are left null so the
/// DDL defaults apply.
List<Object?> _profileDesktopRow(NodeRow p) {
  final values = <String, Object?>{
    'id': p.id,
    'type': p.type,
    'name': p.name,
    'gid': p.gid,
    'latency': p.latency,
    'latency_at': p.latencyAt,
    'dl_speed': p.dlSpeed,
    'ul_speed': p.ulSpeed,
    'test_country': p.testCountry,
    'ip_out': p.ipOut,
    'outbound_json': p.outboundJson,
    'traffic_dl': p.rx,
    'traffic_up': p.tx,
  };
  return _desktopColumnsFor('profiles')
      .where((c) => c != 'created_at' && c != 'updated_at')
      .map((c) => values[c])
      .toList();
}

/// A Dart [ConfigurationRow] as a desktop `groups` row. `profiles_json` (the desktop's
/// membership index) is derived from the document's profiles by the caller via
/// [_buildDatabase]; here it is left for that step to fill.
List<Object?> _groupDesktopRow(ConfigurationRow g) {
  final values = <String, Object?>{
    'id': g.id,
    'archive': g.archive ? 1 : 0,
    'skip_auto_update': g.skipAutoUpdate ? 1 : 0,
    'name': g.name,
    'url': g.url,
    'info': g.info,
    'sub_last_update': g.subLastUpdate,
    'front_proxy_id': g.frontProxyId,
    'landing_proxy_id': g.landingProxyId,
    'column_width_json': g.columnWidthJson,
    'scroll_last_profile': g.scrollLastProfile,
    'auto_clear_unavailable': g.autoClearUnavailable ? 1 : 0,
    'test_sort_by': g.testSortBy,
    'traffic_sort_by': g.trafficSortBy,
    'test_items_to_show': g.testItemsToShow,
    'type_sort_by': g.typeSortBy,
    'sub_options_json': g.subOptionsJson,
    'sub_metadata_json': g.subMetadataJson,
    'sort_method': g.sortMethod,
    'sort_descending': g.sortDescending ? 1 : 0,
    'route_id': g.routeId,
    'import_sub_route': g.importSubRoute ? 1 : 0,
  };
  // `profiles_json` is filled by _buildDatabase (it appends the column), and
  // created_at/updated_at use their DDL defaults — naming them with an explicit
  // NULL would bypass those defaults. Leave all three out of the column list.
  return _desktopColumnsFor('groups')
      .where(
        (c) => c != 'profiles_json' && c != 'created_at' && c != 'updated_at',
      )
      .map((c) => values[c])
      .toList();
}

/// Builds the desktop snapshot from the live documents.
///
/// Every table has a document source (ADR 0006 stage C2c2a):
///  * profiles/groups — the Dart `profiles.json` document ([profileDoc]);
///  * routes — the kernel's one global route document, read off the UI isolate;
///  * settings/markers — the host's `SettingsJsonStore` snapshots.
/// A missing document yields an empty table (a fresh install); no live database
/// is consulted.
Future<_Snapshot> _snapshot(
  BackupSelection selection,
  ProfilesDocument? profileDoc,
  BackupEnvironment env,
) async {
  final s = _Snapshot();
  final desktop = <String, List<String>>{
    for (final table in const [
      'profiles',
      'groups',
      'global_route_rules',
      'settings',
      'markers',
    ])
      table: _desktopColumnsFor(table),
  };

  if (profileDoc != null) {
    final groups = List<ConfigurationRow>.from(profileDoc.groups)
      ..sort(
        (a, b) => a.displayOrder.compareTo(b.displayOrder) == 0
            ? a.id.compareTo(b.id)
            : a.displayOrder.compareTo(b.displayOrder),
      );
    for (final g in groups) {
      s.tabs.add(_Tab(g.id, g.displayOrder));
    }
    final orderedProfiles = List<NodeRow>.from(profileDoc.profiles)
      ..sort(
        (a, b) => a.gid.compareTo(b.gid) == 0
            ? (a.userOrder.compareTo(b.userOrder) == 0
                  ? a.id.compareTo(b.id)
                  : a.userOrder.compareTo(b.userOrder))
            : a.gid.compareTo(b.gid),
      );
    for (final p in orderedProfiles) {
      (s.members[p.gid] ??= <int>[]).add(p.id);
    }
    final profileIds = orderedProfiles.map((p) => p.id).toList();
    final groupIds = groups.map((g) => g.id).toList();
    s.counters['profiles'] = profileIds.isEmpty
        ? 0
        : profileIds.reduce((a, b) => a > b ? a : b);
    s.counters['groups'] = groupIds.isEmpty
        ? 0
        : groupIds.reduce((a, b) => a > b ? a : b);
    if (selection.profiles) {
      // Emit the exact desktop column names; columns the desktop DDL has but the
      // document does not carry (created_at/updated_at) fall back to the
      // database defaults.
      s.profiles = _SqlTable(
        desktop['profiles']!
            .where((c) => c != 'created_at' && c != 'updated_at')
            .toList(),
        orderedProfiles.map(_profileDesktopRow).toList(),
      );
      // profiles_json is derived in _buildDatabase (appended to this list), so
      // keep it out of the copied columns to avoid naming it twice.
      s.groups = _SqlTable(
        desktop['groups']!
            .where(
              (c) =>
                  c != 'profiles_json' &&
                  c != 'created_at' &&
                  c != 'updated_at',
            )
            .toList(),
        groups.map(_groupDesktopRow).toList(),
      );
    }
  }

  // Routes: the kernel's global document is the live store (ADR 0002 phase 3c).
  // The document work runs in a worker isolate (FlClash's backupTask pattern):
  // the export reads it off the UI isolate and RouteDocuments is constructed
  // inside the worker because file handles do not cross isolate boundaries.
  final globalRows = await _readGlobalRouteRowsOffUi(env.databasePath);
  final profileIds = s.members.values.expand((ids) => ids).toList();
  final groupIds = s.tabs.map((t) => t.id).toList();
  // The document supplies the counters (next ids); the max ids are a floor so
  // a restored/high-water id can never be reused.
  s.counters['profiles'] = [
    s.counters['profiles'] ?? 0,
    if (profileIds.isNotEmpty) profileIds.reduce((a, b) => a > b ? a : b),
  ].reduce((a, b) => a > b ? a : b);
  s.counters['groups'] = [
    s.counters['groups'] ?? 0,
    if (groupIds.isNotEmpty) groupIds.reduce((a, b) => a > b ? a : b),
  ].reduce((a, b) => a > b ? a : b);

  if (selection.routes) {
    s.globalRouteRules = _docTable(
      desktop['global_route_rules']!,
      globalRows,
      const ['rule_id'],
    );
  }
  if (selection.settings) {
    // ADR 0006 stage C2c2a: the host's settings/markers documents are the
    // store; their snapshots arrive in the same column shape the tables used to
    // have, so the container still carries both SQL tables and an older build
    // can restore what this one exports.
    final snapshotter = env.settingsSnapshot;
    if (snapshotter == null) {
      // D-03: a settings scope without a settings source must not become an
      // empty settings table — restoring it would wipe the user's settings on
      // another install. Environments without a host export a narrower scope.
      throw const BackupWriteException(
        'This environment cannot read the settings document, so a settings '
        'backup cannot be created here',
      );
    }
    final rows = await snapshotter();
    if (rows == null) {
      // A wired snapshot that could not answer must not become an empty
      // settings table: restoring that container would wipe the user's
      // settings on another install.
      throw const BackupWriteException(
        'The settings could not be read for the backup',
      );
    }
    final stored = rows;
    s.settings = _exportedSettings(stored, groupIds, profileIds.toSet());
    final markerSnapshotter = env.markersSnapshot;
    if (markerSnapshotter == null) {
      // D-03: omit the markers table instead of exporting an empty one — the
      // restore keeps the live markers when the container carries no table.
      // A wired snapshot that cannot answer fails the export like settings.
      return s;
    }
    final markerRows = await markerSnapshotter();
    if (markerRows == null) {
      throw const BackupWriteException(
        'The markers could not be read for the backup',
      );
    }
    s.markers = _docTable(desktop['markers']!, markerRows, const ['key']);
    final keyIndex = s.markers!.index('key');
    if (!s.markers!.rows.any((row) => row[keyIndex] == _tunPrivateRangesIpv6)) {
      final row = List<Object?>.filled(s.markers!.columns.length, null);
      if (keyIndex >= 0) row[keyIndex] = _tunPrivateRangesIpv6;
      final at = s.markers!.index('marked_at');
      if (at >= 0) {
        row[at] = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      }
      s.markers!.rows.add(row);
    }
  }
  return s;
}

/// The desktop column lists in `DesktopSchema.DDL` order, minus derived columns.
List<String> _desktopColumnsFor(String table) => switch (table) {
  'profiles' => const <String>[
    'id',
    'type',
    'name',
    'gid',
    'latency',
    'dl_speed',
    'ul_speed',
    'test_country',
    'ip_out',
    'outbound_json',
    'traffic_dl',
    'traffic_up',
    'created_at',
    'updated_at',
    'latency_at',
  ],
  'groups' => const <String>[
    'id',
    'archive',
    'skip_auto_update',
    'name',
    'url',
    'info',
    'sub_last_update',
    'front_proxy_id',
    'landing_proxy_id',
    'column_width_json',
    'profiles_json',
    'scroll_last_profile',
    'auto_clear_unavailable',
    'test_sort_by',
    'traffic_sort_by',
    'test_items_to_show',
    'type_sort_by',
    'sub_options_json',
    'sub_metadata_json',
    'sort_method',
    'sort_descending',
    'route_id',
    'import_sub_route',
    'created_at',
    'updated_at',
  ],
  // The one global rule table: `rule_id` instead of an owner column.
  // otherwise the same rule columns (GlobalRouteRuleEntity : RouteRuleColumns).
  'global_route_rules' => const <String>[
    'rule_id',
    'rule_order',
    'name',
    'type',
    'ip_version',
    'network',
    'protocol',
    'inbound_json',
    'domain_json',
    'domain_suffix_json',
    'domain_keyword_json',
    'domain_regex_json',
    'source_ip_cidr_json',
    'source_ip_is_private',
    'ip_cidr_json',
    'ip_is_private',
    'source_port_json',
    'source_port_range_json',
    'port_json',
    'port_range_json',
    'process_name_json',
    'process_path_json',
    'process_path_regex_json',
    'rule_set_json',
    'invert',
    'outbound_id',
    'action',
    'reject_method',
    'no_drop',
    'override_address',
    'override_port',
    'sniffers_json',
    'sniff_override_dest',
    'strategy',
    'wifi_ssid_json',
    'wifi_bssid_json',
    'tls_spoof',
    'tls_spoof_method',
    'package_name_json',
    'tls_fragment',
    'tls_fragment_fallback_delay',
    'tls_record_fragment',
    'disabled',
    'network_type_json',
    'network_is_expensive',
    'package_name_regex_json',
  ],
  'settings' => const <String>['key', 'value'],
  'markers' => const <String>['key', 'marked_at'],
  _ => const <String>[],
};

/// The desktop DDL's column metadata for [table], in `PRAGMA table_info` shape.
///
/// The container's own schema contract — the DDL every container is built from
/// — is the live column shape for a restore: there is no live database to ask
/// (ADR 0006 stage C2c2a). `backup_write_test` pins this parse against a real
/// `PRAGMA table_info` on the same DDL, so the two sources can not drift
/// silently.
///
/// `created_at`/`updated_at` are dropped: they are not live columns for a
/// staged row (the container's DDL default fills them).
List<_ColumnInfo> _desktopColumnsInfo(String table) =>
    _ddlColumnCache.putIfAbsent(table, () => _ddlColumns(table));

final Map<String, List<_ColumnInfo>> _ddlColumnCache =
    <String, List<_ColumnInfo>>{};

const Set<String> _ddlDerivedColumns = <String>{'created_at', 'updated_at'};

List<_ColumnInfo> _ddlColumns(String table) {
  final out = <_ColumnInfo>[];
  final create = 'CREATE TABLE IF NOT EXISTS $table (';
  final alter = 'ALTER TABLE $table ADD COLUMN ';
  for (final statement in desktopDdl) {
    final upper = statement.toUpperCase();
    final createAt = upper.indexOf(create.toUpperCase());
    if (createAt >= 0) {
      final open = statement.indexOf('(', createAt);
      final close = statement.lastIndexOf(')');
      if (open < 0 || close <= open) continue;
      for (final part in _splitDdlColumns(
        statement.substring(open + 1, close),
      )) {
        final column = _ddlColumn(part);
        if (column != null && !_ddlDerivedColumns.contains(column.name)) {
          out.add(column);
        }
      }
      continue;
    }
    final alterAt = upper.indexOf(alter.toUpperCase());
    if (alterAt >= 0) {
      final column = _ddlColumn(statement.substring(alterAt + alter.length));
      if (column != null && !_ddlDerivedColumns.contains(column.name)) {
        out.add(column);
      }
    }
  }
  return out;
}

/// Splits a `CREATE TABLE` body on commas that sit outside parentheses and
/// quotes (`DEFAULT (strftime('%s', 'now'))` keeps its comma).
Iterable<String> _splitDdlColumns(String body) sync* {
  var depth = 0;
  var start = 0;
  var quote = '';
  for (var i = 0; i < body.length; i++) {
    final c = body[i];
    if (quote.isNotEmpty) {
      if (c == quote) quote = '';
      continue;
    }
    if (c == "'" || c == '"' || c == '`') {
      quote = c;
    } else if (c == '(') {
      depth++;
    } else if (c == ')') {
      depth--;
    } else if (c == ',' && depth == 0) {
      yield body.substring(start, i);
      start = i + 1;
    }
  }
  yield body.substring(start);
}

_ColumnInfo? _ddlColumn(String part) {
  final text = part.trim();
  if (text.isEmpty) return null;
  final upper = text.toUpperCase();
  for (final constraint in const [
    'PRIMARY KEY',
    'FOREIGN KEY',
    'UNIQUE',
    'CHECK',
    'CONSTRAINT',
  ]) {
    if (upper.startsWith(constraint)) return null;
  }
  final name = text.split(RegExp(r'\s+')).first;
  final notNull = RegExp(
    r'\bNOT\s+NULL\b',
    caseSensitive: false,
  ).hasMatch(text);
  final defaultMatch = RegExp(
    r'\bDEFAULT\s+(.+)$',
    caseSensitive: false,
    dotAll: true,
  ).firstMatch(text);
  return _ColumnInfo(name, notNull, defaultMatch?.group(1)?.trim());
}

Map<String, String> _exportedSettings(
  Map<String, String> stored,
  List<int> groupIds,
  Set<int> profileIds,
) {
  final out = <String, String>{};
  stored.forEach((key, value) {
    if (!backupDeviceLocalKeys.contains(key)) out[key] = value;
  });
  int? id(String? key) =>
      key == null ? null : int.tryParse((stored[key] ?? '').trim());

  final group =
      id(_currentGroup) != null && groupIds.contains(id(_currentGroup))
      ? id(_currentGroup)
      : (groupIds.isNotEmpty ? groupIds.first : null);
  if (group != null) out[_currentGroup] = group.toString();

  final remember = <String?>[_profileId, _profileCurrent, _rememberId]
      .map(id)
      .firstWhere(
        (value) => value != null && profileIds.contains(value),
        orElse: () => null,
      );
  out[_rememberId] = (remember ?? _noProfileId).toString();
  return out;
}

Future<void> _buildDatabase(
  BackupDatabase db,
  _Snapshot s,
  BackupSelection selection,
) async {
  for (final sql in desktopDdl) {
    await db.execute(sql);
  }
  await db.execute(
    'INSERT INTO entity_ids (profile_last_id, group_last_id, otp_profile_last_id) '
    'VALUES (?, ?, 0)',
    <Object?>[s.counters['profiles'] ?? 0, s.counters['groups'] ?? 0],
  );
  final groups = s.groups;
  if (groups != null) {
    final idIndex = groups.index('id');
    final columns = <String>[...groups.columns, 'profiles_json'];
    final rows = groups.rows.map((row) {
      final id = _toId(row[idIndex]);
      final memberIds = s.members[id] ?? const <int>[];
      return <Object?>[...row, _jsonArrayOf(memberIds)];
    }).toList();
    await _insertRows(db, 'groups', columns, rows);
    await _insertRows(db, 'groups_order', const [
      'group_id',
      'display_order',
    ], s.tabs.map((tab) => <Object?>[tab.id, tab.order]));
  }
  if (s.profiles != null) {
    await _insertRows(db, 'profiles', s.profiles!.columns, s.profiles!.rows);
  }
  // Only the single global table is written.
  final globalRules = s.globalRouteRules;
  if (globalRules != null) {
    await _insertRows(
      db,
      'global_route_rules',
      globalRules.columns,
      globalRules.rows,
    );
  }
  if (selection.settings) {
    await _insertRows(
      db,
      'settings',
      const ['key', 'value'],
      (s.settings ?? const <String, String>{}).entries.map(
        (e) => <Object?>[e.key, e.value],
      ),
    );
    if (s.markers != null) {
      await _insertRows(db, 'markers', s.markers!.columns, s.markers!.rows);
    }
  }
}

Future<void> _verify(BackupDatabase db, BackupSelection selection) async {
  Future<void> zero(String what, String sql) async {
    final n = await _longQuery(db, sql) ?? 0;
    if (n != 0) throw BackupWriteException('backup check failed: $what ($n)');
  }

  if (selection.profiles) {
    await zero(
      'groups without one tab',
      'SELECT COUNT(*) FROM groups g WHERE (SELECT COUNT(*) FROM groups_order o WHERE o.group_id = g.id) != 1',
    );
    await zero(
      'tabs without a group',
      'SELECT COUNT(*) FROM groups_order o WHERE NOT EXISTS (SELECT 1 FROM groups g WHERE g.id = o.group_id)',
    );
    await zero(
      'profiles without a group',
      'SELECT COUNT(*) FROM profiles p WHERE NOT EXISTS (SELECT 1 FROM groups g WHERE g.id = p.gid)',
    );
    final members = <int, Set<int>>{};
    for (final row in await db.query('SELECT gid, id FROM profiles')) {
      (members[_toId(row['gid'])] ??= <int>{}).add(_toId(row['id']));
    }
    for (final row in await db.query('SELECT id, profiles_json FROM groups')) {
      final gid = _toId(row['id']);
      final raw = row['profiles_json'];
      final listed = raw is String ? _jsonArrayIds(raw) : const <Object?>[];
      final ids = listed.whereType<int>().toSet();
      if (ids.length != listed.length ||
          ids.difference(members[gid] ?? <int>{}).isNotEmpty ||
          (members[gid] ?? <int>{}).difference(ids).isNotEmpty) {
        throw BackupWriteException(
          'backup check failed: profiles_json of group $gid',
        );
      }
    }
  }
  if (selection.routes) {
    // One table: only duplicate rule ids and non-contiguous order need a
    // check; there is no owner row to reference and no current selection.
    await zero(
      'duplicate rule ids',
      'SELECT COUNT(*) FROM (SELECT rule_id FROM global_route_rules '
          'GROUP BY rule_id HAVING COUNT(*) > 1)',
    );
  }
}

/// The `profiles` preview array of the envelope `backup.create` hands out:
/// one entry per group with its node count (the confirmation dialog's count is
/// groups, not nodes). Derived from the document-backed snapshot, which is the
/// only source now.
List<Map<String, Object?>> _profileNames(_Snapshot snapshot) {
  final groups = snapshot.groups;
  if (groups == null) return const <Map<String, Object?>>[];
  final counts = <int, int>{};
  final profileTable = snapshot.profiles;
  if (profileTable != null) {
    final gidIndex = profileTable.index('gid');
    for (final row in profileTable.rows) {
      final gid = _toId(row[gidIndex]);
      counts[gid] = (counts[gid] ?? 0) + 1;
    }
  }
  final idIndex = groups.index('id');
  final nameIndex = groups.index('name');
  final urlIndex = groups.index('url');
  final out = <Map<String, Object?>>[];
  // Tab order lives in the snapshot's `tabs` (the desktop groups_order table),
  // not in the groups row — sort by it before emitting the preview.
  final orderById = <int, int>{
    for (final tab in snapshot.tabs) tab.id: tab.order,
  };
  final byOrder = groups.rows.toList()
    ..sort((a, b) {
      final c = (orderById[_toId(a[idIndex])] ?? 0).compareTo(
        orderById[_toId(b[idIndex])] ?? 0,
      );
      return c != 0 ? c : _toId(a[idIndex]).compareTo(_toId(b[idIndex]));
    });
  for (final row in byOrder) {
    final id = _toId(row[idIndex]);
    final url = (row[urlIndex] as String?) ?? '';
    out.add(<String, Object?>{
      'name': row[nameIndex] ?? '',
      'type': url.isEmpty ? 'local' : 'subscription',
      'url': url,
      'nodes': counts[id] ?? 0,
    });
  }
  return out;
}
