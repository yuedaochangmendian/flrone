// The kernel-owned global route document (ADR 0002 phase 3c): `<documents>/global_route_rules.json`,
// one versioned envelope (`{version, name, rows, revision}`), rows keyed by the Room column names
// the one-time migration copied verbatim. Schema version 2 carries a monotonic `revision` that
// guards incremental saves; version 1 files are read as revision 0. The Go kernel is the everyday
// writer (`route_store.go`'s writeDocument: temp file, flush, rename). There is a single global
// rule table — the old per-profile route documents are gone with the profile UI.
//
// A backup restore is the one privileged writer outside the kernel — the same class of
// operation as `RoomToJsonMigration.seed` and `ConfigurationStore.replaceAll`: a whole-set
// replace, never a merge. This module owns that replace so the restore path stops channelling
// routes through Room's tables. It also owns the pre-replace snapshot the restore puts back
// when the replace itself, or a later step, fails.
//
// Reading and writing here are plain file I/O: the kernel re-reads per action and its cache
// keys on mtime+length, so a replacement invalidates both by construction.

import 'dart:convert';
import 'dart:io';

/// The one route table the backup carries. Older containers used per-profile
/// route documents; that format is no longer supported — a container without
/// `global_route_rules.json` has no routes.
const routeDocumentTables = ['global_route_rules'];

/// How many times a whole-set replace re-stages its payload when the document's
/// revision moves under it (the kernel saved while the restore was writing).
const _revisionPublishAttempts = 3;

/// Test seam (D-10): called after a payload is staged and before the target's
/// revision is re-read, so a test can model the kernel publishing a newer
/// revision in exactly that window. Production leaves this null.
void Function(String table)? routeDocumentBeforePublish;

/// A pre-replace capture of the route document: the raw file content, or
/// `null` where the document did not exist. [RouteDocuments.restoreSnapshot]
/// puts it back; [hadDocuments] distinguishes "nothing was there" from "an
/// empty document was".
class RouteDocumentsSnapshot {
  const RouteDocumentsSnapshot(this.contents);

  final Map<String, String?> contents;

  bool get hadDocuments => contents.values.any((raw) => raw != null);
}

class RouteDocuments {
  RouteDocuments(this.dir);

  /// `<filesDir>/documents`, the directory the host names in `data.path`.
  final Directory dir;

  File _file(String table) =>
      File('${dir.path}${Platform.pathSeparator}$table.json');

  /// The marker the migration seeder also uses: the presence of the global
  /// route document means the hand-over ran and the kernel owns the routes.
  /// Legacy per-profile route documents are ignored.
  bool get established =>
      routeDocumentTables.any((table) => _file(table).existsSync());

  /// The global document, or null on a pre-migration install (no document yet).
  Map<String, List<Map<String, Object?>>>? readAll() {
    if (!established) return null;
    return {for (final table in routeDocumentTables) table: readTable(table)};
  }

  /// The rows of the document; a missing file is an empty set (the kernel's
  /// readDocument answers the same).
  List<Map<String, Object?>> readTable(String table) {
    final file = _file(table);
    if (!file.existsSync()) return const [];
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) return const [];
    final rows = decoded['rows'];
    return [
      if (rows is List)
        for (final row in rows)
          if (row is Map) Map<String, Object?>.from(row),
    ];
  }

  /// The document's revision (0 for a missing or v1 file). The Go increment
  /// client uses this as its optimistic-concurrency base, so any write that
  /// bypasses the kernel must move it forward or a later patch would be
  /// accepted against rows the writer never saw.
  int readRevision(String table) {
    final file = _file(table);
    if (!file.existsSync()) return 0;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map) return 0;
    final revision = decoded['revision'];
    if (revision is num) return revision.toInt();
    // A string spelling from a hand-edited file is tolerated, like Go's
    // rowInt64; an unparseable value is treated as an old (v1) document.
    if (revision is String) return int.tryParse(revision) ?? 0;
    return 0;
  }

  /// Replaces the document atomically: temp file, flush, rename — the exact
  /// discipline of Go's `writeDocument`, so a crash mid-write leaves the
  /// previous file intact. [revision] is written verbatim; callers that change
  /// the rows normally leave it null and let the publish decide.
  ///
  /// WS-P2-09 (D-10): with no explicit [revision], the value is decided at
  /// *publish* time, not at call time. This document's everyday writer is the Go
  /// kernel, which shares no lock with this process, so a base read before a
  /// staged payload is written can be stale by the time the rename lands: the
  /// restore would then reuse the revision the kernel just wrote, and an editor
  /// holding that revision would get its patch accepted over rows it never saw.
  /// The payload is therefore staged first and the target's revision re-read
  /// right before the rename; a moved base re-stages on the newer one. The one
  /// window this cannot close (a kernel write between the last re-read and the
  /// rename) is registered in `docs/atomic-write-protocol.md` §5.2.
  void writeTable(
    String table,
    List<Map<String, Object?>> rows, {
    int? revision,
  }) {
    if (revision != null) {
      // An explicit revision is the caller's decision (a rollback puts the
      // previous bytes back verbatim): stage and publish it as given.
      _writePayload(table, _payload(table, rows, revision));
      return;
    }
    var base = readRevision(table);
    for (var attempt = 0; attempt < _revisionPublishAttempts; attempt++) {
      final staged = _stage(table, _payload(table, rows, base + 1));
      routeDocumentBeforePublish?.call(table);
      final current = readRevision(table);
      if (current != base) {
        // The document moved while this payload was staged: publishing it now
        // would reuse a revision already on disk. Re-stage on the newer base.
        if (staged.existsSync()) staged.deleteSync();
        base = current;
        continue;
      }
      _commit(table, staged);
      return;
    }
    // A writer that keeps moving the document is the kernel working through
    // saves. Land the restore on the freshest base visible here instead of
    // refusing a whole-set replace the user asked for; the §5.2 window is the
    // same one the loop above narrows, not a new one.
    _writePayload(table, _payload(table, rows, readRevision(table) + 1));
  }

  String _payload(
    String table,
    List<Map<String, Object?>> rows,
    int revision,
  ) => jsonEncode({
    'version': 2,
    'name': table,
    'rows': rows,
    'revision': revision,
  });

  /// Captures the document exactly as the kernel left it — raw text, not rows,
  /// so a rollback puts back every column this build does not understand and
  /// a file that did not exist stays absent.
  RouteDocumentsSnapshot snapshot() => RouteDocumentsSnapshot({
    for (final table in routeDocumentTables) table: _readRaw(table),
  });

  String? _readRaw(String table) {
    final file = _file(table);
    return file.existsSync() ? file.readAsStringSync() : null;
  }

  /// Puts [snapshot] back after a step following the replace failed, and
  /// returns the note the restore appends to its error text. Never throws: the
  /// original failure is what the user must read first.
  String restoreSnapshot(RouteDocumentsSnapshot snapshot) {
    try {
      return restoreSnapshotOrThrow(snapshot);
    } on Object catch (error) {
      return 'The previous route document could not be restored ($error); '
          'the restored routes are still in place.';
    }
  }

  /// [restoreSnapshot] without the failure swallow (BK-1): the restore journal
  /// has to tell "the document was put back" from "it could not be", because
  /// only the failed case keeps the journal for a retry. Still returns the
  /// success note the restore's error text carries.
  String restoreSnapshotOrThrow(RouteDocumentsSnapshot snapshot) {
    var removed = false;
    for (final table in routeDocumentTables) {
      final raw = snapshot.contents[table];
      final file = _file(table);
      if (raw != null) {
        _writePayload(table, raw);
      } else if (file.existsSync()) {
        file.deleteSync();
        removed = true;
      }
    }
    if (!snapshot.hadDocuments) {
      return removed
          ? 'The route document did not exist before this restore; the one '
                'it created was removed.'
          : 'The route document did not exist before this restore and none '
                'was created.';
    }
    return 'The previous route document was restored.';
  }

  /// The atomic replacement both [writeTable] and [restoreSnapshot] use: stage
  /// the payload, then publish it.
  ///
  /// WS-P2-09 (D-01): the old rename-failure fallback wrote the payload
  /// straight into the target — exactly the truncation the temp+rename
  /// discipline exists to prevent. The temp file now lives in the same
  /// directory as the target, so a cross-volume rename is impossible and a
  /// failure is surfaced to the caller with the previous document intact.
  /// `flush: true` puts the bytes on disk before the rename; dart:io has no
  /// directory-fsync API, so the parent-dir sync of the Kotlin/Go writers is
  /// not reproducible here (see docs/atomic-write-protocol.md).
  void _writePayload(String table, String payload) {
    _commit(table, _stage(table, payload));
  }

  /// Writes [payload] beside the target and flushes it. The bytes are on disk
  /// before [writeTable]'s publish check reads the document, so that check is
  /// the only thing between the base decision and the rename.
  File _stage(String table, String payload) {
    dir.createSync(recursive: true);
    final temp = File(
      '${_file(table).path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      temp.writeAsStringSync(payload, flush: true);
    } on FileSystemException {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
    return temp;
  }

  /// Publishes a staged payload over the target. A failure removes the temp and
  /// rethrows, leaving the previous document untouched.
  void _commit(String table, File staged) {
    try {
      staged.renameSync(_file(table).path);
    } on FileSystemException {
      if (staged.existsSync()) staged.deleteSync();
      rethrow;
    }
  }

  /// The privileged whole-set replace a backup restore performs.
  ///
  /// A null [globalRules] means the container predates the global table and
  /// the live document survives untouched; an empty list genuinely means "no
  /// rules" and replaces the document. The replacement bumps the revision, so
  /// any editor that loaded its snapshot before the restore gets a stale-patch
  /// refusal rather than silently overwriting the restored rows with its old
  /// view. A rollback via [restoreSnapshot] puts back the exact previous bytes
  /// (including the old revision) because the restore never happened from the
  /// user's point of view.
  void restore({List<Map<String, Object?>>? globalRules}) {
    if (globalRules == null) return;
    writeTable('global_route_rules', [
      for (final row in globalRules) Map<String, Object?>.from(row),
    ]);
  }
}
