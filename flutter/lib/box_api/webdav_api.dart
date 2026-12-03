part of '../box.dart';

extension WebdavApi on BoxController {
  /// The account is one Dart-owned value in the preferences document. The old
  /// Kotlin `webdav.get` channel and the legacy Room fold are both gone; this
  /// just reads the current document. Same `{uri, user, password, fileName}`
  /// shape as before — the password is opened from its Keystore envelope (S10).
  Future<dynamic> webdavGet() async => webDavAccount.read();

  /// Connectivity is pure HTTP (phase 0): the account now comes straight from
  /// [WebDavAccountStore] instead of the old `webdav.get` channel; the
  /// PROPFIND/MKCOL probe runs in Dart (`services/webdav_client.dart`). The
  /// signature and boolean answer are unchanged.
  ///
  /// A stored password this device cannot decrypt (S10: a Keystore reset) reads
  /// as empty; the probe then fails with a 401, so the reason is reported here,
  /// where the user asked for a connection. The diagnostic is already the
  /// sentence to show (`BoxController.describe` passes a String through).
  Future<dynamic> webdavCheck() async {
    final account = await webDavAccount.read();
    final diagnostic = webDavAccount.lastDiagnostic;
    if (diagnostic != null) report(diagnostic);
    return webDavCheck(account);
  }

  /// Writes the account into the preferences document through `preferences.set`.
  /// The reply is the stored account, matching the old `webdav.set` answer.
  Future<dynamic> webdavSet(dynamic value) =>
      webDavAccount.save(value == null ? null : json(value));

  Future<WebDavBackupTransport?> _newWebDavService() => newWebDavBackup();

  /// ADR 0005 phase 4: the WebDAV file protocol moved to Dart
  /// (`services/backup_webdav.dart`). The account and the container bytes are
  /// both Dart-owned now (`backup.create` was deleted from the bridge); listing,
  /// naming, PUT and the `throne_backups.json` index are pure Dart too.
  /// Answers `true` on success, `false` on failure, or the warning text when
  /// the file uploaded but the index did not (the old bool hid that half).
  Future<dynamic> webdavUpload() async {
    final service = await _newWebDavService();
    if (service == null) return false;
    try {
      final envelope = json(await backupCreate());
      final encoded = envelope['thr'];
      if (encoded is! String || encoded.isEmpty) return false;
      final bytes = tolerantBase64Decode(encoded);
      final parts = <String>{
        if (envelope['scope'] != 'profiles') ...{
          partProfiles,
          partRoutes,
          partSettings,
        },
      };
      // `scope == profiles` still exports profiles (BackupExport.Selection always
      // has profiles = true); mirror that for the index metadata.
      if (parts.isEmpty) parts.add(partProfiles);
      final WebDavUploadResult result = await service.upload(bytes, parts);
      if (result.indexError != null) {
        report(result.indexError!);
        return 'The backup file was uploaded, but the index update failed; it may not appear in the restore list.';
      }
      return true;
    } on Object catch (error) {
      report(error);
      return false;
    }
  }

  /// Reads the newest remote backup. Listing, download, integrity checks and
  /// envelope construction are pure Dart (ADR 0005 phase 4).
  ///
  /// S-07: the container is streamed into a staging file (`thrn-webdav-*` in
  /// the system temp) and the envelope names it via `thrPath` — no base64
  /// round trip, no second decode. The restore consumes the file straight off
  /// the disk and deletes it when the restore ends; a read this restore never
  /// starts (the user cancels the scope dialog, the app dies) is swept by the
  /// next [webdavRead], which is the only place that stages a container.
  /// `thr` (base64) stays as the legacy member for hosts/tests that still send
  /// it.
  Future<dynamic> webdavRead() async {
    final service = await _newWebDavService();
    if (service == null) return null;
    Directory? staging;
    try {
      final entries = await service.list();
      // The old Kotlin readWebdav() answered null when the folder had no
      // backups; the page turns that into "No remote backup found".
      if (entries.isEmpty) return null;
      // S-07 test seam: fake-async widget tests cannot drive the real staged
      // file I/O, so they inject the finished envelope directly. Production
      // always takes the streamed path below.
      final stager = webDavRestoreStager;
      if (stager != null) return await stager(entries.first);
      // Production only: sweep containers a restore never consumed before
      // staging a new one.
      await _sweepStaleRestoreStaging();
      staging = await Directory.systemTemp.createTemp('thrn-webdav-');
      final containerFile = await service.stage(entries.first, staging);
      final snapshotPath = '${staging.path}/preview.db';
      final container = await thrnDecodeFromFile(
        containerFile.path,
        databaseTarget: snapshotPath,
      );
      // Best-effort preview for the confirmation count: the staged database is
      // read in place (ffi where a public libsqlite3 exists, the host's SQL
      // handle otherwise — on a stock device an empty preview used to reject
      // every profiles-only restore as "holds no profiles"). The restore
      // re-streams the container into its own staging file, so the preview
      // file is removed as soon as the count is read.
      final profiles = await previewProfileNamesFromDatabase(
        roomSnapshotHost,
        snapshotPath,
      );
      try {
        await File(snapshotPath).delete();
      } on Object {
        // The staging sweep owns leftovers.
      }
      return <String, dynamic>{
        'format': container.version,
        'createdAt': container.createdAt,
        'profiles': profiles,
        // S-07: the staged container file. The restore deletes it when done.
        'thrPath': containerFile.path,
        'ui': container.flroneUi,
      };
    } on Object catch (error) {
      // A failed read removes its whole staging directory — the container it
      // staged is a temp file nobody else may use.
      if (staging != null) {
        try {
          await staging.delete(recursive: true);
        } on Object {
          // The next read's sweep owns leftovers.
        }
      }
      report(error);
      return null;
    }
  }

  /// S-07: removes staging directories a previous WebDAV read left behind —
  /// the user cancelled the restore after [webdavRead] staged its container,
  /// or the process died mid-restore. Only this method stages, so anything
  /// matching the prefix is disposable; the container inside a live restore's
  /// envelope is deleted by the restore itself, never here (one WebDAV read
  /// runs at a time, so a live envelope is never a sweep victim in practice —
  /// and even then the sweep only runs before the next read stages a new one).
  Future<void> _sweepStaleRestoreStaging() async {
    try {
      await for (final dir in Directory.systemTemp.list()) {
        if (dir is Directory && dir.path.contains('thrn-webdav-')) {
          try {
            await dir.delete(recursive: true);
          } on Object {
            // A dir a live restore still holds cannot be removed on some
            // platforms; the next sweep tries again.
          }
        }
      }
    } on Object {
      // No temp directory is not an error worth reporting.
    }
  }
}
