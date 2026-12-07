// Part of `backup_write.dart`: the restore orchestration and rollback path.
part of '../backup_write.dart';

// ---------------------------------------------------------------------------
// restore: THRN -> staged rows -> the live documents

/// The parts to restore. Mirrors `BackupRestore.Choice`.
class RestoreChoice {
  const RestoreChoice({
    required this.profiles,
    required this.routes,
    required this.settings,
  });

  final bool profiles;
  final bool routes;
  final bool settings;

  bool get any => profiles || routes || settings;
}

class _ColumnInfo {
  const _ColumnInfo(this.name, this.notNull, this.defaultSql);
  final String name;
  final bool notNull;
  final String? defaultSql;
}

/// Result of a restore: the warnings the native bridge used to emit, and the
/// UI documents the container carried.
class RestoreResult {
  const RestoreResult(this.warnings, this.ui);
  final List<String> warnings;
  final Map<String, Object?> ui;
}

/// Restores a staged envelope into the live documents: profiles/groups into the
/// Dart document, routes into the kernel's route documents, settings/markers
/// into the host's documents.
///
/// The container is given either as decoded bytes ([bytes], the legacy
/// in-memory shape the base64 envelope still feeds) or as a file on disk
/// ([containerPath], S-07: the WebDAV download and a host-staged `.thrbackup`
/// are consumed straight off the disk — the `database` entry is streamed into
/// this restore's staging file and never buffered whole). Exactly one of the
/// two must be given. [scope] and [strategy] keep the same semantics as
/// `FlroneBackup.restore`. [env] supplies the document directory
/// (derived from [BackupEnvironment.databasePath]) and the document sinks. No
/// live database is opened (ADR 0006 stage C2c2a).
///
/// Every document a restore can overwrite — profiles, routes, settings,
/// markers and the three UI documents (`applyUi`, scope `all`) — is captured
/// BEFORE the first write. Any failure in any later step rolls them all back,
/// so the caller never observes a half-applied restore and the "Restore
/// complete" dialog is only shown after every section committed. A rollback
/// failure is appended to the thrown [BackupWriteException] instead of being
/// swallowed, so the caller can tell a clean rollback from a partial one. The
/// UI documents ride the same host snapshot as settings/markers; when the host
/// cannot snapshot them (a harness without the op none of the writers has),
/// the four data-plane documents still roll back.
Future<RestoreResult> restoreBackup({
  required BackupEnvironment env,
  List<int>? bytes,
  String? containerPath,
  required String scope,
  required String strategy,
  Sqlite? sqlite,

  /// Root for the staged container. Defaults to the system temp dir; tests
  /// pass a private directory so a parallel suite cannot see each other's
  /// `thrn-restore-*` staging dirs.
  Directory? stagingRoot,
  Future<BackupDatabase?> Function(
    String path, {
    bool readOnly,
    Sqlite? sqlite,
    RoomSnapshotHost? host,
  })?
  open,
  RoomSnapshotHost? host,
  void Function()? refresh,
  Future<void> Function(Map<String, Object?> ui)? applyUi,
}) async {
  if ((bytes == null) == (containerPath == null)) {
    throw ArgumentError(
      'restoreBackup takes exactly one of bytes / containerPath',
    );
  }
  final opener = open ?? BackupDatabase.open;
  final useHost = (sqlite ?? resolveBackupSqlite()) == null && host != null;
  final effectiveHost = useHost ? host : null;
  BackupDatabase? bak;
  Directory? dir;
  Completer<void>? gate;
  final warnings = <String>[];
  try {
    // PR-01: the staged container lives INSIDE this try, so every early throw
    // below — the journal gate included — still reaches the finally that
    // removes it. It used to be created before the heal, so a restore refused
    // over an unhealed journal left one `thrn-restore-*` directory holding the
    // backup database on disk on every retry.
    // One restore at a time (see `_beginBackupWrite`): every section and the
    // journal are shared state, so a second restore would heal this one's
    // in-flight before-images and the next failure would then roll them back
    // over the second restore's committed result.
    gate = await _beginBackupWrite();
    dir = await (stagingRoot ?? Directory.systemTemp).createTemp(
      'thrn-restore-',
    );
    final stagedPath = '${dir.path}/restore.db';
    final ThrnContainer container;
    if (containerPath != null) {
      // S-07: the container file is decoded in place — the database entry
      // streams into this restore's staging file, so the peak memory stays at
      // one chunk instead of container + base64 + decode. The staged file is
      // deleted with the temp directory below, on every outcome.
      container = await thrnDecodeFromFile(
        containerPath,
        databaseTarget: stagedPath,
      );
    } else {
      container = thrnDecode(bytes!);
      final embedded = container.database;
      if (embedded == null || embedded.isEmpty) {
        throw const BackupWriteException('This backup has no database entry');
      }
      if (effectiveHost != null) {
        await effectiveHost.writeBytes(stagedPath, embedded);
      } else {
        File(stagedPath).writeAsBytesSync(embedded);
      }
    }
    if (!container.hasDatabase) {
      throw const BackupWriteException('This backup has no database entry');
    }
    final available = thrnPartsFromMeta(
      container.version,
      container.meta,
      container.keys,
    );
    final allParts = scope != 'profiles';
    final choice = RestoreChoice(
      profiles: available.profiles,
      routes: available.routes && allParts && strategy == 'Override',
      settings: available.settings && allParts,
    );
    if (!choice.any) {
      throw const BackupWriteException(
        'This backup holds nothing Throne can restore',
      );
    }
    // Refuse before any write when the profiles part has nowhere to go. The
    // document is the live copy, so "commit the routes and skip the document"
    // would leave the restore half applied and the old catalog on screen
    // (ADR 0006 stage B).
    final applyProfiles = choice.profiles ? env.applyRestoredProfiles : null;
    if (choice.profiles && applyProfiles == null) {
      throw const BackupWriteException(
        'This install cannot write the configuration document, so the restore '
        'was not applied. Nothing was changed.',
      );
    }
    // D-08: heal an interrupted previous restore before this one starts — its
    // journal holds the before-images of the Dart-owned documents. A healed
    // state is reported, so a user re-running the restore knows why the catalog
    // looked mixed. BK-1: when the heal could not put a document back, the
    // journal is kept and this restore refuses to start — starting would
    // overwrite the only copy of the before-images with the current (still
    // mixed) state, so the retry the journal exists for would be lost.
    final healed = await RestoreJournal.rollBackIfPending(
      databasePath: env.databasePath,
      applyProfiles: env.applyRestoredProfiles,
    );
    if (healed.note != null) warnings.add(healed.note!);
    if (healed.incomplete) {
      throw BackupWriteException(
        '${healed.note} This restore was not started; run it again to retry '
        'healing the interrupted one first.',
      );
    }
    bak = await opener(
      stagedPath,
      readOnly: false,
      sqlite: sqlite,
      host: effectiveHost,
    );
    if (bak == null) {
      throw const BackupWriteException('The backup database cannot be opened');
    }
    final staged = await _stage(bak, choice, warnings);
    // The route document is only a restore target when the container carries
    // the table and the choice asked for it; recording that here keeps the
    // journal and the failure rollback from reverting a document this restore
    // never writes (`choice.routes` is false for a profiles-only scope and for
    // the "Compatible" strategy).
    final writesRoutes =
        choice.routes &&
        staged.routeObject != null &&
        _tableToMaps(staged.routeObject).isNotEmpty;
    // Capture every document that any later step may overwrite BEFORE the first
    // write. Nothing below starts committing until the snapshots exist, so a
    // failure in a snapshot read leaves every live document untouched. The
    // host capture covers settings/markers as raw bytes and the three UI
    // documents as the bridge's raw JSON strings; profiles/routes are captured
    // through their own writers.
    ProfilesDocument? previous;
    if (choice.profiles) {
      try {
        previous = await env.profileDocument?.call();
      } on Object catch (error) {
        throw BackupWriteException(
          'The current configuration document could not be read, so nothing '
          'was restored: $error',
        );
      }
    }
    RouteDocumentsSnapshot? routesBefore;
    if (choice.routes || choice.profiles) {
      try {
        routesBefore = await _snapshotRouteDocumentsOffUi(env.databasePath);
      } on Object catch (error) {
        throw BackupWriteException(
          'The current route documents could not be read, so nothing was '
          'restored: $error',
        );
      }
    }
    HostDocumentsSnapshot? hostBefore;
    if (effectiveHost != null &&
        (choice.profiles ||
            choice.routes ||
            choice.settings ||
            applyUi != null)) {
      try {
        hostBefore = await effectiveHost.snapshotDocuments();
      } on Object catch (error) {
        throw BackupWriteException(
          'The current settings documents could not be read, so nothing was '
          'restored: $error',
        );
      }
    }

    ProfilesDocument? restored;
    final ui = backupUiDocument(container.flroneUi);
    // D-08: the journal goes down before the first document write and comes
    // off only after every section committed. A process kill between sections
    // leaves it behind, and the next restore heals from its before-images.
    RestoreJournal.start(
      databasePath: env.databasePath,
      profilesPlanned: choice.profiles,
      profilesBefore: previous == null ? null : jsonEncode(previous.toJson()),
      // No route before-image when this restore does not write routes: the
      // heal must not revert a document the restore never touched.
      routesBefore: writesRoutes ? routesBefore?.contents : null,
    );
    try {
      // ADR 0006 stage B: the staged rows go straight into the document — the
      // one file, one writer the app reads — with no database hop. `replaceAll`
      // writes a temp file and renames it, so the document is replaced
      // all-or-nothing.
      if (choice.profiles) {
        restored = _documentFromStaged(staged, choice, env.defaultGroupName);
        try {
          await applyProfiles!(restored);
        } on Object catch (error) {
          throw BackupWriteException(
            'The configuration document could not be written, so nothing was '
            'restored: $error',
          );
        }
        RestoreJournal.advance(env.databasePath, RestoreJournal.profilesPhase);
      }
      // ADR 0006 stage C2c2a: settings and markers leave through the host's
      // document writers, one call each. The selection repair rides
      // `settings.restore`, fed with the ids of the catalog this restore leaves
      // behind (the restored document, or the surviving one).
      if (choice.profiles || choice.routes || choice.settings) {
        final restoreSettings = env.restoreSettings;
        if (restoreSettings == null) {
          throw const BackupWriteException(
            'This install cannot commit the restored settings, so nothing '
            'was restored.',
          );
        }
        warnings.addAll(
          await restoreSettings(
            SettingsRestore(
              // S-02: security-sensitive settings never travel from a
              // container; this device keeps its own values and the dropped
              // keys are reported.
              settings: _denySensitiveSettings(staged.settings, warnings),
              fromAndroid: container.isAndroid,
              restoredProfiles: choice.profiles,
              groupIds: await _selectionGroupIds(choice, restored, env),
              profileIds: await _selectionProfileIds(choice, restored, env),
            ),
          ),
        );
      }
      if (choice.settings && staged.markers != null) {
        final restoreMarkers = env.restoreMarkers;
        if (restoreMarkers == null) {
          throw const BackupWriteException(
            'This install cannot commit the restored markers, so nothing '
            'was restored.',
          );
        }
        await restoreMarkers(_tableToMaps(staged.markers));
      }
      RestoreJournal.advance(env.databasePath, RestoreJournal.settingsPhase);

      // ADR 0002 phase 3c: the store the app reads after a restore is the
      // kernel's global route document, not a database table. The document
      // replace below is the only route write. A failure here reaches the
      // catch: the snapshot taken above puts the previous file back.
      if (writesRoutes) {
        // The one-row table carries the native route object. A table that is
        // absent (a pre-t25 backup) leaves the live document alone; the
        // retired global_route_rules table is never read or migrated.
        final routeObject = _tableToMaps(staged.routeObject!);
        final override = restoreRouteObjectOverride;
        if (override != null) {
          // Test seam: fail the route write after settings/markers were
          // applied so the four-document rollback is reachable.
          await override(env.databasePath, routeObject);
        } else if (env.restoreRouteObject != null) {
          // The kernel path: Go's validator normalises the object, serialises
          // against concurrent saves under routeStoreMu and bumps the
          // revision, so an editor snapshot older than this restore is
          // refused by the save path instead of overwriting the restored
          // document.
          final reply = await env.restoreRouteObject!(routeObject);
          if (reply == null) {
            // D-02: the closure answers null only when the kernel bus was
            // down at call time. That used to fall through as a silent skip
            // behind a "Restore complete" — the route document was never
            // written. With the bus down there is no running Go writer to
            // race, so the documented direct file write is safe, and the
            // fallback is reported instead of hidden.
            warnings.add(
              'The kernel action bus was unavailable; the route document '
              'was written directly.',
            );
            await _restoreRouteObjectOffUi(env.databasePath, routeObject);
          }
        } else {
          // No kernel bus (desktop/CI harness, test fixture): the direct
          // file write — the pre-kernel path. It keeps the same atomic
          // temp+rename and revision bump; what it cannot do is serialise
          // against a running kernel's saves, which is why the kernel path
          // is preferred wherever a bus exists. This fallback is deliberate
          // and stays: the harness has no libthrone to invoke.
          await _restoreRouteObjectOffUi(env.databasePath, routeObject);
        }
      }

      // BK-2: the route write is the last document write before the UI
      // documents, so recording it is what lets a later heal tell "the routes
      // are restore-written" from "the routes were never touched".
      RestoreJournal.advance(env.databasePath, RestoreJournal.routesPhase);

      if (scope == 'all' && applyUi != null) {
        await applyUi(ui);
      }
      RestoreJournal.advance(env.databasePath, RestoreJournal.uiPhase);
    } on Object catch (error) {
      // Symmetric rollback: every section written above is put back here, so a
      // failure can never leave new settings/markers over old profiles/routes
      // (or the reverse). A failed rollback is reported in the error text — the
      // caller never sees a "Restore complete" for a partially applied restore.
      final notes = <String>[];
      if (hostBefore != null) {
        notes.add(await _restoreHostSnapshot(effectiveHost!, hostBefore));
      }
      if (writesRoutes && routesBefore != null) {
        notes.add(
          await _restoreRouteSnapshotOffUi(env.databasePath, routesBefore),
        );
      }
      if (choice.profiles) {
        notes.add(await _rollbackProfiles(applyProfiles!, previous));
      }
      throw BackupWriteException(
        '${_restoreErrorText(error)}${notes.join(' ')}'
        // D-08: the journal survives a failed restore, so the next restore
        // (or export) re-applies the before-images and heals anything the
        // catch could not roll back — including a process kill inside this
        // rollback.
        '${RestoreJournal.exists(env.databasePath) ? ' The restore journal will heal any remaining inconsistency on the next restore.' : ''}',
      );
    }
    // The restore committed: the journal's job is done.
    RestoreJournal.finish(env.databasePath);
    // A refresh is a UI notification, not a data step: a listener failure must
    // not undo a committed restore.
    refresh?.call();
    return RestoreResult(List<String>.unmodifiable(warnings), ui);
  } finally {
    await bak?.close();
    final staged = dir;
    if (staged != null) {
      try {
        staged.deleteSync(recursive: true);
      } on Object {
        // best-effort cleanup
      }
    }
    _endBackupWrite(gate);
  }
}

/// The message of a restore failure without the exception wrapper: the
/// rollback notes are appended to it, and prefixing them with
/// `BackupWriteException: ` a second time would read as two failures.
String _restoreErrorText(Object error) =>
    error is BackupWriteException ? error.message : '$error';

/// Puts the pre-restore configuration document back after a later restore step
/// failed, and describes the outcome for the error message (a leading newline
/// plus the notes, so the original reason stays the first line).
///
/// [previous] is the document captured before the restore's own write. A null
/// value cannot be rolled back: the atomic apply path
/// (`ConfigurationStore.replaceAll` in production) replaces a document, it cannot
/// delete one, and the production reader reports null only when the file does
/// not exist (a fresh install). Staying silent about that would leave
/// exactly the half-applied state this rollback exists to prevent, so the note
/// says the restored catalog is still in place.
Future<String> _rollbackProfiles(
  Future<void> Function(ProfilesDocument doc) applyProfiles,
  ProfilesDocument? previous,
) async {
  if (previous == null) {
    return 'The configuration document did not exist before this restore, '
        'so it cannot be made absent again: the restored catalog is still in '
        'place.';
  }
  try {
    await applyProfiles(previous);
    return 'The previous configuration document was restored.';
  } on Object catch (error) {
    return 'The previous configuration document could not be restored '
        '($error); the restored catalog is still in place.';
  }
}

/// Puts the host's raw settings/markers documents back after any later restore
/// step failed. Never throws: a rollback failure is part of the error text, so
/// the original reason remains the first thing the caller reads.
Future<String> _restoreHostSnapshot(
  RoomSnapshotHost host,
  HostDocumentsSnapshot snapshot,
) async {
  try {
    return await host.restoreDocuments(snapshot);
  } on Object catch (error) {
    return 'The previous settings documents could not be restored ($error); '
        'the restored ones are still in place.';
  }
}

/// S-02: strips the security-sensitive settings from a container's settings
/// block before it reaches the host's merge. Returns the filtered map (null
/// stays null) and reports every dropped key, so the restore result tells the
/// user which settings kept this device's values.
Map<String, String>? _denySensitiveSettings(
  Map<String, String>? settings,
  List<String> warnings,
) {
  if (settings == null) return null;
  final dropped =
      backupSensitiveSettingKeys.where(settings.containsKey).toList()..sort();
  if (dropped.isEmpty) return settings;
  warnings.add(
    'This device kept its own values for the security-sensitive settings '
    '${dropped.join(', ')}.',
  );
  return <String, String>{
    for (final entry in settings.entries)
      if (!backupSensitiveSettingKeys.contains(entry.key))
        entry.key: entry.value,
  };
}

// ---------------------------------------------------------------------------
// selection repair inputs (the host merges them; no live database is read)

Future<List<int>?> _selectionGroupIds(
  RestoreChoice choice,
  ProfilesDocument? restored,
  BackupEnvironment env,
) async {
  final doc = choice.profiles ? restored : await _currentDocument(env);
  if (doc == null) return null;
  return _restoredGroupOrder(doc);
}

Future<List<int>?> _selectionProfileIds(
  RestoreChoice choice,
  ProfilesDocument? restored,
  BackupEnvironment env,
) async {
  final doc = choice.profiles ? restored : await _currentDocument(env);
  if (doc == null) return null;
  return doc.profiles.map((p) => p.id).toList();
}

/// The surviving profiles document, or null when this install has none yet
/// (a fresh install). A read failure is treated as "no catalog to repair
/// against": the restore itself does not depend on it.
Future<ProfilesDocument?> _currentDocument(BackupEnvironment env) async {
  try {
    return await env.profileDocument?.call();
  } on Object {
    return null;
  }
}

/// The restored groups' ids in tab order (display order, then id) — the order
/// the selection always used (`ORDER BY display_order, id`).
List<int> _restoredGroupOrder(ProfilesDocument doc) =>
    (List<ConfigurationRow>.from(doc.groups)..sort(
          (a, b) => a.displayOrder != b.displayOrder
              ? a.displayOrder.compareTo(b.displayOrder)
              : a.id.compareTo(b.id),
        ))
        .map((g) => g.id)
        .toList();

/// The profiles document rebuilt **straight from the staged rows** — the one
/// builder both restore paths share (ADR 0006 stage B). Room's profile/group
/// tables are never touched (stage C2c2a removed the last write).
///
/// Carries the restore semantics the old database commit used to own:
/// * a default group when the backup has none (never zero groups), named from
///   the environment's localised default;
/// * on a restore without routes, the groups' `route_id` clears — the routes
///   they name were not restored.
ProfilesDocument _documentFromStaged(
  _Staged staged,
  RestoreChoice choice,
  String defaultGroupName,
) {
  final doc = _documentFromRows(
    _tableToMaps(staged.profiles),
    _tableToMaps(staged.groups),
    staged,
  );
  if (doc.groups.isEmpty) {
    // id >= 1: ConfigurationStore treats id 0 as invalid, and an empty backup still
    // needs a group for its (possibly empty) profile set to live in.
    final id = doc.nextGroupId <= 0 ? 1 : doc.nextGroupId;
    return ProfilesDocument(
      nextProfileId: doc.nextProfileId,
      nextGroupId: id + 1,
      profiles: doc.profiles,
      groups: [
        ConfigurationRow(id: id, name: defaultGroupName, displayOrder: 1),
      ],
    );
  }
  if (choice.profiles && !choice.routes) {
    final groups = [
      for (final g in doc.groups) g.routeId == -1 ? g : g.copyWith(routeId: -1),
    ];
    return ProfilesDocument(
      nextProfileId: doc.nextProfileId,
      nextGroupId: doc.nextGroupId,
      profiles: doc.profiles,
      groups: groups,
    );
  }
  return doc;
}

/// The row→model mapping [_documentFromStaged] applies to the staged rows
/// (column-keyed maps — the shape both the container's tables and the host
/// replies share).
ProfilesDocument _documentFromRows(
  List<SqlRow> profileRows,
  List<SqlRow> groupRows,
  _Staged staged,
) {
  final profiles = <NodeRow>[];
  for (final row in profileRows) {
    profiles.add(
      NodeRow(
        id: _toId(row['id']),
        type: '${row['type'] ?? ''}',
        name: row['name'] as String?,
        gid: _toId(row['gid']),
        userOrder: _toId(row['user_order']),
        latency: _toId(row['latency']),
        latencyAt: _toId(row['latency_at']),
        dlSpeed: row['dl_speed'] as String?,
        ulSpeed: row['ul_speed'] as String?,
        testCountry: row['test_country'] as String?,
        ipOut: row['ip_out'] as String?,
        outboundJson: '${row['outbound_json'] ?? ''}',
        rx: _toId(row['traffic_dl']),
        tx: _toId(row['traffic_up']),
        testError: row['test_error'] as String?,
      ),
    );
  }
  final groups = <ConfigurationRow>[];
  for (final row in groupRows) {
    groups.add(
      ConfigurationRow(
        id: _toId(row['id']),
        archive: _isTrue(row['archive']),
        skipAutoUpdate: _isTrue(row['skip_auto_update']),
        name: '${row['name'] ?? ''}',
        url: '${row['url'] ?? ''}',
        info: '${row['info'] ?? ''}',
        subLastUpdate: _toId(row['sub_last_update']),
        frontProxyId: row['front_proxy_id'] == null
            ? -1
            : _toId(row['front_proxy_id']),
        landingProxyId: row['landing_proxy_id'] == null
            ? -1
            : _toId(row['landing_proxy_id']),
        columnWidthJson: '${row['column_width_json'] ?? ''}',
        scrollLastProfile: row['scroll_last_profile'] == null
            ? -1
            : _toId(row['scroll_last_profile']),
        autoClearUnavailable: _isTrue(row['auto_clear_unavailable']),
        testSortBy: _toId(row['test_sort_by']),
        trafficSortBy: _toId(row['traffic_sort_by']),
        testItemsToShow: _toId(row['test_items_to_show']),
        typeSortBy: _toId(row['type_sort_by']),
        subOptionsJson: '${row['sub_options_json'] ?? '{}'}',
        subMetadataJson: '${row['sub_metadata_json'] ?? '{}'}',
        sortMethod: _toId(row['sort_method']),
        sortDescending: _isTrue(row['sort_descending']),
        displayOrder: _toId(row['display_order']),
        routeId: row['route_id'] == null ? -1 : _toId(row['route_id']),
        importSubRoute: _isTrue(row['import_sub_route']),
      ),
    );
  }
  final nextP = [
    staged.counters['profiles'] ?? 0,
    if (profiles.isNotEmpty)
      profiles.map((p) => p.id).reduce((a, b) => a > b ? a : b) + 1,
  ].reduce((a, b) => a > b ? a : b);
  final nextG = [
    staged.counters['groups'] ?? 0,
    if (groups.isNotEmpty)
      groups.map((g) => g.id).reduce((a, b) => a > b ? a : b) + 1,
  ].reduce((a, b) => a > b ? a : b);
  return ProfilesDocument(
    nextProfileId: nextP,
    nextGroupId: nextG,
    profiles: profiles,
    groups: groups,
  );
}
