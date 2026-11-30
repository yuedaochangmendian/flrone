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
  /// envelope construction are pure Dart; only the container bytes are handed
  /// to Kotlin `backup.restore` (which decodes `thr` itself). The envelope shape
  /// is identical to `backup.create`/local open, so the page is unchanged.
  Future<dynamic> webdavRead() async {
    final service = await _newWebDavService();
    if (service == null) return null;
    try {
      final entries = await service.list();
      // The old Kotlin readWebdav() answered null when the folder had no
      // backups; the page turns that into "No remote backup found".
      if (entries.isEmpty) return null;
      final bytes = await service.download(entries.first);
      final container = thrnDecode(bytes);
      return <String, dynamic>{
        'format': container.version,
        'createdAt': container.createdAt,
        // Best-effort preview for the confirmation count. The restore itself
        // reads `thr` and needs no profile list; the preview uses the ffi
        // reader where available and falls back to the host's SQL handle on a
        // stock device (where an empty preview used to reject every
        // profiles-only restore as "holds no profiles").
        'profiles': await previewProfileNames(
          roomSnapshotHost,
          container.database,
        ),
        'thr': base64Encode(bytes),
        'ui': container.flroneUi,
      };
    } on Object catch (error) {
      report(error);
      return null;
    }
  }
}
