part of '../box.dart';

extension DataApi on BoxController {
  Future<dynamic> dataPath() => call('data.path');

  /// The production [BackupEnvironmentFactory] bound to this controller.
  Future<BackupEnvironment> resolveBackupEnvironment() async {
    final reply = json(await dataPath());
    final ui = reply['backupUi'] is Map
        ? json(reply['backupUi'])
        : <String, dynamic>{};

    return BackupEnvironment(
      documentsDir: documentsDirFromReply(reply),
      appVersion: '${reply['appVersion'] ?? version}',
      deviceId: '${reply['deviceId'] ?? ''}',
      deviceName: '${reply['deviceName'] ?? ''}',
      defaultGroupName: '${reply['defaultGroupName'] ?? 'Default'}',
      preferences:
          ui['preferences'] is Map
                ? json(ui['preferences'])
                : <String, Object?>{...preferences}
            ..remove('webdavAccount'),
      // ADR 0005: profiles/groups are Dart-owned; backups must export the
      // document, not the unwritten Room tables. ADR 0006 stage B: a restore
      // replaces the document directly (the staged rows' only sink), so the UI
      // sees the new catalog with no Room round-trip.
      // D-03: "no document" (a fresh install, no profiles.json) and "an
      // unreadable document" must not collapse into the same null — the old
      // closure turned a corrupt profiles.json into empty profiles/groups
      // tables under parts.profiles=true, and restoring that container wiped
      // the target's catalog. A missing file stays null (a legitimate empty
      // catalog backup, parts.profiles=false since the D-03 create side); an
      // unreadable one fails the export.
      profileDocument: () async {
        final store = await configurationStore.store();
        if (!await store.exists()) return null;
        return await store.document;
      },
      applyRestoredProfiles: (document) async {
        // S6: a backup restore is a whole-document write; it goes through the
        // owner like every other structural write. Encode the ProfilesDocument
        // to its JSON rows so the isolate/channel hop stays plain maps.
        await relayDocument('applyRestoredProfiles', <String, dynamic>{
          'document': document.toJson(),
        });
      },
      // P14/Android: the host owns the framework SQLite and the settings/
      // markers documents, where dart:ffi cannot load SQLite. These seams are
      // always wired; the writer falls back to ffi for the container on
      // desktop/CI (where Sqlite.open() works) and only uses the host when it
      // must. ADR 0006 stage C2c2a: the backup data plane no longer reads or
      // writes Room — settings/markers go through their documents.
      settingsSnapshot: () => roomSnapshotHost.settingsSnapshot(),
      markersSnapshot: () => roomSnapshotHost.markersSnapshot(),
      restoreSettings: (request) => roomSnapshotHost.restoreSettings(
        settings: request.settings,
        fromAndroid: request.fromAndroid,
        restoredProfiles: request.restoredProfiles,
        groupIds: request.groupIds,
        profileIds: request.profileIds,
      ),
      restoreMarkers: (rows) => roomSnapshotHost.restoreMarkers(rows),
      // The restore's route replace goes through the kernel's
      // `restoreRouteObject` action when a bus is attached: Go's validator and
      // writer serialise it against concurrent saves and bump the document
      // revision the same way the editor path does. The closure answers null
      // ONLY when no bus is attached here (desktop/CI, kernel not started) —
      // D-02: the restore writer treats that null as the documented "write the
      // route document directly" fallback and reports it, instead of silently
      // skipping the routes behind a "Restore complete".
      restoreRouteObject: (rows) async {
        final invoker = kernel.attached;
        if (invoker == null) return null;
        if (rows.isEmpty) {
          throw const FormatException('The backup carries no route object.');
        }
        final raw = rows.first['json'];
        if (raw is! String || raw.isEmpty) {
          throw const FormatException(
            'The backup carries no native route object.',
          );
        }
        final decoded = jsonDecode(raw);
        if (decoded is! Map) {
          throw const FormatException(
            'The backup route object is not a JSON object.',
          );
        }
        final payload = <String, dynamic>{};
        final profiles = decoded['profiles'];
        if (profiles is List) {
          if (profiles.isEmpty) {
            throw const FormatException(
              'The backup route object has no profiles.',
            );
          }
          // A v2 library: send every profile so a restore replaces the whole
          // library, not just the active table.
          payload['profiles'] = profiles;
          final name = decoded['name'];
          if (name != null) payload['name'] = name;
        } else {
          // An old container's v1 envelope: preserve the legacy wire form.
          final route = decoded['route'];
          if (route is! Map) {
            throw const FormatException(
              'The backup route object carries no route or profiles.',
            );
          }
          payload['route'] = route;
        }
        return invoker.invoke<Object?>(
          ActionMethod.restoreRouteObject,
          data: payload,
        );
      },
    );
  }

  /// Attaches the documents directory on the host and publishes host facts.
  ///
  /// ADR 0005 phase 3: the routing screen used to need a one-time seed of the
  /// kernel's route documents from Room. That legacy chain is retired — a missing
  /// document is an empty document and Go self-seeds the Default profile — so the
  /// call now only mounts the host's read-only views and publishes host facts
  /// (e.g. `battery_exempt`) that Go's settingsWire reads. No return value is
  /// consumed; earlier versions answered a `seeded` flag nobody used.
  Future<void> dataSeedDocuments() async {
    await call('data.documents');
  }
}

/// Kernel-side log reading (LogsApi).
///
/// Two streams exist and both are answered by the host:
///  * `logs.visible` — sing-box's own log tail (`FlroneLogs`, polled).
///  * `logs.logcat.visible` — the Android logcat ring (`FlroneLogcat`), which is where
///    Kotlin-and-native problems show up. Nothing consumed it until now, so the whole
///    native path ran without a way to read it from the app.
///
/// Visibility is reference-counted through `BoxData`, so one page request per screen
/// (see [BoxDataSubscription]) and the host starts/stops sampling on the transition.
