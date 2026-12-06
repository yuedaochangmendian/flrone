part of '../box.dart';

/// Semantic facade (Bettbox `ClashCore`-style): folds the scattered raw bridge
/// invocations — a bare name string plus an argument map — into typed, discoverable methods,
/// so the name is checked at compile time and the parameter shape lives in one place.
/// Grouped by domain as `extension`s on [BoxController].
///
/// The kernel operations (service lifecycle, mode, selection, WARP) take the FFI
/// path first — Dart drives the core directly when the rebuilt core is present —
/// and fall back to the method channel otherwise.

Future<bool> _kernelOp(BoxController box, Future<void> Function() body) async {
  try {
    await body();
    return true;
  } catch (error) {
    box.report(error);
    return false;
  }
}

/// The integer id a wire value stands for (the channel sends numbers, a test
/// may pass a string).
int _idOf(dynamic id) =>
    id is num ? id.toInt() : int.tryParse('${id ?? ''}') ?? 0;

/// Like [_kernelOp], but a request the kernel never answered is rethrown.
///
/// The start/stop toggle needs the distinction: an unanswered start keeps its
/// optimistic state (the heartbeat recovery converges it), while an explicit
/// refusal rolls back and reports. [_kernelOp] flattens both to false.
Future<bool> _serviceOp(BoxController box, Future<void> Function() body) async {
  try {
    await body();
    return true;
  } catch (error) {
    if (kernelUnanswered(error)) rethrow;
    box.report(error);
    return false;
  }
}

/// One subscription refresh's enqueue result.
///
/// A refusal is answered here (rather than announced as a snackbar) so a caller
/// that runs N refreshes can list the failures in one place. The download's own
/// errors are not part of this: they arrive later as `subscriptionReport`
/// events, which a collecting run holds too.
class ConfigurationUpdateResult {
  const ConfigurationUpdateResult({this.error});
  final String? error;
  bool get ok => error == null;
}

extension ConfigurationsApi on BoxController {
  // ADR 0005 final stage: profiles/groups are Dart-owned data, written through
  // `profiles.applyDocument` into `ConfigurationStore`. Eight document-only ops
  // (`stats`, `reorder`, `clearTestResults`, `nodeList`, `nodeReorder`, and the
  // configuration editor's `config`/`read`/`write`) are Dart-owned too now —
  // see [ConfigurationDocumentService]; they no longer cross this boundary. S7 moved
  // the auto-selector editor's document ops (`info`/`save`/`pin`/`create`) to
  // the same service as well. What still crosses needs the stored profile codec
  // (the Go importer/normalizer/validator/exporter actions), the subscription
  // queue, the host's selection setting, the auto-selector runtime (status/
  // recheck/the pin notice), or one of the narrow side effects
  // (`sort.reposition`, `revision.edit`, `subscription.schedule`): ONE
  // `profiles.platform` call with `{op, payload}`. `FlroneProfileDuty.kt` lists
  // the ops; tools/diagnostics/platform_duty_audit.py holds the two sides
  // together, so an op cannot drift or go dead.
  Future<dynamic> configurationPlatform(String op, [Json payload = const {}]) =>
      call('profiles.platform', {'op': op, 'payload': payload});

  /// One duty op folded into [act]'s bool semantics: a failure is reported and
  /// answered false, never mistaken for success.
  Future<bool> _configurationDutyAct(
    String op, [
    Json payload = const {},
  ]) async {
    try {
      await configurationPlatform(op, payload);
      // A successful profile/group write invalidates the picker's cached node
      // rows even when the host has not pushed a `state` aspect yet. Read-only
      // duties also land here; an extra cache miss is harmless.
      invalidateGroupNodesCache();
      return true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  /// The same bool semantics for the Dart-owned document ops: a write failure
  /// is reported, never mistaken for success.
  Future<bool> _profileDocumentWrite(Future<void> Function() write) async {
    try {
      await write();
      invalidateGroupNodesCache();
      return true;
    } catch (error) {
      report(error);
      return false;
    }
  }

  Future<dynamic> configurationDecodeIntent(String uri) =>
      configurationPlatform('decodeIntent', {'uri': uri});

  /// The auto-selector editor's document half is Dart-owned now (S7): the row's
  /// `outbound_json` lives in the same `profiles.json` the store owns, so the
  /// seed reads locally and the writes relay to the service engine's document
  /// owner (`relayDocument`) instead of crossing `profiles.platform`. What
  /// stays on the platform boundary is only the runtime shadow: the live status
  /// read, a recheck request and the pin notice the running core would apply.
  Future<Json> autoSelectorInfo(dynamic id) async =>
      json(await profileDocuments.autoSelectorInfo(_idOf(id)));

  Future<dynamic> autoSelectorStatus() =>
      configurationPlatform('autoSelectorStatus');

  /// Stores the pin in the Dart document, then lets the host report it to the
  /// runtime shadow (the live core belongs to the service engine).
  Future<dynamic> autoSelectorPin(dynamic id, dynamic memberId) async {
    final member = _idOf(memberId);
    final reply = await relayDocument('autoSelectorPin', <String, dynamic>{
      'id': _idOf(id),
      'memberId': member,
    });
    await configurationPlatform('autoSelectorRuntimePin', {'memberId': member});
    return reply;
  }

  Future<dynamic> autoSelectorRecheck() =>
      configurationPlatform('autoSelectorRecheck');

  Future<dynamic> autoSelectorSave(dynamic id, Json value) => relayDocument(
    'autoSelectorSave',
    <String, dynamic>{'id': _idOf(id), 'value': value},
  );

  Future<dynamic> autoSelectorCreate(dynamic groupId, {String? name}) =>
      relayDocument('autoSelectorCreate', <String, dynamic>{
        'groupId': groupId,
        'name': ?name,
      });

  /// A subscription refresh is *enqueued*, not awaited: the Kotlin `update` op
  /// hands the download to the service engine's Dart queue and returns at once,
  /// and the real outcome arrives later as `subscriptionReport` events (log
  /// surface + notification). The old retryCall wrapper pretended to bound a
  /// download it never touched — two attempts against the enqueue, a 60 s timeout
  /// against a call that returns in milliseconds. Failures are reported by the
  /// event stream; retry here means "tap refresh again". The host answers an
  /// error for a URL its/Dart's readers cannot fetch (an unsupported scheme).
  Future<bool> configurationUpdate(dynamic id) async {
    final outcome = await configurationUpdateOutcome(id);
    final error = outcome.error;
    if (error != null) report(error);
    return outcome.ok;
  }

  /// The enqueue half of [configurationUpdate] without the snackbar: the host's
  /// refusal is answered to the caller, which is what lets "Update all" collect
  /// per-profile outcomes into one result instead of N transient messages.
  ///
  /// W1 follow-up: this engine hosts the subscription queue next to the
  /// document owner, so the enqueue takes the LOCAL runtime directly — no
  /// Dart→Kotlin→Dart round trip through the `update` duty and the
  /// `ui_subscriptions` channel that would land on this same runtime anyway.
  /// The event/report surfaces are identical either way.
  Future<ConfigurationUpdateResult> configurationUpdateOutcome(
    dynamic id,
  ) async {
    final gid = _idOf(id);
    final runtime = subscriptionRuntime;
    if (runtime != null) {
      try {
        final accepted = await runtime.refresh(gid, showDiff: true);
        if (!accepted) {
          // FD-07: the queue's per-gid dedupe also answers false. Distinguish
          // "already queued/running" from "no such subscription" so the user
          // is not told a live subscription does not exist.
          return ConfigurationUpdateResult(
            error: runtime.isSubscriptionQueued(gid)
                ? 'The subscription update is already queued'
                : 'No such subscription to update',
          );
        }
        return const ConfigurationUpdateResult();
      } catch (error) {
        return ConfigurationUpdateResult(error: BoxController.describe(error));
      }
    }
    // No local runtime (a harness without the owner install, or an engine that
    // never owned the document): the Kotlin duty routes the command to
    // whichever engine owns the document.
    try {
      await configurationPlatform('update', {'id': id});
      return const ConfigurationUpdateResult();
    } catch (error) {
      return ConfigurationUpdateResult(error: BoxController.describe(error));
    }
  }

  /// Bettbox's missed-update catch-up (`checkAndUpdateMissedProfiles`): ask the
  /// host which subscriptions are past their automatic interval and enqueue
  /// them on this engine's queue. The host's due rule stamps only successful
  /// updates and allows the same one-minute grace as Bettbox, so a failed poll
  /// cannot defer the next foreground catch-up by a whole interval. This only
  /// makes sense on the engine that owns the document (`installDocumentOwner`
  /// installed the runtime); elsewhere the caller has no queue to write through
  /// and the answer is 0.
  ///
  /// The refresh is automatic, so `foreground` is false: the queue only
  /// promotes to a foreground service for user-requested updates. The returned
  /// count is the number of gids handed to the queue, not the number of
  /// successful downloads (those arrive later as `subscriptionReport` events).
  Future<int> refreshDueSubscriptions() async {
    final runtime = subscriptionRuntime;
    if (runtime == null) return 0;
    final reply = await configurationPlatform('subscription.due');
    final gids = dueGidsFromReply(reply);
    if (gids.isEmpty) return 0;
    await runtime.refreshMany(gids, foreground: false);
    return gids.length;
  }

  /// Profile/group writes invalidate the cached node catalog even before the
  /// host pushes its state aspect. Reads (nodeConfig/nodeTuningInfo,
  /// configurationConfig) deliberately do not.
  Future<dynamic> _nodeWrite(String op, Json payload) async {
    final result = await configurationPlatform(op, payload);
    invalidateGroupNodesCache();
    return result;
  }

  /// The share link of one node. The Go `profileExport` slice owns every
  /// link-bearing stored type; the reply's `link`/`jsonLink` fields are used
  /// generically (`link` only when it looks like a URI, so Direct's
  /// query-only form keeps the loss-less JSON link). custom/chain/autoselector
  /// answer the stored document's `throne://add/` JSON link.
  Future<dynamic> nodeLink(String group, String tag, dynamic nodeJson) async {
    final target = await profileDocuments.selectionTargetForMember(
      groupTag: group,
      nodeTag: tag,
    );
    if (target != null) {
      final row = await profileDocuments.nodeRow(target.profileId);
      final attached = kernel.attached;
      if (row != null && attached != null) {
        try {
          final reply = json(
            await attached.invoke<Object?>(
              ActionMethod.profileExport,
              data: <String, dynamic>{
                'json': row.outboundJson,
                if (row.name != null) 'name': row.name,
              },
            ),
          );
          if (reply['supported'] == true) {
            final link = nodeJson == true
                ? reply['jsonLink']
                : (reply['link']?.toString().contains('://') == true
                      ? reply['link']
                      : reply['jsonLink']);
            if (link is String && link.isNotEmpty) return link;
          }
        } catch (_) {
          // The action is the fast path: the platform duty below answers with
          // the same Go exporter over the stored row when the Dart selection
          // cannot resolve the target, or the action bus is not attached.
        }
      }
    }
    return _nodeWrite('nodeLink', {
      'group': group,
      'tag': tag,
      'json': nodeJson,
    });
  }

  Future<dynamic> nodeDelete(dynamic id) =>
      _nodeWrite('nodeDelete', {'id': id});

  /// Merges the picked profile cards into one new profile. The kernel combines
  /// the cards' stored sing-box documents (the `profileMerge` action reads
  /// profiles.json itself) and answers the merged document with a warning list
  /// (renamed tags, sections kept from one profile and dropped from another);
  /// Dart then creates the merged row through the document owner
  /// (`relayDocument`), so profiles.json stays Dart-owned (ADR 0005/0006).
  ///
  /// The action bus is asked first and the host duty answers over the same Go
  /// action while the bus is not attached — the nodeLink pattern, without a
  /// Kotlin fallback implementation because the merge has no second codec.
  Future<Json> profileMerge(List<int> groupIds, {String name = ''}) async {
    final ids = await profileDocuments.mergeRowIdsForGroups(groupIds);
    final merged = await _invokeProfileMerge(ids, name);
    if (merged['supported'] != true) {
      throw StateError(
        '${merged['reason'] ?? 'the profiles cannot be merged'}',
      );
    }
    final created = json(
      await relayDocument('profileMergeCreate', <String, dynamic>{
        'name': name,
        'json': merged['json'],
      }),
    );
    return <String, dynamic>{
      ...created,
      'warnings': merged['warnings'] ?? const <String>[],
      'outbounds': merged['outbounds'] ?? 0,
      'rules': merged['rules'] ?? 0,
    };
  }

  /// The merge action over the two transports: the attached Dart bus first,
  /// the host's `profiles.platform` duty second. Both run the same Go action;
  /// only the transport differs, so the reply shape is shared.
  Future<Json> _invokeProfileMerge(List<int> ids, String name) async {
    final attached = kernel.attached;
    if (attached != null) {
      try {
        return json(
          await attached.invoke<Object?>(
            ActionMethod.profileMerge,
            data: <String, dynamic>{'ids': ids, 'name': name},
          ),
        );
      } catch (_) {
        // The host duty below answers the same action when the Dart bus is
        // not attached (or this instance just detached).
      }
    }
    return json(
      await configurationPlatform('profileMerge', {'ids': ids, 'name': name}),
    );
  }

  /// The node's canonical stored document. [stripUnsupported] asks the host for
  /// the lossy view (unknown fields removed) that a confirmed strip-save writes;
  /// the default view stays strict.
  Future<dynamic> nodeConfig(dynamic id, {bool stripUnsupported = false}) =>
      configurationPlatform('nodeConfig', {
        'id': id,
        if (stripUnsupported) 'stripUnsupported': true,
      });

  /// Saves one node document. [stripUnsupported] is the editor's explicit,
  /// user-confirmed lossy retry: the host removes the fields this build does not
  /// model before saving. The default save path stays strict.
  Future<dynamic> nodeUpdate(
    dynamic id,
    String name,
    String content, {
    bool stripUnsupported = false,
  }) => _nodeWrite('nodeUpdate', {
    'id': id,
    'name': name,
    'content': content,
    if (stripUnsupported) 'stripUnsupported': true,
  });
  Future<dynamic> nodeTuningInfo(dynamic id) =>
      configurationPlatform('nodeTuningInfo', {'id': id});
  Future<dynamic> nodeTuningSave(dynamic id, Json value) =>
      _nodeWrite('nodeTuningSave', {'id': id, 'value': value});

  /// The configuration editor's manifest: the group row as its JSON document,
  /// the optimistic-lock revision, the pretty text the details page parses and
  /// the card's stats. Dart-owned now ([ConfigurationDocumentService.config]) — no
  /// host round trip, so no cache invalidation either.
  Future<Json> configurationConfig(dynamic id) async =>
      json(await profileDocuments.config(_idOf(id)));

  /// The same manifest as plain text for export/share (no stats, no second
  /// pretty-print pass).
  Future<String> configurationRead(dynamic id) =>
      profileDocuments.read(_idOf(id));

  /// Applies an edited manifest. S6: the WHOLE op runs inside the owner's
  /// write path — the revision guard, key whitelist and node-membership checks,
  /// the `revision.edit` intent bump before the edit, the URL-edit hook on a
  /// URL change, and the catalog push. The UI never splits this into a local
  /// read-then-row-upsert; one relay op carries the exact document op.
  Future<Json> configurationWrite(
    dynamic id,
    String content,
    dynamic revision,
  ) async {
    final reply = await relayDocument('configurationWrite', <String, dynamic>{
      'id': _idOf(id),
      'content': content,
      if (revision is String) 'revision': revision,
    });
    invalidateGroupNodesCache();
    return json(reply);
  }

  /// Clears the group's stored test results in the owner's document; the narrow
  /// Kotlin `sort.reposition` duty runs inside the owner's write path too.
  Future<bool> configurationClearTestResults(dynamic id) async =>
      _profileDocumentWrite(
        () => relayDocument('configurationClearTestResults', <String, dynamic>{
          'id': _idOf(id),
        }),
      );
  Future<bool> configurationDelete(dynamic id) =>
      _configurationDutyAct('delete', {'id': id});

  /// The settings mirror for a Dart-resolved selection (ADR 0008 S4): the host
  /// writes `selectedProxy`/`currentProfile`/`current_group` and refreshes the
  /// rows, but never broadcasts or reloads. Returns false when the row vanished
  /// between resolution and the write.
  Future<bool> _mirrorSelection(ConfigurationSelectionTarget target) async {
    try {
      final reply = await configurationPlatform('selection.mirror', {
        'profileId': target.profileId,
        'groupId': target.groupId,
      });
      return reply != false;
    } catch (error) {
      report(error);
      return false;
    }
  }

  /// The selection is Dart-owned now: resolve the member/group from the
  /// profiles document, mirror the choice into settings, project it into
  /// `profile_selection.json`, then let the running core rebuild from it.
  ///
  /// FD-08: the resolution reads the profiles document and can throw (IO
  /// failure, corrupt JSON). That error is caught and reported like every
  /// other API failure — it must not escape into the page callback (or the
  /// restore path's `unawaited` closure) as an unhandled async error.
  Future<bool> configurationSwitchRelative(int step) async {
    final ConfigurationSelectionTarget? target;
    try {
      final current = await currentSelectionMemberId();
      target = await profileDocuments.selectionNeighbour(current, step);
    } catch (error) {
      report(error);
      return false;
    }
    if (target == null) return false;
    return _applySelectionTarget(target);
  }

  Future<bool> configurationSelect(dynamic id) async {
    final ConfigurationSelectionTarget? target;
    try {
      target = await profileDocuments.selectionTargetForGroup(
        _idOf(id),
        preferredProfileId: selectedMemberId,
      );
    } catch (error) {
      report(error);
      return false;
    }
    if (target == null) return false;
    return _applySelectionTarget(target);
  }

  /// Selects a member row by its profile id. The speed panel's ranking passes
  /// member ids; a profile card passes group ids (`configurationSelect`), so the
  /// two id spaces need explicit entry points.
  Future<bool> configurationSelectProfile(dynamic id) async {
    final ConfigurationSelectionTarget? target;
    try {
      target = await profileDocuments.selectionTargetForProfile(_idOf(id));
    } catch (error) {
      report(error);
      return false;
    }
    if (target == null) return false;
    return _applySelectionTarget(target);
  }

  /// The shared tail of every Dart-owned selection: mirror the settled ids into
  /// settings, project them into `profile_selection.json`, then let the running
  /// core rebuild. Ordering is deliberate: settings first, so a crash between
  /// the two still leaves the newer choice for `config.prepare` to resolve;
  /// the document is the build's only selection source and is repaired inside
  /// `_buildConfig` even if this write is missed.
  Future<bool> _applySelectionTarget(
    ConfigurationSelectionTarget target,
  ) async {
    if (!await _mirrorSelection(target)) return false;
    await recordSelection(profileId: target.profileId, groupId: target.groupId);
    if (kernel.ffiMode) {
      await kernel.onSelectionChanged();
    } else if (running) {
      await serviceReload();
    }
    return true;
  }

  /// SAF picker: platform UI, not profile data.
  Future<dynamic> configurationImportFile() => call('files.pickProfile');
  Future<dynamic> createNode(dynamic type) =>
      _nodeWrite('createNode', {'type': type});
  Future<dynamic> nodeCreate(Json value) => _nodeWrite('nodeCreate', value);

  /// Adds many nodes in one document edit (one MethodChannel call + one file
  /// write); the answer carries `{added, failures}`.
  Future<dynamic> nodeCreateBatch(List<Json> nodes) =>
      _nodeWrite('nodeCreateBatch', {'nodes': nodes});

  /// The node page's list: the single-node container's rows in list order.
  /// S6: `nodeList` PRUNES empty containers, so it is a write and runs in the
  /// owner; the reply keeps the old `{groupId, groupName, nodes}` shape. The
  /// editor reads the full document locally through [configurationConfig].
  Future<Json> nodeList() async =>
      json(await relayDocument('configurationNodeList'));

  /// Reorders the node page's list to [ids] (the container group's member order
  /// in the profiles document). S6: the serialized document edit runs in the
  /// owner; the next [nodeList] answers the saved sequence.
  Future<bool> nodeReorder(int groupId, List<dynamic> ids) =>
      _profileDocumentWrite(
        () => relayDocument('nodeReorder', <String, dynamic>{
          'groupId': groupId,
          'ids': [for (final id in ids) _idOf(id)],
        }),
      );

  /// Single-node import: one share link, a list of them or a base64
  /// subscription → `{nodes: [{name, type, json}], skipped, messages}`.
  Future<Json> nodeParse(String text) async =>
      json(await configurationPlatform('nodeParse', {'text': text}));
  /// Saves the profile/group form. The host answers `{id, warning}`: `id` is the
  /// stored group, `warning` is a soft failure (empty otherwise) — today a URL
  /// edit whose immediate refresh could not be dispatched, which used to be
  /// log-only and left the editor showing stale nodes until the next poll
  /// (KB-13). The banner shows it and the id is still what this returns, so
  /// every caller keeps the bare-id contract; a plain id (an older host) is
  /// passed straight through.
  Future<dynamic> configurationSave(Json value) async {
    final reply = await configurationPlatform('save', value);
    invalidateGroupNodesCache();
    if (reply is Map) {
      final warning = reply['warning']?.toString() ?? '';
      if (warning.isNotEmpty) showMessage(warning);
      return reply['id'];
    }
    return reply;
  }

  Future<bool> configurationReorder(List<dynamic> ids) => _profileDocumentWrite(
    () => relayDocument('configurationReorder', <String, dynamic>{
      'ids': [for (final id in ids) _idOf(id)],
    }),
  );
}

/// The global rule table as one consistent snapshot: the rules plus the
/// revision and content digest Go stamped on them. A patch is only valid while
/// [version] still matches the store's revision.
class RouteRulesSnapshot {
  const RouteRulesSnapshot(this.rules, this.version, this.etag);

  final List<Json> rules;
  final int version;
  final String etag;

  factory RouteRulesSnapshot.fromWire(Object? wire) {
    final answer = json(wire);
    return RouteRulesSnapshot(
      [for (final entry in rows(answer['rules'])) entry],
      (answer['version'] as num?)?.toInt() ?? 0,
      answer['etag']?.toString() ?? '',
    );
  }
}

/// One incremental edit to the global rule table. [added] rows get a fresh id
/// from Go; [updated] and [deleted] name rows by the id they were loaded with;
/// [order] is the complete display order by id (empty means keep the existing
/// order and append the additions).
class RouteRulesPatch {
  const RouteRulesPatch({
    required this.baseVersion,
    this.added = const [],
    this.updated = const [],
    this.deleted = const [],
    this.order = const [],
  });

  final int baseVersion;
  final List<Json> added;
  final List<Json> updated;
  final List<int> deleted;
  final List<int> order;

  Json toWire() => <String, dynamic>{
    'baseVersion': baseVersion,
    'added': added,
    'updated': updated,
    'deleted': deleted,
    'order': order,
  };
}

/// The result of an accepted patch: the new revision and digest, plus counts.
class RouteRulesPatchResult {
  const RouteRulesPatchResult(
    this.version,
    this.etag, {
    this.added = 0,
    this.updated = 0,
    this.deleted = 0,
    this.ids = const [],
  });

  final int version;
  final String etag;
  final int added;
  final int updated;
  final int deleted;

  /// The ids Go assigned to the patch's `added` rows, in order. The editor
  /// attaches these to its draft so the next patch has a correct base.
  final List<int> ids;

  factory RouteRulesPatchResult.fromWire(Object? wire) {
    final answer = json(wire);
    return RouteRulesPatchResult(
      (answer['version'] as num?)?.toInt() ?? 0,
      answer['etag']?.toString() ?? '',
      added: (answer['added'] as num?)?.toInt() ?? 0,
      updated: (answer['updated'] as num?)?.toInt() ?? 0,
      deleted: (answer['deleted'] as num?)?.toInt() ?? 0,
      ids: [
        for (final id
            in answer['ids'] is List
                ? answer['ids'] as List
                : const <Object?>[])
          (id as num).toInt(),
      ],
    );
  }
}

/// A refused patch because the store moved since the snapshot was taken. The
/// kernel is the sole writer, so the conservative response is to reload and
/// reapply the user's edit — never a silent merge or an id renumber.
class RouteRulesStale implements Exception {
  const RouteRulesStale(this.currentVersion, this.etag, this.message);

  final int currentVersion;
  final String etag;
  final String message;

  /// Recognises the typed stale payload from a [KernelProxyException.details]
  /// map, whether it crossed the in-process bus or the isolate IPC link.
  static RouteRulesStale? fromError(Object? error) {
    if (error is RouteRulesStale) return error;
    if (error is! KernelProxyException) return null;
    final details = error.details;
    if (details is! Map || details['kind'] != 'stale') return null;
    return RouteRulesStale(
      (details['version'] as num?)?.toInt() ?? 0,
      details['etag']?.toString() ?? '',
      error.message,
    );
  }

  @override
  String toString() =>
      'RouteRulesStale(version=$currentVersion, etag=$etag): $message';
}
