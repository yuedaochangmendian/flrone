// Part of `backup_write.dart`: staging container rows into shared table shapes.
part of '../backup_write.dart';

class _Staged {
  _SqlTable? groups;
  _SqlTable? profiles;
  _SqlTable? routeObject;
  Map<String, String>? settings;
  _SqlTable? markers;
  final Map<String, int> counters = <String, int>{};
}

Future<_Staged> _stage(
  BackupDatabase bak,
  RestoreChoice choice,
  List<String> warnings,
) async {
  final staged = _Staged();
  if (choice.profiles) await _stageProfiles(bak, staged, warnings);
  if (choice.routes) {
    // Only the native route table is read. A container with no route_object
    // table — including every backup made before this format — carries no
    // route object and leaves the live document alone (forward-only: the
    // retired global_route_rules table is ignored, never migrated).
    if (await _hasTable(bak, 'route_object')) {
      staged.routeObject = await _stageTable(
        bak,
        'route_object',
        '`id`',
        warnings,
      );
    }
  }
  if (choice.settings) await _stageSettings(bak, staged, warnings);
  if ((choice.profiles || choice.routes) &&
      await _hasTable(bak, 'entity_ids')) {
    final columns = (await _columnsOf(bak, 'entity_ids')).toSet();
    const counterColumns = <MapEntry<String, String>>{
      MapEntry('profiles', 'profile_last_id'),
      MapEntry('groups', 'group_last_id'),
    };
    for (final entry in counterColumns) {
      if (!columns.contains(entry.value)) continue;
      final value = await _longQuery(
        bak,
        'SELECT MAX(${_sqlName(entry.value)}) FROM `entity_ids`',
      );
      if (value != null) staged.counters[entry.key] = value;
    }
  }
  return staged;
}

Future<void> _require(BackupDatabase bak, String table) async {
  if (!await _hasTable(bak, table)) {
    throw BackupWriteException('The backup has no $table table.');
  }
}

/// copyTable (Database.cpp:296-313): shared columns by name, defaults for
/// NOT NULL columns, extra columns appended, rows that still miss a value skipped.
///
/// The live column shape is this app's own DDL contract — the schema every
/// container is built from — via [_desktopColumnsInfo]: the restore has no live
/// database handle to ask (ADR 0006 stage C2c2a).
Future<_SqlTable> _stageTable(
  BackupDatabase bak,
  String table,
  String order,
  List<String> warnings, {
  List<String> extra = const <String>[],
}) async {
  final liveColumns = _desktopColumnsInfo(table);
  final bakColumns = (await _columnsOf(bak, table)).toSet();
  for (final column in liveColumns) {
    if (column.notNull &&
        column.defaultSql == null &&
        !bakColumns.contains(column.name) &&
        !extra.contains(column.name)) {
      throw BackupWriteException(
        "The backup's $table table has no ${column.name} column.",
      );
    }
  }
  final shared = liveColumns
      .where((c) => bakColumns.contains(c.name) && !extra.contains(c.name))
      .toList();
  final defaults = <Object?>[];
  for (final column in shared) {
    if (!column.notNull || column.defaultSql == null) {
      defaults.add(null);
      continue;
    }
    final rows = await bak.query('SELECT ${column.defaultSql}');
    defaults.add(rows.isEmpty ? null : rows.first.values.first);
  }
  final out = _SqlTable([...shared.map((c) => c.name), ...extra]);
  var skipped = 0;
  for (final row in await bak.query(
    'SELECT ${_quoted(shared.map((c) => c.name))} FROM ${_sqlName(table)} ORDER BY $order',
  )) {
    final staged = List<Object?>.filled(out.columns.length, null);
    var complete = true;
    for (var i = 0; i < shared.length; i++) {
      var value = row[shared[i].name];
      if (value == null && shared[i].notNull) value = defaults[i];
      if (value == null && shared[i].notNull) {
        complete = false;
        break;
      }
      staged[i] = value;
    }
    if (complete) {
      out.rows.add(staged);
    } else {
      skipped++;
    }
  }
  if (skipped > 0) {
    warnings.add('$skipped invalid rows of $table were skipped.');
  }
  return out;
}

Future<void> _stageProfiles(
  BackupDatabase bak,
  _Staged staged,
  List<String> warnings,
) async {
  await _require(bak, 'groups');
  await _require(bak, 'profiles');
  final groups = await _stageTable(
    bak,
    'groups',
    '`id`',
    warnings,
    extra: const ['display_order'],
  );
  final groupId = groups.index('id');
  final groupIds = <int>{};
  for (final row in groups.rows) {
    groupIds.add(_toId(row[groupId]));
  }

  final tabs = <int, int>{};
  var orphanTabs = 0;
  if (await _hasTable(bak, 'groups_order')) {
    for (final row in await bak.query(
      'SELECT group_id, display_order FROM groups_order ORDER BY display_order, group_id',
    )) {
      final id = row['group_id'];
      final order = row['display_order'];
      if (id == null || order == null) continue;
      final value = _toId(id);
      if (groupIds.contains(value)) {
        tabs.putIfAbsent(value, () => _toId(order));
      } else {
        orphanTabs++;
      }
    }
  }
  if (orphanTabs > 0) {
    warnings.add('$orphanTabs tab positions without a group were dropped.');
  }
  final untabbed = groupIds.where((id) => !tabs.containsKey(id)).toList();
  if (untabbed.isNotEmpty) {
    var next =
        (tabs.values.isEmpty
            ? 0
            : tabs.values.reduce((a, b) => a > b ? a : b)) +
        1;
    for (final id in untabbed) {
      tabs[id] = next++;
    }
    warnings.add(
      '${untabbed.length} groups without a tab position were added at the end.',
    );
  }
  final displayOrder = groups.index('display_order');
  for (final row in groups.rows) {
    row[displayOrder] = tabs[_toId(row[groupId])];
  }
  final tabOrder = tabs.entries.toList()
    ..sort(
      (a, b) => a.value != b.value
          ? a.value.compareTo(b.value)
          : a.key.compareTo(b.key),
    );
  final orderedIds = tabOrder.map((e) => e.key).toList();

  final listed = <int, List<int>>{};
  if ((await _columnsOf(bak, 'groups')).contains('profiles_json')) {
    for (final row in await bak.query('SELECT id, profiles_json FROM groups')) {
      final raw = row['profiles_json'];
      if (raw is! String) continue;
      listed[_toId(row['id'])] = _jsonArrayIds(raw).whereType<int>().toList();
    }
  }

  final profiles = await _stageTable(
    bak,
    'profiles',
    '`id`',
    warnings,
    extra: const ['user_order'],
  );
  final profileId = profiles.index('id');
  final gid = profiles.index('gid');
  var moved = 0;
  var dropped = 0;
  profiles.rows.removeWhere((row) {
    final current = row[gid];
    if (current != null && groupIds.contains(_toId(current))) return false;
    final id = _toId(row[profileId]);
    final target = orderedIds.cast<int?>().firstWhere(
      (candidate) =>
          candidate != null &&
          (listed[candidate] ?? const <int>[]).contains(id),
      orElse: () => orderedIds.isEmpty ? null : orderedIds.first,
    );
    if (target == null) {
      dropped++;
      return true;
    }
    row[gid] = target;
    moved++;
    return false;
  });
  if (moved > 0) {
    warnings.add(
      '$moved profiles whose group is missing were moved to another group.',
    );
  }
  if (dropped > 0) {
    warnings.add('$dropped profiles without any group were skipped.');
  }

  final members = <int, List<int>>{};
  for (final row in profiles.rows) {
    final group = _toId(row[gid]);
    (members[group] ??= <int>[]).add(_toId(row[profileId]));
  }
  final position = <int, int>{};
  var unlisted = 0;
  members.forEach((group, ids) {
    final own = ids.toSet();
    final ordered = <int>{};
    for (final id in (listed[group] ?? const <int>[])) {
      if (own.contains(id)) ordered.add(id);
    }
    final rest = ids.where((id) => !ordered.contains(id)).toList()..sort();
    unlisted += rest.length;
    ordered.addAll(rest);
    var index = 0;
    for (final id in ordered) {
      position[id] = index++;
    }
  });
  if (unlisted > 0) {
    warnings.add(
      '$unlisted profiles missing from their group were added at its end.',
    );
  }
  final userOrder = profiles.index('user_order');
  for (final row in profiles.rows) {
    row[userOrder] = position[_toId(row[profileId])];
  }
  staged.groups = groups;
  staged.profiles = profiles;
}

Future<void> _stageSettings(
  BackupDatabase bak,
  _Staged staged,
  List<String> warnings,
) async {
  // A container whose `settings` table is blank is a container that carries no
  // settings — not "the user has none". Without the table there is nothing to
  // stage, and the caller keeps what the install has; the alternative (an empty
  // staged map) is what wiped a phone's settings on a restore from such a
  // container. An export always writes the derived selection rows, so a real
  // "all settings reset" backup still arrives non-empty.
  if (await _hasTable(bak, 'settings')) {
    final rows = <String, String>{};
    var skipped = 0;
    for (final row in await bak.query('SELECT key, value FROM settings')) {
      final key = row['key'];
      final value = row['value'];
      if (key == null || value == null) {
        skipped++;
        continue;
      }
      rows['$key'] = '$value';
    }
    if (skipped > 0) {
      warnings.add('$skipped invalid rows of settings were skipped.');
    }
    staged.settings = rows.isEmpty ? null : rows;
  } else {
    staged.settings = null;
  }
  // Markers are staged whether or not the settings rows came through: they are
  // their own replacement, and blank markers mean the same thing as blank
  // settings (nothing to apply).
  if (await _hasTable(bak, 'markers')) {
    final markers = await _stageTable(bak, 'markers', '`key`', warnings);
    staged.markers = markers.rows.isEmpty ? null : markers;
  } else {
    staged.markers = null;
  }
}
