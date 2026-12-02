import 'dart:async';

import '../box_types.dart' show Json;

/// The one-shot restore of the profile choice remembered on the profiles
/// screen. It used to live directly on [BoxController] as three fields and two
/// methods; the controller now supplies the state it reads through callbacks
/// and stays the owner of selection itself (there is no dispatch or notify
/// here, exactly as before).
class SelectionRestore {
  SelectionRestore({
    required this.isRemote,
    required this.selectedConfigurationId,
    required this.configurations,
    required this.profilesMode,
    required this.savedProfileId,
    required this.isSingleNodeContainer,
    required this.selectQuietly,
  });

  final bool Function() isRemote;
  final int Function() selectedConfigurationId;
  final List<Json> Function() configurations;
  final int? Function() profilesMode;
  final int Function() savedProfileId;
  final bool Function(int id) isSingleNodeContainer;
  final Future<bool> Function(int id) selectQuietly;

  bool _dashboardSeen = false;
  bool _selectionRestored = false;
  int _selectionRestoreAttempts = 0;

  void dashboardArrived() => _dashboardSeen = true;

  /// Restores the remembered profile choice once per session. Runs from the
  /// profiles and dashboard events, which can arrive in either order: it waits
  /// for a dashboard that actually carries `selectedConfigurationId`, then acts when
  /// the host reports no selection (a restore, a cleared setting) or only the
  /// single-node container — a mode the node page left as the current
  /// configuration, not a profile the user picked. The remembered id must
  /// still exist in the catalog.
  void maybeRestore() {
    // A remote profile owns the selection while it runs; the local memory must
    // not switch (and reload) the local configuration underneath it.
    if (_selectionRestored || !_dashboardSeen || isRemote()) return;
    // The Profiles screen reopened in its node mode: the single-node container
    // is the mode the user left, not a leftover to correct. Leaving node mode
    // restores the remembered profile there.
    if (profilesMode() == 1) {
      _selectionRestored = true;
      return;
    }
    final saved = savedProfileId();
    if (saved <= 0) {
      _selectionRestored = true;
      return;
    }
    // The catalog has not arrived yet: profiles is empty, not "the id is gone".
    if (configurations().isEmpty) return;
    if (configurations().every(
      (profile) => (profile['id'] as num?)?.toInt() != saved,
    )) {
      _selectionRestored = true;
      return;
    }
    _selectionRestored = true;
    final current = selectedConfigurationId();
    if (current > 0 && !isSingleNodeContainer(current)) return;
    unawaited(() async {
      // FD-08: this closure is unawaited — a throw here would surface as an
      // unhandled async error instead of the retry logic below. A failed
      // restore behaves exactly like a refusal.
      bool ok;
      try {
        ok = await selectQuietly(saved);
      } catch (_) {
        ok = false;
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
