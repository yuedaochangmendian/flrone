part of '../box.dart';

extension DashboardApi on BoxController {
  /// ART / decoded-image trim only. The host handler (FlronePlatformBridge's
  /// `dashboard.releaseMemory`) calls `FlroneMemory.release()`, which trims the
  /// ART heap and asks Flutter to drop decoded images — it never touches the Go
  /// heap. Callers that must also collect the core must pair this with
  /// [KernelMemoryApi.forceGc] and measure the freed Go bytes themselves (the
  /// memory panel does exactly this). The wire name stays `dashboard.releaseMemory`
  /// for bridge compatibility.
  Future<bool> dashboardTrimArtMemory() => act('dashboard.releaseMemory');

  /// The status card's exit-IP probe. The host owns the probe's route, caching
  /// and force-join (FlroneEgress); staleness is decided by the answer's
  /// `routeVersion` against the dashboard's.
  Future<dynamic> dashboardEgress({bool force = false}) =>
      call('dashboard.egress', {if (force) 'force': true});
}

extension BackupApi on BoxController {
  /// ADR 0005 phase 4: the Room snapshot and THRN packing are Dart-owned.
  /// The host contributes only facts Dart cannot derive (via `data.path`);
  /// the envelope shape is unchanged so BackupPage and the WebDAV transport
  /// need no edit.
  Future<BackupEnvironment> _environment() =>
      backupEnvironment?.call() ?? resolveBackupEnvironment();

  Future<dynamic> backupCreate([String scope = 'all']) async {
    final injected = backupCreateFn;
    if (injected != null) return injected(scope);
    final env = await _environment();
    return createBackup(env: env, scope: scope, host: roomSnapshotHost);
  }

  Future<dynamic> backupRestore(
    dynamic backup,
    dynamic scope,
    dynamic strategy,
  ) async {
    final injected = backupRestoreFn;
    if (injected != null) return injected(backup, '$scope', '$strategy');
    final payload = json(backup);
    final env = await _environment();
    final Object? result;
    final stagedPath = payload['thrPath'];
    if (stagedPath is String && stagedPath.isNotEmpty) {
      // S-07: the envelope names a container file on disk (the WebDAV staging
      // download, or a host-staged .thrbackup). It is consumed straight off
      // the disk — no base64 round trip, no second decode. Deleting it is the
      // caller's job ([restorePayload] wraps this call), so an injected
      // restorer observes the same lifecycle the production one does.
      result = await restoreBackup(
        env: env,
        containerPath: stagedPath,
        scope: '$scope',
        strategy: '$strategy',
        host: roomSnapshotHost,
        // The native bridge refreshed the catalog after a restore; keep that
        // contract so the proxies/profiles screens redraw the new rows.
        refresh: () => call('data.refresh'),
        // A full-scope restore restores the UI documents through the narrow host
        // writer; the WebDAV account (a credential) is never restored.
        applyUi: '$scope' == 'all'
            ? (ui) => call('data.applyBackupUi', {'ui': ui})
            : null,
      );
    } else {
      final encoded = payload['thr'];
      if (encoded is! String || encoded.isEmpty) {
        throw const FormatException('Backup envelope has no container');
      }
      result = await restoreBackup(
        env: env,
        // Tolerant decode: Kotlin's `Base64.DEFAULT` wraps at 76 columns and a
        // `.thrbackup` staged through the host carries those newlines.
        bytes: tolerantBase64Decode(encoded),
        scope: '$scope',
        strategy: '$strategy',
        host: roomSnapshotHost,
        refresh: () => call('data.refresh'),
        applyUi: '$scope' == 'all'
            ? (ui) => call('data.applyBackupUi', {'ui': ui})
            : null,
      );
    }
    if (result is RestoreResult && result.warnings.isNotEmpty) {
      report(result.warnings.join('\n'));
    }
    // A wording-only note: the restore's profile part is a document write that
    // fails before anything else commits, so there is no "committed but stale"
    // state left to report here.
    return result;
  }
}

extension MiscApi on BoxController {
  Future<dynamic> updatesCheck() => call('updates.check');

  /// Asks the host to install a verified APK downloaded into the update directory
  /// (the host re-verifies it against the release manifest before the session commits).
  Future<dynamic> updatesInstall(String path) =>
      call('updates.install', {'path': path});
  Future<bool> systemProxySet(bool enabled) =>
      act('systemProxy.set', {'enabled': enabled});

  /// A selection that came from the mode memory, not from the user picking a
  /// node: it must not write the per-node mode memory or switch modes back.
  /// The flag is a controller field (`_replayingModeSelection`); extensions
  /// cannot declare instance state.

  /// Stores the mode [nodeId] is being used with, so choosing that node again
  /// returns to it. [mode] overrides the wire value: a restore just switched the
  /// mode and the dashboard push has not caught up yet.
  Future<void> rememberNodeModeFor(int nodeId, {String? mode}) async {
    if (_replayingModeSelection || nodeId <= 0) return;
    final active = mode ?? dashboard['mode']?.toString().toLowerCase() ?? '';
    if (active.isEmpty) return;
    final remembered = decodeNodeModes(preferences[nodeModePreferenceKey]);
    if (remembered[nodeId] == active) return;
    remembered[nodeId] = active;
    await setPreference(nodeModePreferenceKey, encodeNodeModes(remembered));
  }

  /// Switches to the mode [nodeId] was last used with, if it has one and it is
  /// not already active. Returns the mode it switched to, or null. Reuses
  /// [modeSet] so the mode's own apply rules run; the replay flag keeps that
  /// switch from writing back into the per-mode memory or here.
  Future<String?> restoreModeForNode(int nodeId) async {
    if (_replayingModeSelection || nodeId <= 0) return null;
    final current = dashboard['mode']?.toString().toLowerCase() ?? '';
    final saved = nodeModeToRestore(
      decodeNodeModes(preferences[nodeModePreferenceKey]),
      nodeId,
      currentMode: current,
    );
    if (saved == null) return null;
    _replayingModeSelection = true;
    try {
      return await modeSet(saved) ? saved : null;
    } finally {
      _replayingModeSelection = false;
    }
  }

  /// The mode bookkeeping of one user-chosen node: replay the node's own mode
  /// first, then remember the mode it is now used under (the restored one when
  /// the replay switched, else the mode already active). Returns true when a
  /// replay switched the mode, whose own reload already built the new selection.
  Future<bool> noteUserNodeSelection(int memberId) async {
    if (remote || _replayingModeSelection || memberId <= 0) return false;
    final restored = await restoreModeForNode(memberId);
    await rememberNodeModeFor(memberId, mode: restored);
    return restored != null;
  }

  /// Switches the outbound mode and, like Bettbox's quick-response setting, drops
  /// the existing connections afterwards when the user asked for it.
  ///
  /// Each mode keeps its own choice (see `data/mode_selection.dart`): the settled
  /// configuration/node is remembered under the mode being left, and the target
  /// mode's memory is replayed through the ordinary selection path before the
  /// mode's reload builds the next config, so the switch still costs one rebuild.
  /// A mode that fails to switch gets its previous selection back instead of
  /// leaving the build input on a memory for a mode that never became active.
  Future<bool> modeSet(dynamic mode) async {
    final next = mode.toString().toLowerCase();
    final previous = dashboard['mode']?.toString().toLowerCase() ?? '';
    final switching =
        !remote &&
        !_replayingModeSelection &&
        previous.isNotEmpty &&
        next != previous;
    ModeSelection? rollback;
    if (switching) {
      await _rememberModeSelection(previous);
      rollback = await _restoreModeSelection(next);
    }
    final changed = kernel.ffiMode
        ? await _kernelOp(this, () => kernel.setMode(mode.toString()))
        : await act('mode.set', {'mode': mode});
    if (!changed && rollback != null) {
      await _restoreSelectionIds(rollback);
    }
    if (changed && preferences['closeConnectionsOnSelect'] == true) {
      await connectionsCloseAll();
    }
    return changed;
  }

  /// Stores the choice the mode being left settled on. Both ids are needed: the
  /// same node under a different configuration is a different exit.
  Future<void> _rememberModeSelection(String mode) async {
    final groupId = selectedConfigurationId;
    final memberId = selectedMemberId;
    if (groupId <= 0 || memberId <= 0) return;
    final remembered = decodeModeSelections(
      preferences[modeSelectionPreferenceKey],
    );
    remembered[mode] = (groupId: groupId, memberId: memberId);
    await setPreference(
      modeSelectionPreferenceKey,
      encodeModeSelections(remembered),
    );
  }

  /// Replays [mode]'s memory through the selection path. Returns the selection
  /// in force before the replay (for a failed switch), or null when nothing was
  /// restored. The node is resolved against the profiles document, so a stale
  /// memory can never select a row that no longer exists: a deleted node falls
  /// back to its configuration's first member, a deleted configuration is
  /// skipped and the current choice stands.
  Future<ModeSelection?> _restoreModeSelection(String mode) async {
    final beforeGroup = selectedConfigurationId;
    final beforeMember = selectedMemberId;
    final saved = modeSelectionToRestore(
      decodeModeSelections(preferences[modeSelectionPreferenceKey]),
      mode,
      currentGroupId: beforeGroup,
      currentMemberId: beforeMember,
    );
    if (saved == null) return null;
    final ConfigurationSelectionTarget? target;
    try {
      target =
          await profileDocuments.selectionTargetForProfile(saved.memberId) ??
          await profileDocuments.selectionTargetForGroup(saved.groupId);
    } catch (error) {
      report(error);
      return null;
    }
    if (target == null) return null;
    if (!await _mirrorSelection(target)) return null;
    await recordSelection(profileId: target.profileId, groupId: target.groupId);
    return beforeGroup > 0 && beforeMember > 0
        ? (groupId: beforeGroup, memberId: beforeMember)
        : null;
  }

  /// Puts the pre-switch selection back after a refused mode change. It only
  /// persists (mirror + document): the core never moved, so nothing to reload.
  Future<void> _restoreSelectionIds(ModeSelection selection) async {
    final target = ConfigurationSelectionTarget(
      profileId: selection.memberId,
      groupId: selection.groupId,
    );
    if (await _mirrorSelection(target)) {
      await recordSelection(
        profileId: target.profileId,
        groupId: target.groupId,
      );
    }
  }

  Future<dynamic> filesOpen(String uri) => call('files.open', {'uri': uri});
  Future<dynamic> dnsSuggestions() => call('dns.suggestions');
  Future<bool> batteryOpen() => act('battery.open');
  Future<dynamic> configCheck(String content) =>
      call('config.check', {'content': content});
}

/// OpenVPN / OpenConnect sign-in challenges.
///
/// The three control calls are Dart-driven through the JSON action bus. Status
/// *changes* are pushed by Go as `vpnStatus` message-port events, forwarded by
/// KernelService to BoxEventBus; a screen can subscribe without polling, and a
/// sheet opened later reads the latest snapshot with [vpnStatus]. No answers or
/// credentials are cached here — the sheet owns the fields for its lifetime.
extension VpnAuthApi on BoxController {
  Future<ActionInvoker> _vpnKernel() async {
    final attached = kernel.attached;
    if (attached != null) return attached;
    try {
      await attachKernel(timeout: BoxController.kernelAttachTimeout);
    } catch (_) {
      // The engine may still be booting; the typed precondition below is the
      // one the UI shows, not the transport's internal wording.
    }
    return kernel.attached ??
        (throw const KernelProxyException(
          'The core is still starting. Try again in a moment.',
          unanswered: true,
        ));
  }

  /// The current endpoint statuses; `timeoutMs > 0` waits for a still-handshaking
  /// endpoint to settle. The wire is the core's raw JSON array.
  Future<List<Json>> vpnStatus({int timeoutMs = 0}) async {
    final raw = await (await _vpnKernel()).invoke<Object?>(
      ActionMethod.vpnStatus,
      data: timeoutMs > 0
          ? {'timeoutMs': timeoutMs}
          : const <String, dynamic>{},
    );
    if (raw is List) {
      return [
        for (final item in raw)
          if (item is Map) json(item),
      ];
    }
    return const <Json>[];
  }

  /// Installs the Go watcher. The first call posts one status push immediately;
  /// every later endpoint change is pushed as another `vpnStatus` event.
  Future<bool> vpnWatchStatus() async {
    final reply = json(
      await (await _vpnKernel()).invoke<Object?>(ActionMethod.vpnWatchStatus),
    );
    return reply['watching'] == true;
  }

  /// Answers one challenge. [answer] holds only the four documented keys —
  /// never log or persist it.
  Future<void> vpnSubmitChallenge(String tag, String id, Json answer) async {
    await (await _vpnKernel()).invoke<Object?>(
      ActionMethod.submitVPNChallenge,
      data: {'tag': tag, 'id': id, 'answer': answer},
    );
  }

  /// Gives up on one challenge.
  Future<void> vpnCancelChallenge(String tag, String id) async {
    await (await _vpnKernel()).invoke<Object?>(
      ActionMethod.cancelVPNChallenge,
      data: {'tag': tag, 'id': id},
    );
  }
}

/// The manual "Update resources" action, the Throne half of FlClash's
/// `ResourcesAction.updateAll` (lib/providers/actions/resources.dart): the core
/// refetches the running config's remote rule-sets.
extension ResourcesApi on BoxController {
  /// Runs the refetch and folds the answer into what the banner shows.
  ///
  /// Rule sets need a live instance: with the tunnel stopped the work is skipped
  /// ([ResourceUpdateReport.ruleSetsSkipped] says so) instead of producing the
  /// control's typed refusal.
  Future<ResourceUpdateReport> updateResources() async {
    final coreRunning = running;
    Map<String, dynamic>? ruleSets;
    Object? ruleSetsFailure;
    if (coreRunning) {
      try {
        ruleSets = await kernel.updateRuleSets();
      } catch (error) {
        ruleSetsFailure = error;
      }
    }
    return foldResourceUpdate(
      coreRunning: coreRunning,
      ruleSets: ruleSets,
      ruleSetsFailure: ruleSetsFailure,
    );
  }
}

/// One manual "Update resources" run, as the routing screen reports it.
///
/// Pure data: the page decides the wording, this type only says what happened.
class ResourceUpdateReport {
  const ResourceUpdateReport({
    required this.coreRunning,
    required this.ruleSetsUpdated,
    required this.ruleSetsError,
    required this.ruleSetsFailure,
  });

  /// The dashboard said the tunnel was up when the action started.
  final bool coreRunning;

  /// Rule sets the core fetched and cached.
  final int ruleSetsUpdated;

  /// The core's own failure text for individual sets (empty when every one was
  /// fetched); the update partially succeeded, [ruleSetsUpdated] still counts.
  final String ruleSetsError;

  /// The rule-set call itself failed (no instance / transport): user-facing text
  /// from [BoxController.describe]. No count exists then.
  final String? ruleSetsFailure;

  /// Rule sets were not attempted because the core is stopped.
  bool get ruleSetsSkipped => !coreRunning;

  /// Everything that was attempted fully succeeded.
  bool get clean => ruleSetsFailure == null && ruleSetsError.isEmpty;
}

/// Folds the raw answer of a manual "Update resources" run into
/// [ResourceUpdateReport]. Extracted so the counting is unit-testable without a
/// core or a channel.
ResourceUpdateReport foldResourceUpdate({
  required bool coreRunning,
  Map<String, dynamic>? ruleSets,
  Object? ruleSetsFailure,
}) {
  final rulesAnswer = ruleSets ?? const <String, dynamic>{};
  return ResourceUpdateReport(
    coreRunning: coreRunning,
    ruleSetsUpdated: coreRunning && ruleSetsFailure == null
        ? (rulesAnswer['updated'] as num?)?.toInt() ?? 0
        : 0,
    ruleSetsError: coreRunning && ruleSetsFailure == null
        ? rulesAnswer['error']?.toString() ?? ''
        : '',
    ruleSetsFailure: ruleSetsFailure == null
        ? null
        : BoxController.describe(ruleSetsFailure),
  );
}
