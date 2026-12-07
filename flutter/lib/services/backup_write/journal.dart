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
// BK-2: the recorded `phase` is not decoration. A journal left behind by a
// process kill names the last section that reached the disk, so the heal reverts
// exactly the documents the restore may have written by then. A document the
// phase proves untouched is left alone: the kernel owns the route document and
// may have written it after the crash, so reverting it to the pre-crash bytes
// would delete a legitimate later edit.
//
// BK-1: a rollback that fails keeps the journal. The before-images are the only
// copy of the pre-restore state, so a failed step is retried by the next
// restore instead of being lost with a one-shot warning.
//
// The journal itself follows the atomic write protocol: temp file, flush,
// rename (D-01). Every operation is best effort — a filesystem that cannot
// hold the journal degrades to the pre-journal behaviour instead of blocking a
// restore.

/// Outcome of [RestoreJournal.rollBackIfPending]: the note the next restore
/// appends to its warnings, plus whether the rollback still has work left.
class RestoreJournalHeal {
  const RestoreJournalHeal(this.note, {this.incomplete = false});

  /// The user-facing note, or null when the journal held nothing to undo.
  final String? note;

  /// BK-1: a rollback step that can work later failed, so the journal was kept
  /// and the next restore retries it.
  final bool incomplete;
}

class RestoreJournal {
  RestoreJournal._();

  static const _fileName = '.restore-journal';

  /// The journal phases, in commit order: [advance] records the last section
  /// whose documents reached the disk. The journal itself is written before the
  /// profiles document and advanced after it, which is why [startedPhase] still
  /// implies "the profiles document may already be new".
  static const String startedPhase = 'started';
  static const String profilesPhase = 'profiles';
  static const String settingsPhase = 'settings';
  static const String routesPhase = 'routes';

  /// The terminal phase: the route write (the last document write) committed
  /// and the UI documents were applied, so every section is on disk and only
  /// the journal delete is missing. Rolling anything back from here would turn
  /// a finished restore into a mix.
  static const String uiPhase = 'ui';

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
  ///
  /// Only a document this restore PLANS to write gets a before-image: the heal
  /// reverts by presence, so an absent key means "the restore never touched
  /// that document" (BK-2). A settings-only restore, for example, leaves no
  /// `routesBefore`, and the heal then cannot delete a route document it never
  /// wrote.
  static void start({
    required String databasePath,
    bool profilesPlanned = true,
    String? profilesBefore,
    Map<String, String?>? routesBefore,
  }) {
    try {
      final file = File(_pathFor(databasePath));
      if (!file.parent.existsSync()) return;
      _write(file, <String, dynamic>{
        'version': 1,
        'phase': startedPhase,
        if (profilesPlanned) 'profilesBefore': profilesBefore,
        'routesBefore': ?routesBefore,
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
  /// their before-images, as far as the recorded phase says the interrupted
  /// restore could have written. Returns the user-facing note (null when there
  /// was nothing pending) and whether a retry is still needed.
  static Future<RestoreJournalHeal> rollBackIfPending({
    required String databasePath,
    Future<void> Function(ProfilesDocument doc)? applyProfiles,
  }) async {
    Map<String, dynamic>? journal;
    try {
      final file = File(_pathFor(databasePath));
      if (!file.existsSync()) return const RestoreJournalHeal(null);
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) {
        file.deleteSync();
        return const RestoreJournalHeal(null);
      }
      journal = Map<String, dynamic>.from(decoded);
    } on Object {
      return const RestoreJournalHeal(null);
    }
    final phase = journal['phase'];
    final scope = _scopeForPhase(phase is String ? phase : null);
    if (!scope.profiles && !scope.routes) {
      // [uiPhase]: every document is on disk, the restore had committed and
      // only the delete is missing. Dropping the journal is the whole heal.
      finish(databasePath);
      return const RestoreJournalHeal(null);
    }
    final notes = <String>[];
    var incomplete = false;
    // Presence, not nullability: an absent key is a document the interrupted
    // restore never planned to write (the phase is only a ceiling).
    if (scope.profiles && journal.containsKey('profilesBefore')) {
      final profilesBefore = journal['profilesBefore'];
      if (profilesBefore is String) {
        ProfilesDocument? before;
        try {
          before = ProfilesDocument.fromJson(
            Map<String, dynamic>.from(jsonDecode(profilesBefore)),
          );
        } on Object catch (error) {
          // Terminal, not retryable: a before-image that does not parse can
          // never be replayed, so keeping the journal would block every later
          // restore.
          notes.add(
            'the recorded configuration document cannot be read ($error)',
          );
        }
        if (before != null) {
          if (applyProfiles == null) {
            notes.add(
              'the configuration document could not be rolled back (this '
              'install cannot write it)',
            );
            incomplete = true;
          } else {
            try {
              await applyProfiles(before);
              notes.add('the configuration document was rolled back');
            } on Object catch (error) {
              notes.add(
                'the configuration document could not be rolled back ($error)',
              );
              incomplete = true;
            }
          }
        }
      } else if (profilesBefore == null) {
        notes.add(
          'the configuration document did not exist before that restore and '
          'cannot be made absent again',
        );
      } else {
        // A before-image of the wrong type can never be replayed: report it and
        // let the journal go, or every later restore would be blocked by it.
        notes.add(
          'the recorded configuration document is unreadable and cannot be '
          'rolled back',
        );
      }
    }
    if (scope.routes) {
      final routesBefore = journal['routesBefore'];
      // No before-image (or an empty map from an older build) means the
      // interrupted restore never wrote the route document. Reverting from an
      // empty snapshot would DELETE the live document: [RouteDocuments] reads
      // "absent in the snapshot" as "did not exist before".
      if (routesBefore is Map && routesBefore.isNotEmpty) {
        try {
          final snapshot = RouteDocumentsSnapshot(<String, String?>{
            for (final entry in routesBefore.entries)
              '${entry.key}': entry.value is String
                  ? entry.value as String
                  : null,
          });
          final note = RouteDocuments(
            Directory(documentsDirFromDatabasePath(databasePath)),
          ).restoreSnapshotOrThrow(snapshot);
          if (note.isNotEmpty) notes.add(note);
        } on Object catch (error) {
          notes.add('the route documents could not be rolled back ($error)');
          incomplete = true;
        }
      }
    }
    final detail = notes.isEmpty ? '' : ' ${notes.join('; ')}.';
    if (incomplete) {
      // BK-1: keep the journal — it holds the only copy of the before-images,
      // and every rollback write is idempotent, so the retry redoes the
      // sections that already succeeded without harm.
      return RestoreJournalHeal(
        'A previous restore was interrupted before it finished;$detail '
        'The restore journal was kept so the next restore retries the '
        'rollback.',
        incomplete: true,
      );
    }
    finish(databasePath);
    if (notes.isEmpty) return const RestoreJournalHeal(null);
    return RestoreJournalHeal(
      'A previous restore was interrupted before it finished;$detail',
    );
  }

  /// How far a rollback has to reach for a journal left in [phase] (BK-2).
  ///
  /// A document is reverted unless the phase proves the interrupted restore
  /// never reached it, and a committed restore is never reverted. The phases,
  /// in commit order:
  ///
  /// * [startedPhase] — the profiles write may be in flight (the journal is
  ///   written before it, the advance after it), so profiles go back; the
  ///   route write cannot have started, so the routes are left alone;
  /// * [profilesPhase] — the profiles document is new, the route documents are
  ///   still untouched;
  /// * [settingsPhase] — the route write may be in flight from here on, so
  ///   the route documents go back with the profiles;
  /// * [routesPhase] — profiles and routes are both restore-written; the UI
  ///   documents follow them;
  /// * [uiPhase] — every section is on disk, so nothing may be rolled back
  ///   (see [rollBackIfPending]).
  ///
  /// An unknown or missing phase is a journal from another build: fall back to
  /// the full scope, which is the safe direction because every before-image
  /// write is idempotent.
  static ({bool profiles, bool routes}) _scopeForPhase(String? phase) {
    switch (phase) {
      case uiPhase:
        return (profiles: false, routes: false);
      case startedPhase:
      case profilesPhase:
        return (profiles: true, routes: false);
      default:
        // [settingsPhase], [routesPhase], and any phase this build does not
        // know.
        return (profiles: true, routes: true);
    }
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
