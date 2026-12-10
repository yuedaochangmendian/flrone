import 'dart:async';

import '../box_types.dart' show Json;

/// The one-shot restore of the profile choice the host has not picked up yet.
///
/// The memory it reads is `profile_selection.json` — the same document Go builds
/// from and the UI writes on every choice. A second memory in the preference
/// store (`lastProfileId`) used to disagree with it across restarts, so it is
/// gone; the document is the single authority (ADR 0008 S4).
class SelectionRestore {
  SelectionRestore({
    required this.isRemote,
    required this.selectedConfigurationId,
    required this.configurations,
    required this.profilesMode,
    required this.readSelection,
    required this.isSingleNodeContainer,
    required this.selectQuietly,
  });

  final bool Function() isRemote;
  final int Function() selectedConfigurationId;
  final List<Json> Function() configurations;
  final int? Function() profilesMode;

  /// The selection document: the member id and the group holding it, or null
  /// when nothing has been selected yet.
  final Future<({int memberId, int groupId})?> Function() readSelection;
  final bool Function(int id) isSingleNodeContainer;
  final Future<bool> Function(int id) selectQuietly;

  bool _dashboardSeen = false;
  bool _selectionRestored = false;
  int _selectionRestoreAttempts = 0;
  bool _reading = false;

  void dashboardArrived() => _dashboardSeen = true;

  /// Restores the remembered profile choice once per session. Runs from the
  /// profiles and dashboard events, which can arrive in either order: it waits
  /// for a dashboard that actually carries `selectedConfigurationId`, then acts
  /// when the host reports no selection (a restore, a cleared setting) or only
  /// the single-node container — a mode the node page left as the current
  /// configuration, not a profile the user picked. The remembered group must
  /// still exist in the catalog.
  void maybeRestore() {
    // A remote profile owns the selection while it runs; the local memory must
    // not switch (and reload) the local configuration underneath it.
    if (_selectionRestored || !_dashboardSeen || isRemote() || _reading) return;
    // The Profiles screen reopened in its node mode: the single-node container
    // is the mode the user left, not a leftover to correct. Leaving node mode
    // restores the remembered profile there.
    if (profilesMode() == 1) {
      _selectionRestored = true;
      return;
    }
    final current = selectedConfigurationId();
    if (current > 0 && !isSingleNodeContainer(current)) return;
    // The catalog has not arrived yet: profiles is empty, not "the id is gone".
    if (configurations().isEmpty) return;
    _reading = true;
    unawaited(() async {
      // FD-08: this closure is unawaited — a throw here would surface as an
      // unhandled async error instead of the retry logic below. A failed
      // restore behaves exactly like a refusal.
      bool ok;
      try {
        final saved = await readSelection();
        final savedGroup = saved?.groupId ?? 0;
        if (savedGroup <= 0 ||
            configurations().every(
              (profile) => (profile['id'] as num?)?.toInt() != savedGroup,
            )) {
          _selectionRestored = true;
          return;
        }
        _selectionRestored = true;
        ok = await selectQuietly(savedGroup);
      } catch (_) {
        ok = false;
      } finally {
        _reading = false;
      }
      // A transient failure (channel busy, engine restarting) leaves the door
      // open for a later event; a hard refusal is not retried forever.
      if (!ok && _selectionRestoreAttempts < 3) {
        _selectionRestoreAttempts++;
        _selectionRestored = false;
      }
    }());
  }
}
