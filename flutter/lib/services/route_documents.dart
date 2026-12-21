// The kernel-owned native route document: `<documents>/route_object.json`.
//
// The on-disk document is a version-2 library:
//
//	{version: 2, name, profiles: [{id, name, route}, ...], revision}
//
// Version 1 (and 0) held one bare top-level `route`; the kernel still reads it
// in memory as a single default profile and rewrites it at startup, so this
// module tolerates both shapes: a real v2 document is exported losslessly and a
// not-yet-migrated v1 file is wrapped as one profile on the way out.
//
// A backup restore is the one privileged writer outside the kernel — the same
// class of operation as `ConfigurationStore.replaceAll`: a whole-set replace,
// never a merge. This module owns that replace so the restore path does not
// hand a retired row format back to the kernel. It also owns the pre-replace
// snapshot the restore puts back when the replace itself, or a later step,
// fails.
//
// For the backup tables the document is presented as one row
// (`{id: 1, json: <v2 library text>, revision: N}`), which keeps the
// export/staging code row-shaped while the on-disk document stays native. The
// row carries `current_route_id` (read from the Kotlin-owned `settings.json`)
// as an export-time-only hint; it is NOT a field of the document this module
// writes to disk.
//
// Reading and writing here are plain file I/O: the kernel re-reads per action,
// so a replacement is picked up by construction.

import 'dart:convert';
import 'dart:io';

/// The one route document the backup carries.
const routeObjectDocumentTable = 'route_object';

/// The on-disk library version the kernel reads.
const _routeObjectVersion = 2;

/// The synthetic profile a v1 file (or a bare route object) maps to.
const _defaultProfileId = 1;
const _defaultProfileName = 'Default';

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

  File get _settingsFile =>
      File('${dir.path}${Platform.pathSeparator}settings.json');

  /// The presence of the native route document.
  bool get established => _file.existsSync();

  /// The route document as the backup sees it: one row with the whole v2
  /// library's JSON text and the stored revision, or null when the file does
  /// not exist.
  Map<String, List<Map<String, Object?>>>? readAll() {
    if (!established) return null;
    return <String, List<Map<String, Object?>>>{
      routeObjectDocumentTable: readTable(routeObjectDocumentTable),
    };
  }

  /// The one row of the document; a missing or unreadable file is an empty set.
  ///
  /// The row's `json` is the v2 library text, not a single route: a restore
  /// replaces the whole library (all profiles) and no table is dropped. A v1
  /// file is wrapped as one profile so an un-migrated device still exports.
  List<Map<String, Object?>> readTable(String table) {
    if (table != routeObjectDocumentTable) return const [];
    final decoded = _decode();
    if (decoded == null) return const [];
    final library = _libraryFromDocument(decoded);
    if (library == null) return const [];
    return <Map<String, Object?>>[
      <String, Object?>{
        'id': 1,
        'json': jsonEncode(<String, Object?>{
          ...library,
          'current_route_id': _readCurrentRouteId(),
        }),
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

  /// The v2 library a document carries, whatever its on-disk version.
  ///
  /// A version-2 document's `profiles` are used verbatim; an empty list is
  /// refused (there is nothing to back up). A version-1 document's bare
  /// `route` becomes one synthetic default profile. A document with neither
  /// is unreadable.
  Map<String, Object?>? _libraryFromDocument(Map<String, Object?> decoded) {
    final version = decoded['version'];
    final versionNumber = version is num
        ? version.toInt()
        : (version is String ? int.tryParse(version) : null);
    final profiles = decoded['profiles'];
    if (versionNumber != null && versionNumber >= _routeObjectVersion) {
      if (profiles is! List || profiles.isEmpty) return null;
      return <String, Object?>{
        'version': _routeObjectVersion,
        'name': decoded['name'] ?? routeObjectDocumentTable,
        'profiles': profiles,
        'revision': _revisionOf(decoded),
      };
    }
    final route = decoded['route'];
    if (route is! Map) return null;
    return <String, Object?>{
      'version': _routeObjectVersion,
      'name': decoded['name'] ?? routeObjectDocumentTable,
      'profiles': <Object?>[
        <String, Object?>{
          'id': _defaultProfileId,
          'name': _defaultProfileName,
          'route': Map<String, Object?>.from(route),
        },
      ],
      'revision': _revisionOf(decoded),
    };
  }

  /// The active profile id Kotlin keeps in `<documents>/settings.json`
  /// (`SettingsRegistry.CURRENT_ROUTE_ID`). Read-only: Kotlin owns that file.
  /// A missing/corrupt settings document answers 0 — the same default Go uses
  /// when the key is absent — and the loader then picks the first profile.
  int _readCurrentRouteId() {
    if (!_settingsFile.existsSync()) return 0;
    try {
      final decoded = jsonDecode(_settingsFile.readAsStringSync());
      if (decoded is! Map) return 0;
      final rows = decoded['rows'];
      if (rows is! List) return 0;
      for (final row in rows) {
        if (row is! Map || row['key'] != 'current_route_id') continue;
        final value = row['value'];
        if (value is num) return value.toInt();
        if (value is String) return int.tryParse(value) ?? 0;
        return 0;
      }
    } on FileSystemException {
      return 0;
    } on FormatException {
      return 0;
    }
    return 0;
  }

  int _revisionOf(Map<String, Object?> decoded) {
    final revision = decoded['revision'];
    if (revision is num) return revision.toInt();
    if (revision is String) return int.tryParse(revision) ?? 0;
    return 0;
  }

  /// Replaces the document atomically: temp file, flush, rename — the exact
  /// discipline of Go's writer, so a crash mid-write leaves the previous file
  /// intact. [rows] is the one-row view from [readTable]; its `json` cell is a
  /// v2 library (or a legacy v1 envelope / bare route object, which are
  /// wrapped in memory before writing).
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
    final library = _libraryFromRow(rows.first['json']);
    if (library == null) {
      throw const FormatException(
        'the route object row is not a v2 library with profiles',
      );
    }
    if (revision != null) {
      // An explicit revision is the caller's decision (a rollback puts the
      // previous bytes back verbatim): stage and publish it as given.
      _writePayload(_payload(library, revision));
      return;
    }
    var base = readRevision(table);
    for (var attempt = 0; attempt < _revisionPublishAttempts; attempt++) {
      final staged = _stage(_payload(library, base + 1));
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
    _writePayload(_payload(library, readRevision(table) + 1));
  }

  /// Accepts a v2 library, a v1 envelope (`{route: ...}`) or a bare route
  /// object, and answers the canonical v2 library. An empty `profiles` list is
  /// a refusal: a backup that carried no tables must not wipe the live library.
  Map<String, Object?>? _libraryFromRow(Object? payload) {
    final decoded = payload is String ? jsonDecode(payload) : payload;
    if (decoded is! Map) return null;
    final row = Map<String, Object?>.from(decoded);
    final version = row['version'];
    final versionNumber = version is num
        ? version.toInt()
        : (version is String ? int.tryParse(version) : null);
    final profiles = row['profiles'];
    if (profiles is List) {
      if (versionNumber == null || versionNumber >= _routeObjectVersion) {
        if (profiles.isEmpty) return null;
        return <String, Object?>{
          'version': _routeObjectVersion,
          'name': row['name'] ?? routeObjectDocumentTable,
          'profiles': profiles,
        };
      }
    }
    final route = row['route'];
    if (route is Map) {
      return <String, Object?>{
        'version': _routeObjectVersion,
        'name': row['name'] ?? routeObjectDocumentTable,
        'profiles': <Object?>[
          <String, Object?>{
            'id': _defaultProfileId,
            'name': _defaultProfileName,
            'route': Map<String, Object?>.from(route),
          },
        ],
      };
    }
    // A bare route object (the pre-v2 row shape): no envelope keys at all.
    // Anything that looks like a document but carries neither `profiles` nor
    // `route` is refused rather than written as an empty library.
    const envelopeKeys = <String>{
      'version',
      'name',
      'profiles',
      'route',
      'revision',
    };
    if (row.keys.any(envelopeKeys.contains)) return null;
    return <String, Object?>{
      'version': _routeObjectVersion,
      'name': routeObjectDocumentTable,
      'profiles': <Object?>[
        <String, Object?>{
          'id': _defaultProfileId,
          'name': _defaultProfileName,
          'route': row,
        },
      ],
    };
  }

  /// The on-disk v2 document. `current_route_id` is deliberately not here:
  /// it belongs to `settings.json`, which only Kotlin writes.
  String _payload(Map<String, Object?> library, int revision) => jsonEncode({
    'version': _routeObjectVersion,
    'name': library['name'] ?? routeObjectDocumentTable,
    'profiles': library['profiles'],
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
