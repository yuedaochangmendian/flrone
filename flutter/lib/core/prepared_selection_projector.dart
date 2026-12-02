// The config.prepare selection projection, kept apart from the lifecycle
// driver so the document's freshness rules have one owner. The service engine
// owns this projection: platform-only selections reach it as settings and are
// written immediately before Go reads the document.

import '../data/profile_document_service.dart'
    show ProfileSelectionDocument, StaleSelectionWriteException;

/// Projects the selection resolved by `config.prepare` into Dart's selection
/// document before the config build consumes it.
///
/// [note] is the lifecycle log sink (`KernelService.note`): the two skipped
/// writes leave a breadcrumb there instead of silently deciding the race.
/// [clock] is injectable so tests can pin the observed write's `updatedAt`;
/// production passes the service's own clock.
class PreparedSelectionProjector {
  PreparedSelectionProjector({
    required void Function(String message) note,
    DateTime Function()? clock,
  }) : _note = note,
       _clock = clock;

  /// FD-09: how far a document stamp may sit ahead of this prepare before it
  /// is treated as a clock anomaly instead of a newer UI selection. Both sides
  /// use the wall clock, so a small drift is expected; a large one means the
  /// device clock jumped and the stamp must not block the projection forever
  /// (the same reasoning as BootGuard's future-stamp rule).
  static const Duration stampDriftTolerance = Duration(seconds: 60);

  final void Function(String) _note;
  final DateTime Function()? _clock;
  DateTime get _now => (_clock ?? DateTime.now)();

  /// The service engine's copy of the selection document. UI selections write
  /// it through their own publisher; platform-only selections (widget, quick
  /// toggle, BaseService, subscription successor, deletion fallback) reach this
  /// engine as settings and are projected here immediately before Go reads it.
  /// The document is therefore never older than the build that consumes it, and
  /// an unchanged selection leaves the file (and the A15 fingerprint) alone.
  ProfileSelectionDocument? _selectionDocument;

  Future<void> project(
    Map<String, dynamic> prepared,
    int prepareStartedAt,
  ) async {
    final documentsDir = prepared['documentsDir'];
    if (documentsDir is! String || documentsDir.isEmpty) {
      // An older host / a test host: Go's document-only build will report the
      // missing file rather than silently building from another source.
      return;
    }
    final selected = (prepared['selectedProfileId'] as num?)?.toInt() ?? 0;
    final group = (prepared['currentGroupId'] as num?)?.toInt() ?? 0;
    if (selected <= 0) {
      throw StateError('config.prepare answered no selected profile');
    }
    // `prepareStartedAt` is the instant before config.prepare resolved the
    // selection, so the prepared answer can only reflect writes stamped before
    // it. A UI selection stamped at or after it landed while (or after) the
    // prepare ran — newer intent than this whole build — and must win: the
    // projection would otherwise overwrite it with the older settings
    // snapshot. The ids check below still covers the unchanged case (no write,
    // A15 fingerprint preserved); the stamp guard covers the stale-overwrite
    // case the ids cannot see.
    var document = _selectionDocument;
    if (document == null || document.documentsDir != documentsDir) {
      document = ProfileSelectionDocument(documentsDir);
      _selectionDocument = document;
    }
    final current = await document.read();
    if (current != null &&
        current.selectedProfileId == selected &&
        current.currentGroupId == group) {
      return;
    }
    // A UI selection stamped at or after this prepare started is newer intent
    // than the whole build — but only within the wall-clock drift tolerance.
    // A stamp ahead by more than that is a clock jump (manual time change, NTP
    // correction): trusting it would skip every future projection until the
    // wall clock caught up, so it is treated as stale and projected over.
    final ahead = current == null
        ? -1
        : current.updatedAt - prepareStartedAt;
    if (ahead >= 0 && ahead < stampDriftTolerance.inMilliseconds) {
      // A UI selection landed while config.prepare was running: it is newer
      // intent than this whole build. Skip the projection — the build that
      // consumes the document reads what the user chose, and a later build
      // projects the then-current settings.
      _note(
        'selection projection: the document holds a newer UI selection; '
        'leaving it in place',
      );
      return;
    }
    try {
      await document.writeObserved(
        observed: current,
        selectedProfileId: selected,
        currentGroupId: group,
        now: DateTime.fromMillisecondsSinceEpoch(_now.millisecondsSinceEpoch),
      );
    } on StaleSelectionWriteException {
      // The UI publisher wrote between the read and the write: its selection
      // is the newer intent and stays. The build proceeds on the document it
      // finds; a later start projects the settings again.
      _note(
        'selection projection: the UI selection landed mid-projection; '
        'keeping it',
      );
    }
  }
}
