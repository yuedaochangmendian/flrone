// The document-only profile ops that moved off `profiles.platform`.
//
// `stats`, `reorder`, `clearTestResults`, `nodeList` and `nodeReorder` read or
// edit the same `profiles.json` document Dart owns; their Kotlin handlers either
// re-read Dart's document or forwarded their write back through
// `DartProfileWriter`. The configuration editor's three ops — `config`, `read`
// and `write` (the group manifest: name/url/autoUpdate/updateIntervalMinutes and
// the node list) — are the same document, so they are here as well. They all run
// on the existing [ConfigurationStore]: still one writer, one atomic edit, no
// second document.
//
// Host interactions that deliberately stay (all narrow, none a second writer):
//
//  * `sort.reposition` — clearing test results also repositions rows in a group
//    kept sorted BY_TEST_RESULT/BY_LATENCY ([GroupSort] in Kotlin). Those sort
//    keys read the parsed outbound model (type/name/address/security) Dart does
//    not have, so [clearTestResults] clears the document and then asks the host
//    for that one narrow action. The alternative — a Dart re-implementation of
//    GroupSort — is the second model ADR 0002 forbids; port it before moving the
//    duty.
//  * `revision.edit` — [write] is a user edit of the group, and
//    `GroupRevisions`' newest-intent counter (Kotlin, in memory) must move
//    *before* the document does: a subscription answer already downloading would
//    otherwise apply over the edit. It is an intent bump, not a write.
//  * `subscription.schedule` — kept as the URL-edit hook for the document
//    service contract. There is no poller to re-plan any more (the UI engine's
//    24 h foreground timer reads the current group rows each time), so the host
//    arm is a no-op.
//  * `data.refresh` — Kotlin reads the same document through DartProfileStore's
//    mtime cache. Every write here calls the existing refresh path (which
//    invalidates that cache and schedules the catalog push), so Kotlin readers
//    never answer pre-write rows. Dart-local reads never need it.
//
// Wire results are the ones the pages consume:
//  * `stats`          -> {groups: 1, outbounds, rules}
//  * `nodeList`       -> {groupId, groupName, nodes: [{id, name, type, delay, testedAt}]}
//  * `config`         -> {content, formatted, revision, stats}
//  * `read`           -> the same manifest text `config.content` carries
//  * the other ops    -> no reply (the facades answer their own bool).

import 'dart:convert';
import 'dart:io';

import 'auto_selector_document.dart';
import 'configuration_store.dart';
import 'configuration_store_source.dart';

/// The host-side `data.refresh` (Kotlin invalidates its document cache and
/// schedules the catalog push).
typedef ConfigurationDocumentRefresh = Future<void> Function();

/// The one narrow Kotlin duty left from `clearTestResults`: GroupSort's
/// test-result reposition (`profiles.platform` op `sort.reposition`).
typedef ConfigurationTestResultReposition = Future<void> Function(int groupId);

/// The user-save intent bump (`profiles.platform` op `revision.edit`,
/// `GroupRevisions.edit`): an answer already downloading is stale from then on.
typedef ConfigurationGroupEditBegin = Future<void> Function(int groupId);

/// The URL-edit hook (`profiles.platform` op `subscription.schedule`). The
/// host arm is a no-op now: the UI engine's 24 h foreground timer reads the
/// current group rows, so there is no poller to re-plan.
/// FD-10: the URL-edit hook. Carries the edited group id so the UI engine can
/// enqueue the one refresh a URL edit needs (Kotlin's form save dispatches the
/// same `subscription.refresh` with `showDiff: false`).
typedef ConfigurationSubscriptionReschedule = Future<void> Function(
  int groupId,
);

/// Reads `global_route_rules.json`'s rows, or null when the document is
/// missing/unreadable. Injected by tests; the default reads the file.
typedef ConfigurationRouteRulesReader =
    Future<List<Map<String, Object?>>?> Function(String documentsDir);

/// The localized default group name (`data.path`'s `defaultGroupName`).
typedef ConfigurationDefaultGroupNameReader = Future<String> Function();

/// A refused document operation, carrying the user-facing text the Kotlin duty
/// answered through `PlatformException.message`. [toString] is the message alone
/// so the pages' error banners render it unchanged.
class ConfigurationDocumentFailure implements Exception {
  const ConfigurationDocumentFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

/// ADR 0008 P1-5: the single selection document Dart owns.
///
/// `documents/profile_selection.json` is the hand-off from Dart (the only writer)
/// to Go's config build and Kotlin's `config.prepare` (readers only). The exact
/// wire shape is a contract — Go and Kotlin parse these four keys, so no field
/// is added or renamed without updating both readers:
///
///     {"version":1,"selectedProfileId":N,"currentGroupId":N,"updatedAt":epochMs}
///
/// `selectedProfileId` is the *member* id (the row Go builds), `currentGroupId`
/// the group holding that member (the catalog's `selectedGroupId`, which can
/// legitimately differ from settings `current_group` — the UI's browsed tab).
/// During migration readers use the document only when it agrees with settings
/// on the member id, or when settings has no selection (upgrade); an absent,
/// malformed or member-disagreeing document falls back to settings, so an app
/// upgrade never has to rewrite it at install time. S4 drops the gate and makes
/// the document the sole read source.
const int profileSelectionDocumentVersion = 1;
const String profileSelectionFileName = 'profile_selection.json';

/// The parsed, validated selection a [ProfileSelectionDocument.read] returned.
class ConfigurationSelectionState {
  const ConfigurationSelectionState({
    required this.selectedProfileId,
    required this.currentGroupId,
    required this.updatedAt,
  });

  final int selectedProfileId;
  final int currentGroupId;
  final int updatedAt;
}

/// A write was refused because the on-disk selection moved since the caller
/// last read it ([ProfileSelectionDocument.writeObserved]). [current] carries
/// the on-disk state that won, so the loser can adopt it instead of retrying
/// blind.
class StaleSelectionWriteException implements Exception {
  const StaleSelectionWriteException(this.current);

  final ConfigurationSelectionState? current;

  @override
  String toString() =>
      'stale profile_selection write; the document holds '
      '${current == null ? 'no selection' : 'profile ${current!.selectedProfileId} in group ${current!.currentGroupId}'}';
}

/// The Dart-owned selection document and its one atomic writer.
///
/// A [ConfigurationStoreFs] seam keeps it testable in memory; production uses
/// the same [IoConfigurationStoreFs] (temp file + flush + rename) as
/// `profiles.json`, so readers never see a half-written selection.
class ProfileSelectionDocument {
  ProfileSelectionDocument(this.documentsDir, {ConfigurationStoreFs? fs})
    : _fs = fs ?? const IoConfigurationStoreFs();

  final String documentsDir;
  final ConfigurationStoreFs _fs;

  /// `<filesDir>/documents/profile_selection.json` — the same directory
  /// [ConfigurationStoreSource.store] resolves for `profiles.json`.
  String get path =>
      '$documentsDir${Platform.pathSeparator}'
      '$profileSelectionFileName';

  /// Reads the current selection document, or null when it is absent or
  /// malformed. Dart hydrates its publish cache from this so a fresh UI process
  /// does not rewrite the file (and invalidate the applied-config fingerprint)
  /// when the selection has not changed.
  Future<ConfigurationSelectionState?> read() async {
    if (!await _fs.exists(path)) return null;
    try {
      final decoded = jsonDecode(await _fs.read(path));
      if (decoded is! Map) return null;
      final version = (decoded['version'] as num?)?.toInt() ?? 0;
      final selected = (decoded['selectedProfileId'] as num?)?.toInt() ?? 0;
      final group = (decoded['currentGroupId'] as num?)?.toInt() ?? -1;
      final updatedAt = (decoded['updatedAt'] as num?)?.toInt() ?? 0;
      if (version != profileSelectionDocumentVersion ||
          selected <= 0 ||
          group < 0 ||
          updatedAt <= 0) {
        return null;
      }
      return ConfigurationSelectionState(
        selectedProfileId: selected,
        currentGroupId: group,
        updatedAt: updatedAt,
      );
    } on Object {
      // Malformed JSON or an unreadable file: the caller treats this exactly
      // like an absent document.
      return null;
    }
  }

  /// Atomically writes the selection. The caller passes the already-resolved
  /// ids and a clock so tests can pin [updatedAt]; production passes
  /// [DateTime.now].
  ///
  /// Unguarded: use [writeObserved] when the write must not land over a
  /// selection another engine wrote after this caller's last read.
  Future<void> write({
    required int selectedProfileId,
    required int currentGroupId,
    DateTime? now,
  }) async {
    final updatedAt = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final payload = jsonEncode(<String, dynamic>{
      'version': profileSelectionDocumentVersion,
      'selectedProfileId': selectedProfileId,
      'currentGroupId': currentGroupId,
      'updatedAt': updatedAt,
    });
    await _fs.write(path, payload);
  }

  /// The two engine isolates share this document from one process. A write
  /// whose decision was made before another engine wrote must not land over
  /// that newer selection: the caller passes the [ConfigurationSelectionState] it
  /// read (or null when it read an absent document) and the write is refused
  /// with a [StaleSelectionWriteException] — carrying the current on-disk
  /// state — the moment the file no longer matches that observation.
  ///
  /// The whole read-compare-write sequence runs inside
  /// [ConfigurationStoreFs.withExclusiveLock], which acquires `$path.lock` by
  /// atomic exclusive creation: the guard is cross-isolate and cross-process
  /// on every platform, so the window between the comparison and the write is
  /// closed even when the other engine writes from a separate isolate. The
  /// comparison reads the disk again *inside* the lock: a write observed
  /// before waiting for the lock must not overwrite a selection that landed
  /// while it waited. [write] itself stays unguarded (it is the write this
  /// method calls while holding the lock; locking there would deadlock).
  ///
  /// A filesystem on which the lock cannot be obtained is a degraded but
  /// usable path: the guard falls back to the unlocked sequence.
  ///
  /// The caller passes a clock so tests can pin [updatedAt]; production
  /// passes [DateTime.now].
  Future<void> writeObserved({
    required ConfigurationSelectionState? observed,
    required int selectedProfileId,
    required int currentGroupId,
    DateTime? now,
  }) => _fs.withExclusiveLock(path, () async {
    final current = await read();
    final same = current == null
        ? observed == null
        : observed != null &&
              current.selectedProfileId == observed.selectedProfileId &&
              current.currentGroupId == observed.currentGroupId &&
              current.updatedAt == observed.updatedAt;
    if (!same) {
      throw StaleSelectionWriteException(current);
    }
    await write(
      selectedProfileId: selectedProfileId,
      currentGroupId: currentGroupId,
      now: now,
    );
  });
}

/// Dedup + serialized-write controller for [ProfileSelectionDocument].
///
/// UI processes start with an empty cache; without hydration the first frame
/// would rewrite the file (new `updatedAt`) and invalidate the applied-config
/// fingerprint even though the selection did not change. Writes are chained so
/// two unawaited frames cannot finish out of order, and a failed write clears
/// the cached ids (only if they still name that failed write) so the next frame
/// retries.
class SelectionDocumentPublisher {
  SelectionDocumentPublisher(this.document);

  final ProfileSelectionDocument document;

  int _profileId = -1;
  int _groupId = -1;
  Future<void>? _hydrated;
  Future<void> _tail = Future.value();

  /// Hydrates the cache once from the on-disk document. Safe to call from
  /// every frame; the future is cached so only one read runs.
  Future<void> hydrate() => _hydrated ??= _doHydrate();

  Future<void> _doHydrate() async {
    final state = await document.read();
    if (state != null) {
      _profileId = state.selectedProfileId;
      _groupId = state.currentGroupId;
    }
  }

  /// Publishes [profileId]/[groupId] when they differ from the last known
  /// selection. Returns true when a write was enqueued (useful in tests).
  /// Writes serialize on [_tail]; a failure resets the cache so a later frame
  /// can retry, without touching a newer selection that arrived meanwhile.
  ///
  /// The write goes through [ProfileSelectionDocument.writeObserved] with the
  /// state the publisher just read, so a write whose decision was made before
  /// the service engine's projection landed is refused instead of overwriting
  /// that projection (and vice versa: the publisher's own later write wins
  /// over a projection that read an older document).
  Future<bool> publish({
    required int profileId,
    required int groupId,
    void Function(Object error)? onError,
  }) async {
    await hydrate();
    if (profileId <= 0 || (profileId == _profileId && groupId == _groupId)) {
      return false;
    }
    _profileId = profileId;
    _groupId = groupId;
    final write = _tail.catchError((_) {}).then((_) async {
      try {
        // Read at write time, inside the serialized chain: the observed state
        // must describe the disk the write lands on, not the one the frame
        // that decided this selection saw. One retry with a fresh observation
        // covers the microseconds-wide window where another engine's write
        // landed between this write's read and write with a *different*
        // selection: that foreign state is not this caller's intent, so it is
        // overwritten once — a second refusal means a writer is actively
        // racing us and adopting its state (below) is the only stable move.
        var observed = await document.read();
        try {
          await document.writeObserved(
            observed: observed,
            selectedProfileId: profileId,
            currentGroupId: groupId,
          );
          return;
        } on StaleSelectionWriteException {
          observed = await document.read();
          await document.writeObserved(
            observed: observed,
            selectedProfileId: profileId,
            currentGroupId: groupId,
          );
          return;
        }
      } on Object catch (error) {
        if (error is StaleSelectionWriteException) {
          // A second writer is actively winning the race. Its state is on
          // disk now; adopt it as ours so the next frame with the same
          // selection is deduped against reality rather than rewriting it.
          _profileId = error.current?.selectedProfileId ?? -1;
          _groupId = error.current?.currentGroupId ?? -1;
          return;
        }
        // Only roll back the cache if no newer selection has superseded this
        // write; otherwise the newer ids must stay so a frame can retry them.
        if (_profileId == profileId && _groupId == groupId) {
          _profileId = -1;
          _groupId = -1;
        }
        onError?.call(error);
      }
    });
    _tail = write;
    await write;
    return true;
  }
}

/// A resolved selection target: the member the core builds and the group that
/// holds it. ADR 0008 S4 resolves both from the Dart-owned profiles document;
/// the host only mirrors the answer into settings and the selection document
/// (Dart's projection) is written before the next build.
class ConfigurationSelectionTarget {
  const ConfigurationSelectionTarget({
    required this.profileId,
    required this.groupId,
  });

  final int profileId;
  final int groupId;
}

/// The Dart-owned half of the old `profiles.platform` document ops.
class ConfigurationDocumentService {
  ConfigurationDocumentService({
    required this.storeSource,
    required this.refreshCatalog,
    required this.repositionTestResults,
    required this.beginGroupEdit,
    required this.rescheduleSubscriptions,
    ConfigurationRouteRulesReader? readRouteRules,
    ConfigurationDefaultGroupNameReader? readDefaultGroupName,
  }) : _readRouteRules = readRouteRules ?? _readRouteRulesFromDisk,
       _readDefaultGroupName =
           readDefaultGroupName ?? _defaultGroupNameFallback;

  final ConfigurationStoreSource storeSource;
  final ConfigurationDocumentRefresh refreshCatalog;
  final ConfigurationTestResultReposition repositionTestResults;
  final ConfigurationGroupEditBegin beginGroupEdit;
  final ConfigurationSubscriptionReschedule rescheduleSubscriptions;
  final ConfigurationRouteRulesReader _readRouteRules;
  final ConfigurationDefaultGroupNameReader _readDefaultGroupName;

  /// Kotlin's `R.string.group_default_name` when the host cannot answer.
  static const String defaultGroupNameFallback = 'Default';

  String? _defaultGroupName;

  /// `FlroneProfiles.stats`: the group card's three counts.
  ///
  /// `groups` stays 1 (the card is one configuration), `outbounds` is the
  /// document's membership count and `rules` is the global rule table after
  /// [RouteManager]'s stale-outbound filter — a rule that names an outbound no
  /// longer in the document never reaches a build, so it is not counted.
  Future<Map<String, dynamic>> stats(int groupId) async {
    final store = await storeSource.store();
    final document = await store.document;
    var outbounds = 0;
    for (final profile in document.profiles) {
      if (profile.gid == groupId) outbounds++;
    }
    final rules = await _globalRuleCount(store, document);
    return <String, dynamic>{
      'groups': 1,
      'outbounds': outbounds,
      'rules': rules,
    };
  }

  /// `FlroneProfiles.reorder`: the profile grid's tab order.
  ///
  /// The listed ids come first (duplicates and ids absent from the document
  /// are dropped, as `GroupRepo.setDisplayOrder` did), the rest follow in their
  /// current order.
  Future<void> reorderGroups(List<int> ids) async {
    final store = await storeSource.store();
    final document = await store.document;
    final existing = <int>[for (final group in document.groups) group.id];
    final wanted = _distinct(ids);
    final ordered = <int>[
      ...wanted.where(existing.contains),
      ...existing.where((id) => !ids.contains(id)),
    ];
    if (ordered.isEmpty) {
      // No groups to order. The old Kotlin op still scheduled its catalog
      // refresh; keep that, but do not create a document for a no-op.
      await refreshCatalog();
      return;
    }
    await store.reorderGroups(ordered);
    await refreshCatalog();
  }

  /// `FlroneProfiles.clearGroupTestResults`: clear every member's stored test
  /// columns, then let Kotlin's kept sort reposition the rows.
  Future<void> clearTestResults(int groupId) async {
    final store = await storeSource.store();
    final document = await store.document;
    final hasMembers = document.profiles.any(
      (profile) => profile.gid == groupId,
    );
    if (hasMembers) {
      // The document edit is the whole write; `clearedTestResults()` mirrors
      // ProxyEntity.clearTestResults (traffic and outbound data survive).
      await store.clearGroupTestResults(groupId);
    }
    // The old path always posted its catalog reload; the refresh also
    // invalidates Kotlin's parsed snapshot before the sort duty reads it.
    await refreshCatalog();
    if (hasMembers) await repositionTestResults(groupId);
  }

  /// `FlroneProfiles.listNodes`: the single-node container's rows in list order.
  ///
  /// This is the port of the old prune as well: opening the page removes empty
  /// single-node containers an older build left behind (the two-container
  /// "Default" duplication). The delete is a plain document edit; the Kotlin
  /// `current_group` setting self-heals (`GroupRepo.currentId()` falls back to
  /// the first group when the stored id is gone), and an empty container cannot
  /// hold the selected/running profile, so no service stop or selection clear
  /// is needed — the one side effect `GroupRepo.delete` would have had.
  ///
  /// Known rendering difference from the Kotlin op: the wire's `name`/`type`
  /// come from the documented columns, not from re-parsing `outbound_json`.
  /// A row whose stored name is empty renders the protocol label instead of the
  /// parsed server address; a corrupt row renders its stored type instead of
  /// Kotlin's InvalidOutbound reason. Single nodes are created through the typed
  /// form or the importer, both of which store a name, so this only affects
  /// hand-edited documents.
  Future<Map<String, dynamic>> nodeList() async {
    final store = await storeSource.store();
    final document = await store.document;
    final defaultName = await _groupDefaultName();

    if (await _pruneEmptyNodeContainers(store, document, defaultName)) {
      // The old prune refreshed only when it actually removed a container.
      await refreshCatalog();
    }

    final containers = _containers(document.groups, defaultName);
    final container = containers.isEmpty ? null : containers.first;
    final groupId = container?.id ?? 0;
    final nodes = groupId > 0
        ? await store.profilesOfGroup(groupId)
        : const <NodeRow>[];
    return <String, dynamic>{
      'groupId': groupId,
      'groupName': container == null
          ? ''
          : _groupDisplayName(container, defaultName),
      'nodes': <Map<String, Object?>>[
        for (final node in nodes)
          <String, Object?>{
            'id': node.id,
            'name': _nodeName(node),
            'type': _nodeType(node),
            'typeKey': node.type,
            'isSelector': node.type == 'autoselector',
            'delay': node.latency,
            'testedAt': node.latencyAt * 1000,
          },
      ],
    };
  }

  /// `FlroneProfiles.reorderNodes`: the container's member order in the
  /// profiles document (dense `user_order`, the rest keep their relative order).
  Future<void> reorderNodes(int groupId, List<int> ids) async {
    final store = await storeSource.store();
    await store.reorderGroup(groupId, ids);
    await refreshCatalog();
  }

  // --- the auto-selector editor (S7: moved off `profiles.platform`) ----------

  /// `FlroneProfiles.autoSelectorInfo`: the editor's seed — the selector's own
  /// fields in the camelCase shape `auto_selector_page.dart` reads, plus every group
  /// the picker can tick.
  Future<Map<String, dynamic>> autoSelectorInfo(int id) async {
    final store = await storeSource.store();
    final document = await store.document;
    final row = _selectorRowOrThrow(document, id);
    final selector = _decodeSelector(row, id);
    final defaultName = await _groupDefaultName();
    return <String, dynamic>{
      'id': row.id,
      ...selector.toEditor(),
      'groups': <Map<String, Object?>>[
        for (final group in _tabOrder(document.groups))
          <String, Object?>{
            'id': group.id,
            'name': _groupDisplayName(group, defaultName),
          },
      ],
    };
  }

  /// `FlroneProfiles.autoSelectorSave`: apply the editor's fields onto the stored
  /// document. Absent keys keep their stored values (the pin and the runtime
  /// `pool`/`last_built`/`history` state included); the write is one serialized
  /// [ConfigurationStore.editNode], then the catalog is pushed and the freshly
  /// parsed info answered.
  Future<Map<String, dynamic>> autoSelectorSave(
    int id,
    Map<String, dynamic> values,
  ) async {
    final store = await storeSource.store();
    final updated = await store.editNode(id, (row) {
      final selector = _decodeSelector(row, id)..applyEditorValues(values);
      return row.copyWith(
        type: autoSelectorType,
        name: selector.name,
        outboundJson: selector.encode(),
      );
    });
    if (updated == null) throw ConfigurationDocumentFailure(_noSelector(id));
    await refreshCatalog();
    return autoSelectorInfo(id);
  }

  /// `FlroneProfiles.autoSelectorPin`: store the hand-picked member
  /// ([memberId] < 0 returns to automatic). The choice lands in the document
  /// first so the next build carries it; the running core is told separately by
  /// the host's narrow runtime op.
  Future<Map<String, dynamic>> autoSelectorPin(int id, int memberId) async {
    final store = await storeSource.store();
    final updated = await store.editNode(id, (row) {
      final selector = _decodeSelector(row, id)..pinnedId = memberId;
      return row.copyWith(
        type: autoSelectorType,
        name: selector.name,
        outboundJson: selector.encode(),
      );
    });
    if (updated == null) throw ConfigurationDocumentFailure(_noSelector(id));
    await refreshCatalog();
    return autoSelectorInfo(id);
  }

  /// `FlroneProfiles.createAutoSelector`: a fresh selector in [groupId], or the
  /// first group (a seeded Default container when the document has none). A new
  /// selector starts on the group it was made from and always carries a name.
  Future<Map<String, dynamic>> autoSelectorCreate(
    int? groupId,
    String? name,
  ) async {
    final store = await storeSource.store();
    final document = await store.document;
    var gid = groupId != null && groupId > 0
        ? groupId
        : (document.groups.isEmpty ? 0 : _tabOrder(document.groups).first.id);
    if (gid == 0) {
      final created = await store.createGroup(
        name: await _groupDefaultName(),
        single: true,
      );
      gid = created.id;
    }
    final selector = AutoSelectorDocument.defaults()
      ..gids = <int>[gid]
      ..name = _selectorName(name);
    final row = await store.createNode(
      type: autoSelectorType,
      name: selector.name,
      gid: gid,
      outboundJson: selector.encode(),
    );
    await refreshCatalog();
    return autoSelectorInfo(row.id);
  }

  static String _noSelector(int id) => 'No auto selector with id $id';

  // --- profile merge --------------------------------------------------------

  /// The stored row ids a merge of the picked profile cards combines, in group
  /// order and each group's member order. The kernel's `profileMerge` action
  /// addresses rows (the same ids `selectionTargetForProfile` resolves), so the
  /// UI's group picks flatten here — one read, no platform round trip.
  ///
  /// A merge needs at least two rows with content; an empty pick is refused
  /// here, where the message can name the card, instead of by the kernel.
  Future<List<int>> mergeRowIdsForGroups(List<int> groupIds) async {
    final store = await storeSource.store();
    final document = await store.document;
    final ids = <int>[];
    for (final groupId in groupIds) {
      _groupOrThrow(document, groupId);
      ids.addAll([
        for (final member in ConfigurationStore.membersOf(document, groupId))
          member.id,
      ]);
    }
    if (ids.length < 2) {
      throw const ConfigurationDocumentFailure(
        'The picked profiles have no nodes to merge',
      );
    }
    return ids;
  }

  /// Creates the merged profile: a new group named [name] holding one
  /// `custom`/`fullconfig` row whose `config` member is the kernel's merged
  /// document. Selecting the new card builds exactly that document, so nothing
  /// of the sources is lost that the merge did not keep.
  ///
  /// This is a document write, so it runs in the owner (the UI relays it via
  /// `relayDocument`); profiles.json stays Dart-owned (ADR 0005/0006).
  Future<Map<String, dynamic>> createMergedProfile(
    String name,
    String mergedJson,
  ) async {
    final trimmed = name.trim();
    final rowName = trimmed.isEmpty ? mergedProfileDefaultName : trimmed;
    final store = await storeSource.store();
    final group = await store.createGroup(name: rowName);
    final row = await store.createNode(
      type: customProfileType,
      name: rowName,
      gid: group.id,
      outboundJson: jsonEncode(<String, dynamic>{
        'config': mergedJson,
        'name': rowName,
        'subtype': 'fullconfig',
        'type': 'custom',
      }),
    );
    await refreshCatalog();
    return <String, dynamic>{'groupId': group.id, 'nodeId': row.id};
  }

  /// The new group's name when the caller's is blank.
  static const mergedProfileDefaultName = 'Merged profile';

  /// The stored type a merged document is kept as (config_build_custom.go).
  static const customProfileType = 'custom';

  static String _selectorName(String? name) {
    final trimmed = (name ?? '').trim();
    return trimmed.isEmpty ? autoSelectorDefaultName : trimmed;
  }

  static NodeRow _selectorRowOrThrow(ProfilesDocument document, int id) {
    for (final profile in document.profiles) {
      if (profile.id == id && profile.type == autoSelectorType) return profile;
    }
    throw ConfigurationDocumentFailure(_noSelector(id));
  }

  /// The stored `outbound_json` as a selector document. Kotlin's read goes
  /// through the parsed outbound model; an empty or unparseable document is the
  /// same "no auto selector" answer there.
  static AutoSelectorDocument _decodeSelector(NodeRow row, int id) {
    final text = row.outboundJson.trim();
    if (text.isEmpty) throw ConfigurationDocumentFailure(_noSelector(id));
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      throw ConfigurationDocumentFailure(_noSelector(id));
    }
    if (decoded is! Map) throw ConfigurationDocumentFailure(_noSelector(id));
    final document = Map<String, dynamic>.from(decoded);
    if (!AutoSelectorDocument.isSelectorJson(document)) {
      throw ConfigurationDocumentFailure(_noSelector(id));
    }
    return AutoSelectorDocument.fromJson(document);
  }

  // --- selection resolution (ADR 0008 S4) ----------------------------------

  /// The member a group selection should use: the currently selected member
  /// when it belongs to [groupId], else the first member in list order. This
  /// is `FlroneCommands.selectProfileAwait`'s member choice, resolved on the
  /// Dart document instead of Kotlin.
  Future<ConfigurationSelectionTarget?> selectionTargetForGroup(
    int groupId, {
    int preferredProfileId = 0,
  }) async {
    if (groupId <= 0) return null;
    final store = await storeSource.store();
    final document = await store.document;
    final members = ConfigurationStore.membersOf(document, groupId);
    if (members.isEmpty) return null;
    var chosen = members.first;
    if (preferredProfileId > 0) {
      for (final member in members) {
        if (member.id == preferredProfileId) {
          chosen = member;
          break;
        }
      }
    }
    return ConfigurationSelectionTarget(profileId: chosen.id, groupId: groupId);
  }

  /// The member row with [profileId], or null when the document no longer has
  /// it. Used by the S5b export path, which needs the stored outbound JSON and
  /// display name rather than just the selection ids.
  Future<NodeRow?> nodeRow(int profileId) async {
    if (profileId <= 0) return null;
    final store = await storeSource.store();
    final document = await store.document;
    for (final profile in document.profiles) {
      if (profile.id == profileId) return profile;
    }
    return null;
  }

  /// The member a profile-id selection names (the speed panel's ranking rows pass
  /// member ids, while a profile card passes a group id). Resolves the member's
  /// own group; null when the row vanished.
  Future<ConfigurationSelectionTarget?> selectionTargetForProfile(
    int profileId,
  ) async {
    if (profileId <= 0) return null;
    final store = await storeSource.store();
    final document = await store.document;
    for (final profile in document.profiles) {
      if (profile.id == profileId) {
        return ConfigurationSelectionTarget(
          profileId: profile.id,
          groupId: profile.gid,
        );
      }
    }
    return null;
  }

  /// The member a proxy-group tap names: the id when the caller has one, else
  /// the display name, inside the group of the same display name. Null means
  /// the names no longer address a row (a deleted group or node). This is
  /// `FlroneCommands.selectionProfileId`, moved to the Dart document.
  Future<ConfigurationSelectionTarget?> selectionTargetForMember({
    required String groupTag,
    required String nodeTag,
    int? nodeId,
  }) async {
    final store = await storeSource.store();
    final document = await store.document;
    final defaultName = await _groupDefaultName();
    ConfigurationRow? group;
    for (final candidate in _tabOrder(document.groups)) {
      if (_groupDisplayName(candidate, defaultName) == groupTag) {
        group = candidate;
        break;
      }
    }
    if (group == null) return null;
    final members = ConfigurationStore.membersOf(document, group.id);
    if (members.isEmpty) return null;
    NodeRow? chosen;
    if (nodeId != null && nodeId > 0) {
      for (final member in members) {
        if (member.id == nodeId) {
          chosen = member;
          break;
        }
      }
    }
    if (chosen == null) {
      for (final member in members) {
        if (_nodeName(member) == nodeTag) {
          chosen = member;
          break;
        }
      }
    }
    if (chosen == null) return null;
    return ConfigurationSelectionTarget(
      profileId: chosen.id,
      groupId: group.id,
    );
  }

  /// The member [step] places away from [profileId] inside its group, wrapping
  /// around; null below two profiles. This is `ProfileOrder.neighbour`, moved
  /// to the Dart document (order: `user_order`, then id).
  Future<ConfigurationSelectionTarget?> selectionNeighbour(
    int profileId,
    int step,
  ) async {
    if (profileId <= 0 || step == 0) return null;
    final store = await storeSource.store();
    final document = await store.document;
    NodeRow? current;
    for (final profile in document.profiles) {
      if (profile.id == profileId) {
        current = profile;
        break;
      }
    }
    if (current == null) return null;
    final members = ConfigurationStore.membersOf(document, current.gid);
    if (members.length < 2) return null;
    final index = members.indexWhere((member) => member.id == profileId);
    if (index < 0) return null;
    final next = members[(index + step) % members.length];
    return ConfigurationSelectionTarget(
      profileId: next.id,
      groupId: current.gid,
    );
  }

  // --- the configuration editor (FlroneProfiles.config/read/write) ----------

  /// The manifest's keys. A foreign key is refused instead of dropped: DNS,
  /// routing rules and log settings are app settings in Throne, not group
  /// fields, so a save must not silently swallow them.
  static const _configKeys = <String>{
    'name',
    'url',
    'autoUpdate',
    'updateIntervalMinutes',
    'nodes',
  };

  /// `FlroneProfiles.config`: the group's manifest as the editor's document,
  /// plus the optimistic-lock revision (`sub_last_update`), the pretty text the
  /// details page parses and the dashboard-style stats.
  Future<Map<String, dynamic>> config(int groupId) async {
    final store = await storeSource.store();
    final document = await store.document;
    final group = _groupOrThrow(document, groupId);
    final text = _manifest(document, group, await _groupDefaultName());
    return <String, dynamic>{
      'content': text,
      // Kotlin re-parsed `content` to answer `formatted`; the manifest is built
      // as that pretty text already, so both keys carry it.
      'formatted': text,
      'revision': '${group.subLastUpdate}',
      'stats': await stats(groupId),
    };
  }

  /// `FlroneProfiles.read`: the same manifest [config] answers, without the stats
  /// and the pretty-print second pass (the export/share caller discards both).
  Future<String> read(int groupId) async {
    final store = await storeSource.store();
    final document = await store.document;
    final group = _groupOrThrow(document, groupId);
    return _manifest(document, group, await _groupDefaultName());
  }

  /// `FlroneProfiles.write`: applies an edited manifest to the group row.
  ///
  /// The checks are the Kotlin ones, under the store's edit lock: the optimistic
  /// revision guard, the key whitelist, then node membership — the count first,
  /// then the canonical-JSON comparison of the round-tripped nodes against the
  /// document's own rows (order-insensitive on keys, so a round trip cannot trip
  /// it). A difference is refused rather than dropped: nodes have their own
  /// screen. JSON parsing happens before the intent bump, so an unparseable save
  /// moves nothing; the bump precedes the locked check, so a save refused by the
  /// revision guard or the whitelist — or one whose group disappeared between
  /// the two calls — may still have moved the revision. That only discards a
  /// subscription answer that predates the save attempt.
  ///
  /// A successful write bumps the group's newest-intent revision *before* the
  /// document edit (`revision.edit`, the bump Kotlin ran ahead of
  /// `GroupRepo.save`), pushes the catalog (`data.refresh`) and answers
  /// `config(id)` — the same trailing order as the Kotlin op. A URL change
  /// additionally clears the old subscription's metadata/last-update inside
  /// the edit and enqueues a refresh through the URL-edit hook (FD-10: the
  /// same semantics as the Kotlin form save).
  Future<Map<String, dynamic>> write(
    int groupId,
    String? revision,
    String content,
  ) async {
    final parsed = _decodeManifest(content);
    final store = await storeSource.store();
    // Before the document moves: an answer already downloading for this group
    // must not land on top of the user's edit.
    await beginGroupEdit(groupId);
    var urlChanged = false;
    final updated = await store.editGroup(groupId, (group, members) {
      if (revision != null &&
          revision.isNotEmpty &&
          revision != '${group.subLastUpdate}') {
        throw const ConfigurationDocumentFailure(
          'The configuration was updated since it was opened; reload it and try again',
        );
      }
      for (final key in parsed.keys) {
        if (!_configKeys.contains(key)) {
          throw ConfigurationDocumentFailure(
            '"$key" is not part of the configuration; DNS, routing rules and log settings are app settings',
          );
        }
      }
      final nodes = parsed['nodes'];
      // `JSONObject.optJSONArray`: an absent or non-array `nodes` carries no
      // membership claim, so the Kotlin op only checked a real array.
      if (nodes is List) {
        if (nodes.length != members.length) {
          throw const ConfigurationDocumentFailure(
            'Node membership is edited on the Proxies screen, not here',
          );
        }
        if (_canonicalJson(nodes) != _canonicalJson(_expectedNodes(members))) {
          throw const ConfigurationDocumentFailure(
            'Node fields are edited on the Proxies screen, not here',
          );
        }
      }
      var next = group;
      final name = parsed['name'];
      if (name is String && name.trim().isNotEmpty) {
        next = next.copyWith(name: name);
      }
      if (parsed.containsKey('url')) {
        final url = (parsed['url'] is String ? parsed['url'] as String : '')
            .trim();
        if (url != next.url) {
          // dialog_edit_group.cpp accept: what the old URL's server said no
          // longer applies.
          next = next.copyWith(
            url: url,
            subMetadataJson: '{}',
            subLastUpdate: 0,
            info: '',
          );
          urlChanged = true;
        }
      }
      if (parsed.containsKey('autoUpdate')) {
        next = next.copyWith(
          skipAutoUpdate: !_optBoolean(parsed['autoUpdate']),
        );
      }
      if (parsed.containsKey('updateIntervalMinutes')) {
        final minutes = _asInt(parsed['updateIntervalMinutes']);
        next = next.copyWith(
          subOptionsJson: _withUpdateInterval(
            next.subOptionsJson,
            minutes < 0 ? 0 : minutes,
          ),
        );
      }
      return next;
    });
    if (updated == null) {
      throw ConfigurationDocumentFailure('No configuration with id $groupId');
    }
    // The host's catalog reads its cached view of the document. Push the new
    // bytes before the URL-edit hook: a same-length, same-ms edit is exactly
    // the case the mtime+length cache cannot notice on its own.
    await refreshCatalog();
    if (urlChanged) {
      // FD-10: a URL edit invalidates the old subscription's metadata and
      // last-update stamp (done in the edit above) AND enqueues the refresh —
      // the same semantics the Kotlin form save has. Without this the group
      // showed stale nodes for up to a full foreground session/24 h.
      await rescheduleSubscriptions(groupId);
    }
    return config(groupId);
  }

  static ConfigurationRow _groupOrThrow(ProfilesDocument document, int id) {
    for (final group in document.groups) {
      if (group.id == id) return group;
    }
    throw ConfigurationDocumentFailure('No configuration with id $id');
  }

  /// `FlroneProfiles.document(group)`: the group manifest the editor opens, in
  /// the Kotlin key order (name, url, autoUpdate, updateIntervalMinutes,
  /// nodes). Dart's two-space encoder emits the same layout the Android
  /// `org.json` `toString(2)` answer had (keys in insertion order, arrays one
  /// item per line, empty containers inline); only exotic string escapes can
  /// differ, and nothing reads this text as a storage contract — [write] parses
  /// it. Node `tag`/`type` are rendered from the document columns, the same
  /// rule [nodeList] documents (`_nodeName`/`_nodeType`).
  static String _manifest(
    ProfilesDocument document,
    ConfigurationRow group,
    String defaultName,
  ) {
    final nodes = <Object?>[
      for (final node in ConfigurationStore.membersOf(document, group.id))
        <String, Object?>{
          'tag': _nodeName(node),
          'type': _nodeType(node),
          'delay': node.latency,
        },
    ];
    return const JsonEncoder.withIndent('  ').convert(<String, Object?>{
      'name': _groupDisplayName(group, defaultName),
      'url': group.url,
      'autoUpdate': !group.skipAutoUpdate,
      'updateIntervalMinutes': _updateInterval(group.subOptionsJson),
      'nodes': nodes,
    });
  }

  /// The rows the editor's `nodes` array must round-trip to, in list order.
  /// The manifest builds its `nodes` from these same renderers, so a document
  /// [config] handed to the editor always compares equal here; only a real edit
  /// trips the check.
  static List<Object?> _expectedNodes(List<NodeRow> members) => <Object?>[
    for (final node in members)
      <String, Object?>{
        'tag': _nodeName(node),
        'type': _nodeType(node),
        'delay': node.latency,
      },
  ];

  /// Parses the editor's manifest text. `JSONObject(content)` used to throw on
  /// anything that is not one JSON object; the refusals carry their own text.
  static Map<String, dynamic> _decodeManifest(String content) {
    final Object? decoded;
    try {
      decoded = jsonDecode(content);
    } on FormatException {
      throw const ConfigurationDocumentFailure('Not valid JSON');
    }
    if (decoded is! Map) {
      throw const ConfigurationDocumentFailure(
        'The configuration must be a JSON object',
      );
    }
    return Map<String, dynamic>.from(decoded);
  }

  /// `group.subOptions.updateInterval` (`SubscriptionOptions.parse`): the
  /// codec's `update_interval`, clamped at zero (`JsonValues.toInt`: a whole
  /// number in range, anything else — a string included — reads as 0).
  static int _updateInterval(String subOptionsJson) {
    final options = _decodeObject(subOptionsJson);
    final minutes = _jsonInt(options?['update_interval']);
    return minutes < 0 ? 0 : minutes;
  }

  /// `JsonValues.toInt` (QJsonValue::toInt): only a whole number that fits an
  /// int reads as that number; everything else is 0. The options codec does not
  /// coerce strings, unlike `JSONObject.optInt` in the editor payload.
  static int _jsonInt(Object? value) {
    if (value is int) {
      return value >= -0x80000000 && value <= 0x7fffffff ? value : 0;
    }
    if (value is double) {
      return value.isFinite &&
              value == value.truncateToDouble() &&
              value >= -2147483648.0 &&
              value <= 2147483647.0
          ? value.toInt()
          : 0;
    }
    return 0;
  }

  /// `SubscriptionOptions.toJsonString()` for the one field the manifest owns:
  /// keys sorted, compact, `update_interval` emitted only when > 0 (the codec
  /// omits defaults). The rest of the opaque column is carried as-is — Dart does
  /// not parse SubscriptionOptions, and no reader depends on the key text.
  static String _withUpdateInterval(String subOptionsJson, int minutes) {
    final options = _decodeObject(subOptionsJson) ?? <String, dynamic>{};
    if (minutes > 0) {
      options['update_interval'] = minutes;
    } else {
      options.remove('update_interval');
    }
    return _compactJson(options);
  }

  /// Order-insensitive serialization for JSON structure comparison: object keys
  /// sort and whole numbers normalise to their integral form, so a round trip of
  /// the same data cannot trip an equality check. Port of the old
  /// `canonicalJson` in FlroneProfiles.kt (`membership equality` in the write
  /// contract).
  static String _canonicalJson(Object? value) {
    if (value == null) return 'null';
    if (value is Map) {
      final keys = <String>[for (final key in value.keys) '$key']..sort();
      return '{${[for (final key in keys) '${jsonEncode(key)}:${_canonicalJson(value[key])}'].join(',')}}';
    }
    if (value is List) {
      return '[${[for (final item in value) _canonicalJson(item)].join(',')}]';
    }
    if (value is bool) return value ? 'true' : 'false';
    if (value is num) {
      final d = value.toDouble();
      if (d.isFinite && d == d.truncateToDouble()) return d.toInt().toString();
      return d.toString();
    }
    return jsonEncode('$value');
  }

  /// Compact, key-sorted JSON — the `JsonWriter` shape the opaque codec columns
  /// are stored in.
  static String _compactJson(Object? value) {
    if (value is Map) {
      final keys = <String>[for (final key in value.keys) '$key']..sort();
      return '{${[for (final key in keys) '${jsonEncode(key)}:${_compactJson(value[key])}'].join(',')}}';
    }
    if (value is List) {
      return '[${[for (final item in value) _compactJson(item)].join(',')}]';
    }
    return jsonEncode(value);
  }

  /// `JSONObject.optBoolean`: a real boolean or the strings "true"/"false" set
  /// the flag; every other value keeps the false default.
  static bool _optBoolean(Object? value) {
    if (value is bool) return value;
    if (value is String) {
      switch (value.toLowerCase()) {
        case 'true':
          return true;
        case 'false':
          return false;
      }
    }
    return false;
  }

  // --- route rules ---------------------------------------------------------

  /// The build's global rule count: every row whose `outbound_id` is absent or
  /// still names a document profile (`RouteManager.dropStaleOutbounds`).
  Future<int> _globalRuleCount(
    ConfigurationStore store,
    ProfilesDocument document,
  ) async {
    final rows =
        await _readRouteRules(_documentsDir(store.path)) ??
        const <Map<String, Object?>>[];
    if (rows.isEmpty) return 0;
    final ids = <int>{for (final profile in document.profiles) profile.id};
    var count = 0;
    for (final row in rows) {
      final outboundId = _asInt(row['outbound_id'], fallback: -1);
      if (outboundId <= 0 || ids.contains(outboundId)) count++;
    }
    return count;
  }

  /// The default reader: `<documents>/global_route_rules.json`, the envelope Go
  /// writes. Missing/unreadable is null, which the caller treats as an empty
  /// table — the same answer `RouteJsonStore.allGlobalRules()` gives.
  ///
  /// Synchronous like `RouteDocuments.readTable` (the backup path's reader of
  /// the same document): the file is the kernel's one rule table and this read
  /// happens when the profile card's counts are requested, not per frame. It
  /// also keeps the call fake-time-safe in widget tests, where a real async
  /// file read never completes (the rule-set picker hit the same trap).
  static Future<List<Map<String, Object?>>?> _readRouteRulesFromDisk(
    String documentsDir,
  ) async {
    final file = File(
      '$documentsDir${Platform.pathSeparator}global_route_rules.json',
    );
    try {
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is! Map) return null;
      final rows = decoded['rows'];
      if (rows is! List) return null;
      return <Map<String, Object?>>[
        for (final row in rows)
          if (row is Map) Map<String, Object?>.from(row),
      ];
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  /// `<files>/documents` is the parent of the profiles document the store owns.
  static String _documentsDir(String profilesPath) =>
      File(profilesPath).parent.path;

  // --- single-node container (FlroneProfiles.listNodes/prune) --------------

  static Future<String> _defaultGroupNameFallback() async =>
      defaultGroupNameFallback;

  Future<String> _groupDefaultName() async {
    final cached = _defaultGroupName;
    if (cached != null) return cached;
    try {
      final name = await _readDefaultGroupName();
      if (name.trim().isNotEmpty) {
        _defaultGroupName = name;
        return name;
      }
    } on Object {
      // The host fact is cosmetic (a legacy container's localized label); a
      // failed lookup must not fail the page.
    }
    return defaultGroupNameFallback;
  }

  /// `ProxyGroup.isSingleNodeGroup()`: the flagged document row, or a row that
  /// predates the flag and still carries a blank/default name.
  static bool _isSingleNodeGroup(ConfigurationRow group, String defaultName) {
    if (group.isSubscription) return false;
    return group.single ||
        group.name.trim().isEmpty ||
        group.name == defaultName;
  }

  static List<ConfigurationRow> _containers(
    List<ConfigurationRow> groups,
    String defaultName,
  ) => <ConfigurationRow>[
    for (final group in _tabOrder(groups))
      if (_isSingleNodeGroup(group, defaultName)) group,
  ];

  /// `DartProfileStore.groups()` order: display order, document order on ties.
  static List<ConfigurationRow> _tabOrder(List<ConfigurationRow> groups) {
    final indexed = <({int index, ConfigurationRow group})>[
      for (var index = 0; index < groups.length; index++)
        (index: index, group: groups[index]),
    ];
    indexed.sort((a, b) {
      final byOrder = a.group.displayOrder.compareTo(b.group.displayOrder);
      return byOrder != 0 ? byOrder : a.index.compareTo(b.index);
    });
    return <ConfigurationRow>[for (final entry in indexed) entry.group];
  }

  /// `ProxyGroup.displayName()`: a blank name is the localized default.
  static String _groupDisplayName(ConfigurationRow group, String defaultName) =>
      group.name.trim().isEmpty ? defaultName : group.name;

  /// The old prune: keep the first container that holds nodes (or the first
  /// container when none does), delete every other empty one. The store refuses
  /// to delete the last group, matching `GroupRepo.delete`.
  static Future<bool> _pruneEmptyNodeContainers(
    ConfigurationStore store,
    ProfilesDocument document,
    String defaultName,
  ) async {
    final containers = _containers(document.groups, defaultName);
    if (containers.isEmpty) return false;
    final members = <int, int>{};
    for (final profile in document.profiles) {
      members[profile.gid] = (members[profile.gid] ?? 0) + 1;
    }
    final keep = containers.firstWhere(
      (group) => (members[group.id] ?? 0) > 0,
      orElse: () => containers.first,
    );
    var removed = false;
    for (final group in containers) {
      if (group.id == keep.id) continue;
      if ((members[group.id] ?? 0) > 0) continue;
      if (await store.deleteGroup(group.id)) removed = true;
    }
    return removed;
  }

  // --- node row rendering (ProxyEntity.displayName/displayType) -----------

  /// The display label for the canonical protocol types
  /// (`OutboundFactory`'s creators and their `displayType()` values). The
  /// document stores the raw type; the old wire carried the parsed label.
  static const Map<String, String> _typeLabels = <String, String>{
    'socks': 'Socks',
    'http': 'HTTP',
    'shadowsocks': 'Shadowsocks',
    'vmess': 'VMess',
    'vless': 'VLESS',
    'trojan': 'Trojan',
    'hysteria': 'Hysteria',
    // OutboundFactory's aliases: old/hand-written rows may carry the URI type
    // rather than the creator's canonical type.
    'hysteria2': 'Hysteria',
    'openvpn-client': 'OpenVPN',
    'tuic': 'TUIC',
    'juicity': 'Juicity',
    'trusttunnel': 'TrustTunnel',
    'anytls': 'AnyTLS',
    'mieru': 'Mieru',
    'snell': 'Snell',
    'shadowtls': 'ShadowTLS',
    'wireguard': 'WireGuard',
    'masque': 'MASQUE',
    'openvpn': 'OpenVPN',
    'openconnect': 'OpenConnect',
    'ssh': 'SSH',
    'naive': 'Naive',
    'chain': 'Chain Proxy',
    'direct': 'Direct',
    'autoselector': 'Auto Selector',
  };

  /// `ProxyEntity.displayName()`: the stored outbound name, or the display
  /// type when the row has none (Kotlin would render the parsed address there;
  /// see the class note on the one rendering difference).
  static String _nodeName(NodeRow node) {
    final name = node.name ?? '';
    return name.isEmpty ? _nodeType(node) : name;
  }

  /// `ProxyEntity.displayType()` for the raw stored type. `custom` keeps its
  /// three shapes (`Custom Config`, `Custom <Type> Outbound`, `Custom
  /// Outbound`) because the marker lives in the stored outbound document.
  static String _nodeType(NodeRow node) {
    if (node.type != 'custom') return _typeLabels[node.type] ?? node.type;
    final document = _decodeObject(node.outboundJson);
    final subtype = document?['subtype'];
    if (subtype == 'fullconfig') return 'Custom Config';
    if (subtype == 'outbound') {
      final config = document?['config'];
      final configDocument = config is String ? _decodeObject(config) : null;
      final customType = configDocument?['type'];
      final label = customType is String && customType.isNotEmpty
          ? '${customType[0].toUpperCase()}${customType.substring(1)}'
          : '';
      return label.isEmpty ? 'Custom Outbound' : 'Custom $label Outbound';
    }
    return subtype is String && subtype.isNotEmpty ? subtype : 'Custom';
  }

  static Map<String, dynamic>? _decodeObject(String text) {
    if (text.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(text);
      return decoded is Map ? Map<String, dynamic>.from(decoded) : null;
    } on FormatException {
      return null;
    }
  }

  static int _asInt(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  static List<int> _distinct(List<int> ids) {
    final seen = <int>{};
    return <int>[
      for (final id in ids)
        if (seen.add(id)) id,
    ];
  }
}
