// The subscription queue runtime (ADR 0008 S6 production wiring). The queue
// lives in the engine that owns `documents/profiles.json` — the app's single
// engine, via [ConfigurationDocumentOwner] — so its writes share the owner's
// serialized edit path.
//
//   * one [SubscriptionEngine] (the pure queue + per-gid dedupe client);
//   * one [SubscriptionRefreshService] built lazily against the host's document
//     store (the owner's own `ConfigurationStore`, so the writes go through the
//     same serialized edit path as every other document mutation);
//   * the Go parser via the `profileImport` action (and the row identity via
//     `profileExport`), reached through the injected action invoker with the
//     same driver-attach wait used elsewhere;
//   * the intent-ticket seam (`revision.ticket` / `revision.holds`) and the
//     host fetch seam (`subscription.fetch`), plus the foreground hold
//     (`subscription.foreground`) — all one `host.call` shape;
//   * report/state emission as the wire events `subscriptionState` /
//     `subscriptionReport` the UI's event dispatcher already consumes.
//
// The host supplies each seam (in production the box bridge's `profiles.platform`
// arm, in tests a test double); this file holds no channel and no business
// logic of its own.

import 'dart:async' show TimeoutException, unawaited;

import 'package:flutter/foundation.dart' show debugPrint;

import '../core/action.dart' show ActionMethod;
import '../core/platform_value.dart' show normalizePlatformValue;
import '../data/configuration_store.dart'
    show ConfigurationRow, ConfigurationStore, NodeRow;
import 'subscription_control.dart';
import 'subscription_engine.dart';
import 'subscription_refresh.dart'
    show
        ConfigurationStoreSubscriptionGateway,
        SubscriptionImportResult,
        SubscriptionImportNode,
        SubscriptionDocumentGateway,
        SubscriptionGatewayApply,
        SubscriptionGatewayApplyResult,
        SubscriptionRefreshService,
        SubscriptionRefreshSurface;
import 'subscription_transport.dart'
    show
        SubscriptionFetchResult,
        SubscriptionHostFetchReply,
        SubscriptionTransportException;

/// The small host-call face the runtime needs. Production passes the box
/// bridge's `controller.call`; tests record. Every method the runtime invokes
/// is a literal name audited by `tools/diagnostics/channel_audit.py`.
typedef SubscriptionHostCall = Future<dynamic> Function(
  String method, [
  Map<String, dynamic>? args,
]);

/// The Go action-bus face the parser and the row identity need. Production
/// passes the driver's action invoker (with the same attach wait); tests stub it.
typedef SubscriptionActionInvoke = Future<Object?> Function(
  ActionMethod method,
  Map<String, dynamic> data,
);

/// The event emitter. Production routes straight into `controller.handleEvent`;
/// tests collect the emitted wire events.
typedef SubscriptionEmit = void Function(
  String type,
  Map<String, dynamic> value,
);

/// The document-store face. The owner resolves its own store lazily, so the
/// runtime never opens a path itself.
typedef SubscriptionStoreLookup = Future<ConfigurationStore> Function();

/// One hostable subscription queue runtime: same queue state machine, same
/// reports, same create/refresh/schedule semantics, same parser via
/// `profileImport`, same revision tickets, same foreground hold.
class SubscriptionRuntime implements SubscriptionControl {
  SubscriptionRuntime({
    required this.host,
    required this.storeOf,
    required this.emit,
    required this.actionInvoke,
    this.driverReady = _driverAlwaysReady,
    this.fetchDeadline = SubscriptionRefreshService.defaultFetchDeadline,
  });

  static bool _driverAlwaysReady() => true;

  /// The total deadline for one fetch. Applied at the host seam (a hung
  /// `subscription.fetch` reply must not hold the queue's worker) and handed
  /// to the refresh service, which wraps every fetch branch with it.
  final Duration fetchDeadline;

  /// The platform seam: `subscription.fetch`, `revision.ticket`,
  /// `revision.holds`, `subscription.foreground` and `data.refresh`.
  final SubscriptionHostCall host;

  /// The owning engine's document store. Resolved lazily and once per refresh
  /// service creation (the same one-store-per-runtime shape the service entry
  /// had).
  final SubscriptionStoreLookup storeOf;

  /// The wire-event emitter (`subscriptionState` / `subscriptionReport`).
  final SubscriptionEmit emit;

  /// The Go action bus (profileImport / profileExport) with the driver-attach
  /// wait baked in.
  final SubscriptionActionInvoke actionInvoke;

  /// Whether the Go action bus is attached. Production passes the driver's
  /// `driverReady`; a test harness may pass `() => true` so an action failure
  /// rethrows immediately instead of walking the attach window.
  final bool Function() driverReady;

  /// Set by [dispose]. A refresh already in flight may still be finishing its
  /// network read, but every host call and document-store acquisition after
  /// this point fails; no new queue job can write through a dead engine.
  bool _disposed = false;

  void _checkAlive() {
    if (_disposed) {
      throw StateError('the subscription runtime was disposed');
    }
  }

  Future<dynamic> _callHost(String method, [Map<String, dynamic>? args]) {
    _checkAlive();
    return host(method, args);
  }

  Future<ConfigurationStore> _store() {
    _checkAlive();
    return storeOf();
  }

  void _emitReport(String type, Map<String, dynamic> value) {
    if (_disposed) return;
    emit(type, value);
  }

  late final SubscriptionEngine subscriptionEngine = SubscriptionEngine(
    runRefresh: (gid, surface) async {
      final result = await (await subscriptionService()).refresh(
        gid,
        surface: surface,
        notifyErrors: surface != SubscriptionRefreshSurface.log,
      );
      if (result.applied) {
        // The owner wrote profiles.json; Kotlin's read cache and the UI catalog
        // must observe the new rows/metadata before the report dialog opens.
        await _callHost('data.refresh');
      }
      return result;
    },
    runCreate: (input) async {
      final result = await (await subscriptionService()).create(
        name: input.name,
        url: input.url,
        subOptionsJson: input.subOptionsJson,
        autoUpdate: input.autoUpdate,
        foreground: input.foreground,
      );
      // The new group and its rows were written by the owner; Kotlin's read
      // cache and the UI catalog must see them before the editor closes.
      await _callHost('data.refresh');
      return result;
    },
    listGroups: () async {
      final store = await _store();
      final groups = await store.groups();
      return <SubscriptionGroupRef>[
        for (final group in groups)
          SubscriptionGroupRef(
            id: group.id,
            name: group.name,
            url: group.url,
            archive: group.archive,
            skipAutoUpdate: group.skipAutoUpdate,
          ),
      ];
    },
    emit: emit,
    onForegroundAcquire: () => subscriptionForeground(true),
    onForegroundRelease: () => subscriptionForeground(false),
  )..start();

  SubscriptionRefreshService? subscriptionRefreshService;

  /// A subscription action can arrive before the kernel driver attached. Wait
  /// briefly for it; once the driver is ready, action errors propagate unchanged.
  Future<Object?> invokeSubscriptionAction(
    ActionMethod method,
    Map<String, dynamic> data,
  ) async {
    _checkAlive();
    for (var attempt = 0; ; attempt++) {
      _checkAlive();
      try {
        return await actionInvoke(method, data);
      } catch (_) {
        if (driverReady() || attempt >= 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }

  /// The wait loop above needs a driver-ready probe; without one it would spin
  /// 5 s on every action even when no driver will ever attach (the default
  /// keeps a channel-only test harness off the wait by rethrowing immediately).
  /// Production engines supply the real probe.

  Future<SubscriptionImportResult> parseSubscriptionBody(String body) async {
    final reply = await invokeSubscriptionAction(
      ActionMethod.profileImport,
      // Partial keeps the supported entries of a body with one unparseable
      // entry; the reconcile keeps the old rows of the skipped entries.
      <String, dynamic>{'text': body, 'partial': true},
    );
    final map = normalizePlatformValue(reply);
    if (map is! Map) throw StateError('profileImport reply is not a map');
    final nodes = <SubscriptionImportNode>[];
    for (final raw in (map['nodes'] as List? ?? const <Object?>[])) {
      final node = normalizePlatformValue(raw);
      if (node is! Map) continue;
      nodes.add(
        SubscriptionImportNode(
          type: '${node['type'] ?? ''}',
          name: '${node['name'] ?? ''}',
          json: '${node['json'] ?? ''}',
          identity: '${node['identity'] ?? ''}',
          dedupKey: '${node['dedupKey'] ?? ''}',
        ),
      );
    }
    return SubscriptionImportResult(
      nodes: nodes,
      supported: map['supported'] != false,
      text: '${map['reason'] ?? ''}',
      skipped: (map['skipped'] as num?)?.toInt() ?? 0,
    );
  }

  Future<String> identityOfStoredNode(NodeRow row) async {
    try {
      final reply = await invokeSubscriptionAction(
        ActionMethod.profileExport,
        <String, dynamic>{
          'json': row.outboundJson,
          if (row.name != null) 'name': row.name,
        },
      );
      final map = normalizePlatformValue(reply);
      if (map is Map && map['supported'] == true) {
        return '${map['identity'] ?? ''}';
      }
    } catch (_) {
      // Types the Go exporter has not ported fall back to content identity.
    }
    return '';
  }

  /// The host fetch seam: a `content://` body (ContentResolver) or a
  /// front/landing-proxy group's fetch goes through Kotlin's own
  /// `SubscriptionFetch`, then back as the Dart result shape. URLs and
  /// credentials never appear in the call's log line: the host only logs the
  /// group name, and its error text is already redacted.
  Future<SubscriptionFetchResult> hostSubscriptionFetch(
    String url, {
    required String subOptionsJson,
    int gid = 0,
  }) async {
    // The host seam's outer deadline (FD-01): a host that never replies must
    // not hold the queue's single worker. The refresh service's own deadline
    // stays as the outermost bound for the remaining work.
    final reply =
        await _callHost('subscription.fetch', <String, dynamic>{
          'url': url,
          'gid': gid,
          'subOptionsJson': subOptionsJson,
        }).timeout(
          fetchDeadline,
          onTimeout: () => throw const SubscriptionTransportException(
            'Subscription download timed out',
          ),
        );
    return SubscriptionHostFetchReply.parse(normalizePlatformValue(reply));
  }

  /// FD-13: the in-flight service creation. Refresh (queued) and create (not
  /// queued) can race the first `subscriptionService()`; sharing one future
  /// means one service instance instead of two racing creators where the
  /// second silently replaces the first.
  Future<SubscriptionRefreshService>? _serviceResolving;

  Future<SubscriptionRefreshService> subscriptionService() async {
    _checkAlive();
    final existing = subscriptionRefreshService;
    if (existing != null) return existing;
    final pending = _serviceResolving;
    if (pending != null) return pending;
    final future = _createService();
    _serviceResolving = future;
    future.then<void>(
      (_) {},
      onError: (Object error, StackTrace stackTrace) {
        // A failed creation is not cached: the next job retries instead of
        // replaying the error forever.
        if (identical(_serviceResolving, future)) _serviceResolving = null;
      },
    );
    return future;
  }

  Future<SubscriptionRefreshService> _createService() async {
    final store = await _store();
    final created = SubscriptionRefreshService(
      gateway: _aliveGateway(
        ConfigurationStoreSubscriptionGateway(
          store,
          identityResolver: identityOfStoredNode,
        ),
      ),
      hostFetcher: hostSubscriptionFetch,
      fetchDeadline: fetchDeadline,
      intentTicketOf: (gid) async {
        final reply = await _callHost('revision.ticket', <String, dynamic>{
          'payload': <String, dynamic>{'id': gid},
        });
        return (normalizePlatformValue(reply) as num?)?.toInt() ?? 0;
      },
      isCurrentIntent: (gid, ticket) async {
        final reply = await _callHost('revision.holds', <String, dynamic>{
          'payload': <String, dynamic>{'id': gid, 'ticket': ticket},
        });
        return normalizePlatformValue(reply) == true;
      },
      parser: parseSubscriptionBody,
      onReport: (gid, title, text, popup) {
        _emitReport('subscriptionReport', <String, dynamic>{
          'kind': popup ? 'popup' : 'status',
          'groupName': subscriptionEngine.groupNameOf(gid),
          'title': title,
          'text': text,
        });
      },
      onError: (gid, message) {
        _emitReport('subscriptionReport', <String, dynamic>{
          'kind': 'error',
          'groupName': subscriptionEngine.groupNameOf(gid),
          'text': message,
        });
      },
      onUnsupportedFeature: (gid, feature) {
        debugPrint('subscription: gid=$gid unsupported feature=$feature');
      },
    );
    subscriptionRefreshService = created;
    return created;
  }

  void subscriptionForeground(bool active) {
    unawaited(
      host
          .call('subscription.foreground', <String, dynamic>{'active': active})
          .then(
            (_) {},
            onError: (Object error) {
              debugPrint(
                'subscriptionRuntime: subscription.foreground failed: $error',
              );
            },
          ),
    );
  }

  // ---- the host command surface (served by the app bridge) ----

  /// Fire-and-forget `subscription.refresh`. Answers false when the group is
  /// ineligible or already queued (the per-gid dedupe), matching the old
  /// command arm this surface replaced.
  @override
  Future<bool> refresh(
    int gid, {
    bool showDiff = true,
    bool foreground = true,
  }) async {
    if (_disposed) return false;
    return subscriptionEngine.refresh(
      gid,
      showDiff: showDiff,
      foreground: foreground,
    );
  }

  /// Fire-and-forget `subscription.refreshAll`.
  @override
  Future<bool> refreshAll({
    bool onlyAllowed = false,
    bool foreground = true,
  }) async {
    if (_disposed) return false;
    return subscriptionEngine.refreshAll(
      onlyAllowed: onlyAllowed,
      foreground: foreground,
    );
  }

  /// Awaitable `subscription.refreshMany` (the WorkManager poll's reply): the
  /// queue must idle before the caller's answer settles.
  @override
  Future<void> refreshMany(
    Iterable<int> gids, {
    bool foreground = false,
  }) async {
    if (_disposed) return;
    await subscriptionEngine.refreshMany(gids, foreground: foreground);
  }

  /// `subscription.awaitIdle`.
  @override
  Future<void> awaitIdle() => subscriptionEngine.awaitIdle();

  /// Awaitable `subscription.create`: the editor blocks until validation and
  /// the document edits finished, then gets the new group id and report text.
  @override
  Future<Map<String, dynamic>> create(Map<String, dynamic> args) async {
    final created = await subscriptionEngine.create(
      SubscriptionCreateInput(
        name: '${args['name'] ?? ''}',
        url: '${args['url'] ?? ''}',
        subOptionsJson: '${args['subOptionsJson'] ?? '{}'}',
        autoUpdate: args['autoUpdate'] != false,
        foreground: args['foreground'] == true,
      ),
    );
    return <String, dynamic>{
      'ok': true,
      'gid': created.gid,
      'name': created.name,
      'added': created.added,
      'reportText': created.reportText,
    };
  }

  /// FD-07: whether [gid] is queued or running on this runtime's queue. The
  /// queue's per-gid dedupe also answers false to a refresh request; callers
  /// use this to tell "already updating" apart from "no such subscription".
  @override
  bool isSubscriptionQueued(int gid) =>
      subscriptionEngine.client.states.containsKey(gid);

  /// FD-05: the gateway refuses document writes once the runtime is disposed.
  /// A refresh that passed its stale check before dispose() must not apply
  /// through the dead engine — closing the in-flight window the 2 s
  /// `awaitIdle` fallback leaves open.
  SubscriptionDocumentGateway _aliveGateway(
    SubscriptionDocumentGateway inner,
  ) => _AliveGateway(inner, _checkAlive);

  /// Cancels the queue and the client's listeners. The owning engine calls
  /// this on dispose: a torn-down engine must not keep a queue whose next job
  /// would write through a dead host.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    // Let the queue observe the disposed seam and settle; a hung network read
    // must not keep the engine teardown waiting forever.
    try {
      await subscriptionEngine.awaitIdle().timeout(const Duration(seconds: 2));
    } on TimeoutException {
      // The runner is still in flight; its next host/store touch now fails.
    }
    await subscriptionEngine.dispose();
  }
}

/// FD-05: delegating gateway whose `apply` first checks runtime liveness. The
/// queue's runner resolves the service once; a job that is already past its
/// stale check when dispose() lands would otherwise still reach the store.
class _AliveGateway implements SubscriptionDocumentGateway {
  _AliveGateway(this._inner, this._checkAlive);

  final SubscriptionDocumentGateway _inner;
  final void Function() _checkAlive;

  @override
  Future<ConfigurationRow?> groupByGid(int gid) => _inner.groupByGid(gid);

  @override
  Future<List<NodeRow>> membersOfGroup(int gid) => _inner.membersOfGroup(gid);

  @override
  Future<String> identityJsonOf(NodeRow row) => _inner.identityJsonOf(row);

  @override
  Future<int> createSubscriptionGroup({
    required String name,
    required String url,
    required String subOptionsJson,
    bool autoUpdate = true,
  }) => _inner.createSubscriptionGroup(
    name: name,
    url: url,
    subOptionsJson: subOptionsJson,
    autoUpdate: autoUpdate,
  );

  @override
  Future<SubscriptionGatewayApplyResult> apply(
    SubscriptionGatewayApply request,
  ) async {
    _checkAlive();
    return _inner.apply(request);
  }

  @override
  Future<void> deleteSubscriptionGroup(int gid) =>
      _inner.deleteSubscriptionGroup(gid);
}
