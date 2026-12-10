// The single writer of `documents/profiles.json` (S6 Option A), hosted by the
// app's engine.
//
// This isolate/engine owns the [ConfigurationStoreSource] and
// [ConfigurationDocumentService]; Kotlin row writes and UI relay ops both arrive as
// one `applyDocument` envelope (or one of the named relay ops) and run inside
// the store's serialized edit. No profile logic lives in Kotlin.
//
// The store path comes from the host's `document.path` fact; the default group
// name rides in the same fact. Every owner write calls `data.refresh` so
// Kotlin's read cache is invalidated and the catalog is pushed to the UI.

import 'dart:io' show Platform;

import '../core/platform_value.dart' show normalizePlatformValue;
import 'configuration_store.dart'
    show
        ConfigurationStore,
        ConfigurationStoreFs,
        MemoryConfigurationStoreFs,
        profilesFileName;
import 'configuration_store_source.dart'
    show
        AppliedProfilesDocument,
        ConfigurationStoreSource,
        decodeAppliedProfiles;
import 'configuration_document_service.dart' show ConfigurationDocumentService;

/// One host fact the owner needs from whatever engine hosts it: the document
/// directory and the localized default group name. In the UI engine the
/// implementation is one bridge round trip (`document.path`); tests hand a
/// closure.
typedef DocumentPathLookup = Future<Map<String, dynamic>> Function();

/// The document owner. One writer of `documents/profiles.json`, packaged so
/// the app engine — or a test harness — can host it.
class ConfigurationDocumentOwner {
  ConfigurationDocumentOwner(
    this._documentPath, {
    this.refreshCatalog,
    this.storeFs,
  });

  final DocumentPathLookup _documentPath;

  /// Injectable filesystem for the document store. Production uses the real
  /// IO one; tests inject [MemoryConfigurationStoreFs] so a harness needs no
  /// device paths.
  final ConfigurationStoreFs? storeFs;

  /// Catalog push hook. Defaults to the bridge's `data.refresh`, the same
  /// invalidation every other owner write uses.
  Future<void> Function()? refreshCatalog;

  ConfigurationStoreSource? _source;
  ConfigurationDocumentService? _service;

  /// FD-06: the in-flight resolution as a shared future. Concurrent first
  /// calls await the SAME future, so a failed resolution hands every waiter
  /// the original error instead of a `_service!` null-check that masks it. A
  /// failed resolution is evicted so the next call retries.
  Future<ConfigurationDocumentService>? _resolving;

  Future<void> Function(int groupId)? _repositionTestResults;
  Future<void> Function(int groupId)? _beginGroupEdit;

  /// FD-10: the URL-edit hook, carrying the edited group id. The UI engine
  /// binds the real refresh enqueue; an unbound owner falls back to a no-op
  /// (the resume catch-up refreshes the group on the next foreground).
  Future<void>? Function(int groupId)? _rescheduleSubscriptions;

  /// Installs the narrow duties that ride inside the document write path: the
  /// two Kotlin side effects (the owner never reaches into `profiles.platform`
  /// itself — the hosting engine supplies them) and the URL-edit refresh hook,
  /// which is the UI engine's Dart subscription runtime.
  void bindDuties({
    required Future<void> Function(int groupId) repositionTestResults,
    required Future<void> Function(int groupId) beginGroupEdit,
    required Future<void>? Function(int groupId) rescheduleSubscriptions,
  }) {
    _repositionTestResults = repositionTestResults;
    _beginGroupEdit = beginGroupEdit;
    _rescheduleSubscriptions = rescheduleSubscriptions;
  }

  /// Resolves the store from the document path once. Concurrent first writes
  /// share one resolution so the store is not created twice.
  Future<ConfigurationDocumentService> get service => _resolveService();

  /// The path resolution alone, without the migration gate.
  Future<ConfigurationDocumentService> _resolveService() async {
    final existing = _service;
    if (existing != null) return existing;
    final pending = _resolving;
    if (pending != null) return pending;
    final future = _createService();
    _resolving = future;
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_resolving, future)) _resolving = null;
      },
    );
    return future;
  }

  Future<ConfigurationDocumentService> _createService() async {
    final reply = normalizePlatformValue(await _documentPath());
    final map = reply is Map
        ? Map<String, dynamic>.from(reply)
        : <String, dynamic>{};
    final directory = map['directory'];
    if (directory is! String || directory.isEmpty) {
      throw StateError('document.path did not provide a documents directory');
    }
    final defaultName = map['defaultGroupName'] is String
        ? map['defaultGroupName'] as String
        : 'Default';
    final store = ConfigurationStore(
      path: '$directory${Platform.pathSeparator}$profilesFileName',
      fs: storeFs,
    );
    final resolved = ConfigurationStoreSource(
      resolvePath: () async => <String, dynamic>{
        'path':
            '$directory${Platform.pathSeparator}..${Platform.pathSeparator}..',
      },
      store: store,
    );
    _source = resolved;
    final service = ConfigurationDocumentService(
      storeSource: resolved,
      refreshCatalog: () async {
        await dataRefresh();
      },
      repositionTestResults: (groupId) async {
        final duty = _repositionTestResults;
        if (duty != null) {
          await duty(groupId);
        } else {
          await profileDuty('sort.reposition', {'id': groupId});
        }
      },
      beginGroupEdit: (groupId) async {
        final duty = _beginGroupEdit;
        if (duty != null) {
          await duty(groupId);
        } else {
          await profileDuty('revision.edit', {'id': groupId});
        }
      },
      rescheduleSubscriptions: (groupId) async {
        // The UI engine binds the subscription runtime's refresh enqueue. An
        // owner built without it has nothing to enqueue on, which is an
        // explicit no-op: the URL edit cleared the group's last-update stamp,
        // so the resume catch-up refreshes it on the next foreground.
        await _rescheduleSubscriptions?.call(groupId);
      },
      readDefaultGroupName: () async => defaultName,
    );
    _service = service;
    return service;
  }

  /// The catalog push the direct apply path uses (`applyDocument`,
  /// `applyRestoredProfiles`, the post-migration invalidation). When the host
  /// engine bound [refreshCatalog] it is the same hook; failures are
  /// breadcrumbs, never failed document writes.
  Future<void> dataRefresh() async {
    final refresh = refreshCatalog;
    if (refresh == null) return;
    try {
      await refresh();
    } catch (_) {
      // An invalidation that cannot reach the host (engine teardown) must not
      // turn a successful document write into a failure.
    }
  }

  /// The narrow duty fallback when [bindDuties] was never called: a no-op
  /// keeps the write path alive (a duty loss is degraded behaviour, not data
  /// loss); production engines always bind the real bridge calls.
  Future<void> profileDuty(String op, Map<String, dynamic> payload) async {}

  /// The writable document store this owner owns.
  Future<ConfigurationStore> get store async {
    await service;
    return _source!.store();
  }

  /// Runs one document op by name. [applyDocument] is the Kotlin row-map path;
  /// the rest are the relay ops. Every op that writes the document goes through
  /// ConfigurationDocumentService, whose hooks invalidate Kotlin's read view.
  Future<Object?> perform(String method, Object? raw) async {
    final svc = await service;
    final args = raw is Map
        ? Map<String, dynamic>.from(normalizePlatformValue(raw) as Map)
        : <String, dynamic>{};
    switch (method) {
      case 'applyDocument':
        return applyDocument(raw);
      case 'configurationWrite':
        final result = await svc.write(
          (args['id'] as num?)?.toInt() ?? 0,
          args['revision'] as String?,
          '${args['content'] ?? ''}',
        );
        return Map<String, dynamic>.from(result);
      case 'configurationClearTestResults':
        await svc.clearTestResults((args['id'] as num?)?.toInt() ?? 0);
        return true;
      case 'nodeReorder':
        await svc.reorderNodes((args['groupId'] as num?)?.toInt() ?? 0, [
          for (final id in (args['ids'] as List? ?? const []))
            (id as num).toInt(),
        ]);
        return true;
      case 'configurationReorder':
        await svc.reorderGroups([
          for (final id in (args['ids'] as List? ?? const []))
            (id as num).toInt(),
        ]);
        return true;
      case 'configurationNodeList':
        // nodeList prunes empty containers, so it is a WRITE, not a read.
        return Map<String, dynamic>.from(await svc.nodeList());
      case 'autoSelectorSave':
        final values = args['value'] is Map
            ? Map<String, dynamic>.from(args['value'] as Map)
            : <String, dynamic>{};
        return Map<String, dynamic>.from(
          await svc.autoSelectorSave(
            (args['id'] as num?)?.toInt() ?? 0,
            values,
          ),
        );
      case 'autoSelectorPin':
        return Map<String, dynamic>.from(
          await svc.autoSelectorPin(
            (args['id'] as num?)?.toInt() ?? 0,
            (args['memberId'] as num?)?.toInt() ?? -1,
          ),
        );
      case 'autoSelectorCreate':
        return Map<String, dynamic>.from(
          await svc.autoSelectorCreate(
            (args['groupId'] as num?)?.toInt(),
            args['name'] as String?,
          ),
        );
      case 'applyRestoredProfiles':
        final restored = decodeAppliedProfiles(args['document']);
        if (restored == null ||
            restored.profiles == null ||
            restored.groups == null) {
          throw ArgumentError('applyRestoredProfiles needs a full document');
        }
        await _source!.apply(
          AppliedProfilesDocument(
            profiles: restored.profiles,
            groups: restored.groups,
            nextProfileId: restored.nextProfileId,
            nextGroupId: restored.nextGroupId,
            replaceAll: true,
          ),
        );
        await dataRefresh();
        return true;
      default:
        throw UnsupportedError('unknown document op: $method');
    }
  }

  /// Handles one `applyDocument` envelope.
  Future<Map<String, dynamic>> applyDocument(Object? raw) async {
    final doc = decodeAppliedProfiles(normalizePlatformValue(raw));
    if (doc == null) throw ArgumentError('missing document');
    await service; // ensure the store is resolved
    final source = _source!;
    final allocated = await source.apply(doc);
    final current = await (await source.store()).document;
    await dataRefresh();
    return <String, dynamic>{
      'ok': true,
      'nextProfileId': current.nextProfileId,
      'nextGroupId': current.nextGroupId,
      'profileIds': allocated.profiles.map(
        (client, real) => MapEntry(client.toString(), real),
      ),
      'groupIds': allocated.groups.map(
        (client, real) => MapEntry(client.toString(), real),
      ),
    };
  }

  void dispose() {
    _source?.dispose();
  }
}
