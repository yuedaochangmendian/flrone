// Part of `backup_write.dart`: the cross-document restore journal (D-08).
part of '../backup_write.dart';

// A restore spans profiles.json, settings.json, markers.json, the route
// documents and the three UI documents. Every write is atomic and an exception
// rolls everything back (the catch in restoreBackup), but a PROCESS KILL
// between two writes left "new profiles + old settings" on disk with nothing
// to notice. The journal is the cross-document transaction marker: written
// before the first document write, advanced after every committed section and
// deleted when the restore completes. A later restore finds a leftover journal,
// rolls the Dart-owned documents back to their before-images and surfaces a
// warning.
//
// Scope note: the journal carries before-images for the documents DART owns
// (profiles.json, the route documents). The host-owned settings/markers
// documents have their own snapshot/rollback op, which is only reachable while
// the restore's host handle lives — an interrupted host-side section cannot be
// rolled back from the journal and stays a documented, warned-about window.
//
// The journal itself follows the atomic write protocol: temp file, flush,
// rename (D-01). Every operation is best effort — a filesystem that cannot
// hold the journal degrades to the pre-journal behaviour instead of blocking a
// restore.

class RestoreJournal {
  RestoreJournal._();

  static const _fileName = '.restore-journal';

  /// Whether an interrupted restore left a journal behind. Read-only probe for
  /// callers (the restore itself heals via [rollBackIfPending]).
  static bool exists(String databasePath) {
    try {
      return File(_pathFor(databasePath)).existsSync();
    } on Object {
      return false;
    }
  }

  /// Starts a journal with the before-images of the documents this restore may
  /// overwrite. [profilesBefore] is the live document's JSON (null when there
  /// was no document); [routesBefore] holds the raw route documents.
  static void start({
    required String databasePath,
    String? profilesBefore,
    required Map<String, String?> routesBefore,
  }) {
    try {
      final file = File(_pathFor(databasePath));
      if (!file.parent.existsSync()) return;
      _write(file, <String, dynamic>{
        'version': 1,
        'phase': 'started',
        'profilesBefore': profilesBefore,
        'routesBefore': routesBefore,
      });
    } on Object {
      // No journal is the pre-D-08 behaviour; never block a restore on it.
    }
  }

  /// Records that [phase] committed, so a reader can tell which sections are
  /// new when the process died.
  static void advance(String databasePath, String phase) {
    try {
      final file = File(_pathFor(databasePath));
      if (!file.existsSync()) return;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return;
      final updated = Map<String, dynamic>.from(decoded)..['phase'] = phase;
      _write(file, updated);
    } on Object {
      // Best effort: an unreadable journal still gets healed as "pending".
    }
  }

  /// The restore completed: the journal's job is done.
  static void finish(String databasePath) {
    try {
      final file = File(_pathFor(databasePath));
      if (file.existsSync()) file.deleteSync();
    } on Object {
      // A leftover journal only costs one rollback on the next restore.
    }
  }

  /// Detects a leftover journal and rolls the Dart-owned documents back to
  /// their before-images. Returns the user-facing note, or null when there was
  /// nothing pending (or the journal could not be used).
  static Future<String?> rollBackIfPending({
    required String databasePath,
    Future<void> Function(ProfilesDocument doc)? applyProfiles,
  }) async {
    Map<String, dynamic>? journal;
    try {
      final file = File(_pathFor(databasePath));
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) {
        file.deleteSync();
        return null;
      }
      journal = Map<String, dynamic>.from(decoded);
    } on Object {
      return null;
    }
    final notes = <String>[];
    final profilesBefore = journal['profilesBefore'];
    if (profilesBefore is String && applyProfiles != null) {
      try {
        await applyProfiles(
          ProfilesDocument.fromJson(
            Map<String, dynamic>.from(jsonDecode(profilesBefore)),
          ),
        );
        notes.add('the configuration document was rolled back');
      } on Object catch (error) {
        notes.add(
          'the configuration document could not be rolled back ($error)',
        );
      }
    } else if (profilesBefore == null) {
      notes.add(
        'the configuration document did not exist before that restore and '
        'cannot be made absent again',
      );
    }
    final routesBefore = journal['routesBefore'];
    if (routesBefore is Map) {
      try {
        final snapshot = RouteDocumentsSnapshot(<String, String?>{
          for (final entry in routesBefore.entries)
            '${entry.key}': entry.value is String
                ? entry.value as String
                : null,
        });
        final note = RouteDocuments(
          Directory(documentsDirFromDatabasePath(databasePath)),
        ).restoreSnapshot(snapshot);
        if (note.isNotEmpty) notes.add(note);
      } on Object catch (error) {
        notes.add('the route documents could not be rolled back ($error)');
      }
    }
    finish(databasePath);
    if (notes.isEmpty) return null;
    return 'A previous restore was interrupted before it finished; '
        '${notes.join('; ')}.';
  }

  static String _pathFor(String databasePath) =>
      '${Directory(documentsDirFromDatabasePath(databasePath)).path}'
      '${Platform.pathSeparator}$_fileName';

  static void _write(File file, Map<String, dynamic> payload) {
    final temp = File(
      '${file.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
    );
    try {
      temp.writeAsStringSync(jsonEncode(payload), flush: true);
      temp.renameSync(file.path);
    } on Object {
      if (temp.existsSync()) temp.deleteSync();
      rethrow;
    }
  }
}
