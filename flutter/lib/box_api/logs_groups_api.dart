part of '../box.dart';

extension LogsApi on BoxController {
  /// The host clears `core.log`; the FFI kernel rows live in this process and are not
  /// touched by the channel reset, so drop them here as well.
  Future<bool> logsClear() async {
    final cleared = await act('logs.clear');
    if (cleared) clearKernelLogs();
    return cleared;
  }

  Future<bool> logcatClear() => act('logs.logcat.clear');
}

extension GroupsApi on BoxController {
  /// Tests [tag] (a group or a node). [display] asks for the status card's
  /// show-only variant: the live result rides the dashboard's display-latency
  /// overlay instead of a document write + catalog reload, on a short
  /// single-attempt budget. Only meaningful for the running node.
  Future<bool> groupTest(
    dynamic tag, {
    List<int>? profileIds,
    bool display = false,
  }) {
    final arguments = <String, dynamic>{'tag': tag};
    if (profileIds != null) arguments['profileIds'] = profileIds;
    if (display) arguments['display'] = true;
    return act('groups.test', arguments);
  }

  /// Selects the member named by [group]/[tag]/[nodeId] (ADR 0008 S4).
  ///
  /// Dart resolves the member and its group from the profiles document it owns.
  /// The running core still flips a selector in place through the Go
  /// `groupsSelect` action, which skips the config rebuild; every other status
  /// (`not-found`, `not-a-selector`, `not-running`, no attached core) takes the
  /// rebuild path. In both cases the settled ids are mirrored into settings and
  /// projected into `profile_selection.json`; the document is what the next
  /// build reads. A failed mirror returns false without touching the document,
  /// so settings and the build source never disagree about a live switch that
  /// did not persist.
  Future<bool> groupSelect(dynamic group, dynamic tag, {int? nodeId}) async {
    final target = await profileDocuments.selectionTargetForMember(
      groupTag: group.toString(),
      nodeTag: tag.toString(),
      nodeId: nodeId,
    );
    if (target == null) return false;
    final arguments = <String, dynamic>{
      'group': group,
      'tag': tag,
      'nodeId': ?nodeId,
    };
    final attached = kernel.attached;
    if (attached != null) {
      try {
        final reply = json(
          await attached.invoke<Object?>(
            ActionMethod.groupsSelect,
            data: arguments,
          ),
        );
        if (reply['status'] == 'switched') {
          // The core already moved. A failed persistence write must not send
          // the caller down the reload path and throw that away; report it so
          // the next start not remembering the choice is visible.
          if (!await _mirrorSelection(target)) return true;
          await recordSelection(
            profileId: target.profileId,
            groupId: target.groupId,
          );
          await noteUserNodeSelection(target.profileId);
          return true;
        }
      } catch (_) {
        // An unanswered or refused action means the same thing as a non-switched
        // status: nothing live was changed. The fallback's own failure is what
        // gets reported, so this stays quiet.
      }
    }
    return _applySelectionTarget(target);
  }

  // ADR 0004 P4a: the five session controls moved to the JSON action bus. The
  // bus carries the same argument maps and the same reply shapes the channel
  // arms did, so callers see no change: `start`/`sort` return the host's bool
  // verdict (false = refused), `remove` returns {"removed": N}, and a host
  // failure is reported and flattened to false exactly as `act` did.
  //
  // There is no channel fallback: the test session needs a running core, the
  // same precondition `speedTestOutbounds` enforces. A cold start with no
  // kernel answers false / throws rather than calling handlers that no longer
  // exist on the host.
  //
  // `visible` is deliberately NOT here: it is the demand signal for the UI's
  // EventChannel feed (BoxDataSubscription -> _syncData), not a session control,
  // so it stays on `groups.testSession.visible` (see SpeedTestApi).

  /// Attaches the bus or throws the same precondition error the other kernel-only
  /// reads use; a speed run cannot start without the core it measures through.
  ActionInvoker get _sessionKernel {
    final k = kernel.attached;
    if (k == null) {
      throw StateError(
        'The test session needs the running core; start the VPN first',
      );
    }
    return k;
  }

  /// Runs one bus control and folds its verdict into [act]'s bool semantics:
  /// a boolean reply is returned verbatim, anything else means success, and a
  /// failure is reported and answered false (never mistaken for a start).
  Future<bool> _sessionAct(ActionMethod method, [Json? args]) async {
    try {
      final reply = await _sessionKernel.invoke<Object?>(method, data: args);
      return reply is bool ? reply : true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  Future<bool> groupTestSessionStartChecked(Json args) =>
      _sessionAct(ActionMethod.speedTestSessionStart, args);
  Future<bool> groupTestSessionStop() =>
      _sessionAct(ActionMethod.speedTestSessionStop);
  Future<bool> groupTestSessionSort(dynamic groupId) =>
      _sessionAct(ActionMethod.speedTestSessionSort, {'groupId': groupId});
  Future<dynamic> groupTestSessionRemove(List<dynamic> ids) => _sessionKernel
      .invoke<Object?>(ActionMethod.speedTestSessionRemove, data: {'ids': ids});
  Future<bool> groupTestSessionDismiss() =>
      _sessionAct(ActionMethod.speedTestSessionDismiss);
}
