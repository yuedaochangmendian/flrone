// The kernel-owned native route document: `<documents>/route_object.json`,
// `{version, name, route, revision}`. The route object is the native sing-box
// `route` section (providers, rules, final, default resolver) — there is no
// Throne rule table any more and this file never reads or migrates the retired
// `global_route_rules.json`.
//
// A backup restore is the one privileged writer outside the kernel — the same
// class of operation as `ConfigurationStore.replaceAll`: a whole-set replace,
// never a merge. This module owns that replace so the restore path does not
// hand a retired row format back to the kernel. It also owns the pre-replace
// snapshot the restore puts back when the replace itself, or a later step,
// fails.
//
// For the backup tables the document is presented as one row
// (`{id: 1, json: <route object text>, revision: N}`), which keeps the
// export/staging code row-shaped while the on-disk document stays native.
//
// Reading and writing here are plain file I/O: the kernel re-reads per action,
// so a replacement is picked up by construction.

import 'dart:convert';
import 'dart:io';

/// The one route document the backup carries.
const routeObjectDocumentTable = 'route_object';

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

  File get _file => File(
    '${dir.path}${Platform.pathSeparator}$routeObjectDocumentTable.json',
  );

  /// The presence of the native route document.
  bool get established => _file.existsSync();

  /// The route document as the backup sees it: one row with the route object's
  /// JSON text and the stored revision, or null when the file does not exist.
  Map<String, List<Map<String, Object?>>>? readAll() {
    if (!established) return null;
    return <String, List<Map<String, Object?>>>{
      routeObjectDocumentTable: readTable(routeObjectDocumentTable),
    };
  }

  /// The one row of the document; a missing or unreadable file is an empty set.
  List<Map<String, Object?>> readTable(String table) {
    if (table != routeObjectDocumentTable) return const [];
    final decoded = _decode();
    if (decoded == null) return const [];
    final route = decoded['route'];
    if (route is! Map) return const [];
    return <Map<String, Object?>>[
      <String, Object?>{
        'id': 1,
        'json': jsonEncode(Map<String, Object?>.from(route)),
        'revision': _revisionOf(decoded),
      },
    ];
  }

  /// The document's revision (0 for a missing file). The Go increment client
  /// uses this as its optimistic-concurrency base, so any write that bypasses
  /// the kernel must move it forward or a later save would be accepted against
  /// content the writer never saw.
  int readRevision(String table) {
    if (table != routeObjectDocumentTable) return 0;
    final decoded = _decode();
    return decoded == null ? 0 : _revisionOf(decoded);
  }

  Map<String, Object?>? _decode() {
    if (!_file.existsSync()) return null;
    try {
      final decoded = jsonDecode(_file.readAsStringSync());
      if (decoded is! Map) return null;
      return Map<String, Object?>.from(decoded);
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  int _revisionOf(Map<String, Object?> decoded) {
    final revision = decoded['revision'];
    if (revision is num) return revision.toInt();
    if (revision is String) return int.tryParse(revision) ?? 0;
    return 0;
  }

  /// Replaces the document atomically: temp file, flush, rename — the exact
  /// discipline of Go's writer, so a crash mid-write leaves the previous file
  /// intact. [rows] is the one-row view from [readTable]; the `json` cell is
  /// decoded into the native `route` object.
  ///
  /// WS-P2-09 (D-10): with no explicit [revision], the value is decided at
  /// *publish* time, not at call time. This document's everyday writer is the
  /// Go kernel, which shares no lock with this process, so a base read before a
  /// staged payload is written can be stale by the time the rename lands: the
  /// restore would then reuse the revision the kernel just wrote, and an editor
  /// holding that revision would get its save accepted over content it never
  /// saw. The payload is therefore staged first and the target's revision
  /// re-read right before the rename; a moved base re-stages on the newer one.
  void writeTable(
    String table,
    List<Map<String, Object?>> rows, {
    int? revision,
  }) {
    if (table != routeObjectDocumentTable) {
      throw ArgumentError.value(
        table,
        'table',
        'only $routeObjectDocumentTable is backed',
      );
    }
    if (rows.isEmpty) {
      throw const FormatException('the route object row is missing');
    }
    final payload = rows.first['json'];
    final Map<String, Object?>? route;
    if (payload is Map) {
      route = Map<String, Object?>.from(payload);
    } else if (payload is String) {
      final decoded = jsonDecode(payload);
      route = decoded is Map ? Map<String, Object?>.from(decoded) : null;
    } else {
      route = null;
    }
    if (route == null) {
      throw const FormatException('the route object row is not a JSON object');
    }
    if (revision != null) {
      // An explicit revision is the caller's decision (a rollback puts the
      // previous bytes back verbatim): stage and publish it as given.
      _writePayload(_payload(route, revision));
      return;
    }
    var base = readRevision(table);
    for (var attempt = 0; attempt < _revisionPublishAttempts; attempt++) {
      final staged = _stage(_payload(route, base + 1));
      routeDocumentBeforePublish?.call(table);
      final current = readRevision(table);
      if (current != base) {
        // The document moved while this payload was staged: publishing it now
        // would reuse a revision already on disk. Re-stage on the newer base.
        if (staged.existsSync()) staged.deleteSync();
        base = current;
        continue;
      }
      _commit(staged);
      return;
    }
    // A writer that keeps moving the document is the kernel working through
    // saves. Land the restore on the freshest base visible here instead of
    // refusing a whole-set replace the user asked for.
    _writePayload(_payload(route, readRevision(table) + 1));
  }

  String _payload(Map<String, Object?> route, int revision) => jsonEncode({
    'version': 1,
    'name': routeObjectDocumentTable,
    'route': route,
    'revision': revision,
  });

  /// Captures the document exactly as the kernel left it — raw text, not rows,
  /// so a rollback puts back every field this build does not understand and a
  /// file that did not exist stays absent.
  RouteDocumentsSnapshot snapshot() => RouteDocumentsSnapshot({
    routeObjectDocumentTable: _file.existsSync()
        ? _file.readAsStringSync()
        : null,
  });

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
  /// only the failed case keeps the journal for a retry.
  String restoreSnapshotOrThrow(RouteDocumentsSnapshot snapshot) {
    final raw = snapshot.contents[routeObjectDocumentTable];
    if (raw != null) {
      _writePayload(raw);
    } else if (_file.existsSync()) {
      _file.deleteSync();
      return 'The route document did not exist before this restore; the one '
          'it created was removed.';
    }
    if (raw != null) return 'The previous route document was restored.';
    return 'The route document did not exist before this restore and none '
        'was created.';
  }

  /// The privileged whole-set replace a backup restore performs.
  ///
  /// A null [routeObject] means the container carries no route object and the
  /// live document survives untouched. The replacement bumps the revision, so
  /// any editor that loaded its snapshot before the restore gets a stale-save
  /// refusal rather than silently overwriting the restored document with its
  /// old view. A rollback via [restoreSnapshot] puts back the exact previous
  /// bytes (including the old revision) because the restore never happened from
  /// the user's point of view.
  void restore({List<Map<String, Object?>>? routeObject}) {
    if (routeObject == null || routeObject.isEmpty) return;
    writeTable(routeObjectDocumentTable, [
      for (final row in routeObject) Map<String, Object?>.from(row),
    ]);
  }

  /// The atomic replacement [writeTable] and [restoreSnapshot] use: stage the
  /// payload, then publish it.
  void _writePayload(String payload) {
    _commit(_stage(payload));
  }

  File _stage(String payload) {
    dir.createSync(recursive: true);
    final temp = File(
      '${_file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      temp.writeAsStringSync(payload, flush: true);
    } on FileSystemException {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
    return temp;
  }

  void _commit(File staged) {
    try {
      staged.renameSync(_file.path);
    } on FileSystemException {
      if (staged.existsSync()) staged.deleteSync();
      rethrow;
    }
  }
}
