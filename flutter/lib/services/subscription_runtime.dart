// The subscription queue runtime (ADR 0008 S6 production wiring), extracted
// from the service engine's entrypoint so either engine can host it.
//
// The queue must live in the engine that owns `documents/profiles.json`
// (single-writer, S6). W1 moved that ownership to the UI engine
// (`ProfileDocumentOwner`), so the queue has to move with it — a queue left in
// the service engine fails on every write the moment the UI owner retires the
// service-side writer. This class is the engine-agnostic half of the wiring
// `service_entry.dart` used to inline:
//
//   * one [SubscriptionEngine] (the pure queue + per-gid dedupe client);
//   * one [SubscriptionRefreshService] built lazily against the host's document
//     store (the owner's own `ConfigurationStore`, so the writes go through the
//     same serialized edit path as every other document mutation);
//   * the Go parser via the `profileImport` action (and the row identity via
//     `profileExport`), reached through the injected action invoker with the
//     same driver-attach wait the service worker had;
//   * the intent-ticket seam (`revision.ticket` / `revision.holds`) and the
//     host fetch seam (`subscription.fetch`), plus the foreground hold
//     (`subscription.foreground`) — all one `host.call` shape both engines
//     speak;
//   * report/state emission as the wire events `subscriptionState` /
//     `subscriptionReport` the UI's event dispatcher already consumes.
//
// The host decides where each seam goes (the service engine's `host.call`, the
// UI engine's box bridge `profiles.platform` arm, or a test double); this file
// holds no channel and no business logic of its own.

import 'dart:async' show TimeoutException, unawaited;

import 'package:flutter/foundation.dart' show debugPrint;

import '../core/action.dart' show ActionMethod;
import '../core/platform_value.dart' show normalizePlatformValue;
import '../data/configuration_store.dart' show ConfigurationStore, NodeRow;
import 'subscription_engine.dart';
import 'subscription_refresh.dart'
    show
        ConfigurationStoreSubscriptionGateway,
        ProfileImportResult,
        ProfileImportNode,
        SubscriptionRefreshService,
        SubscriptionRefreshSurface;
import 'subscription_transport.dart'
    show SubscriptionFetchResult, SubscriptionHostFetchReply;

/// The small host-call face the runtime needs. The service engine passes its
/// [KernelHost-like] `call`; the UI engine passes the box bridge's
/// `controller.call`; tests record. Every method the runtime invokes is a
/// literal name audited by `tools/diagnostics/channel_audit.py`.
typedef SubscriptionHostCall = Future<dynamic> Function(
  String method, [
  Map<String, dynamic>? args,
]);

/// The Go action-bus face the parser and the row identity need. The service
/// engine passes its worker's `invokeSubscriptionAction`; the UI engine passes
/// the driver's action invoker (with the same attach wait); tests stub it.
typedef SubscriptionActionInvoke = Future<Object?> Function(
  ActionMethod method,
  Map<String, dynamic> data,
);

/// The engine-facing event emitter. The service engine delivers over the UI
/// port envelope `{type: 'event', value: {type, value}}`; the UI engine routes
/// straight into `controller.handleEvent`.
typedef SubscriptionEmit = void Function(
  String type,
  Map<String, dynamic> value,
);

/// The document-store face. The owning engine resolves its own store lazily —
/// the service engine's gate (`ownerRetired`) refuses writes it no longer owns,
/// the UI engine's owner resolves its own file — so the runtime never opens a
/// path itself.
typedef SubscriptionStoreLookup = Future<ConfigurationStore> Function();

/// One hostable subscription queue runtime. Behaviour is byte-identical to the
/// inline service_entry wiring: same queue state machine, same reports, same
/// create/refresh/schedule semantics, same parser via `profileImport`, same
/// revision tickets, same foreground hold.
class SubscriptionRuntime {
  SubscriptionRuntime({
    required this.host,
    required this.storeOf,
    required this.emit,
    required this.actionInvoke,
    this.driverReady = _driverAlwaysReady,
  });

  static bool _driverAlwaysReady() => true;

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

  /// Whether the Go action bus is attached. The service engine passes its
  /// worker's `service.driverReady`; the UI engine passes the driver proxy's
  /// `driverReady`; a test harness passes `() => true` so an action failure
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
  /// briefly for it (the same 5 s window the service worker had); once the
  /// driver is ready, action errors propagate unchanged.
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

  Future<ProfileImportResult> parseSubscriptionBody(String body) async {
    final reply = await invokeSubscriptionAction(
      ActionMethod.profileImport,
      // Partial keeps the supported entries of a body with one unparseable
      // entry; the reconcile keeps the old rows of the skipped entries.
      <String, dynamic>{'text': body, 'partial': true},
    );
    final map = normalizePlatformValue(reply);
    if (map is! Map) throw StateError('profileImport reply is not a map');
    final nodes = <ProfileImportNode>[];
    for (final raw in (map['nodes'] as List? ?? const <Object?>[])) {
      final node = normalizePlatformValue(raw);
      if (node is! Map) continue;
      nodes.add(
        ProfileImportNode(
          type: '${node['type'] ?? ''}',
          name: '${node['name'] ?? ''}',
          json: '${node['json'] ?? ''}',
          identity: '${node['identity'] ?? ''}',
          dedupKey: '${node['dedupKey'] ?? ''}',
        ),
      );
    }
    return ProfileImportResult(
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
    final reply = await _callHost('subscription.fetch', <String, dynamic>{
      'url': url,
      'gid': gid,
      'subOptionsJson': subOptionsJson,
    });
    return SubscriptionHostFetchReply.parse(normalizePlatformValue(reply));
  }

  Future<SubscriptionRefreshService> subscriptionService() async {
    final existing = subscriptionRefreshService;
    if (existing != null) return existing;
    final store = await _store();
    final created = SubscriptionRefreshService(
      gateway: ConfigurationStoreSubscriptionGateway(
        store,
        identityResolver: identityOfStoredNode,
      ),
      hostFetcher: hostSubscriptionFetch,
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

  // ---- the host command surface (the same arms the service engine served) ----

  /// Fire-and-forget `subscription.refresh`. Answers false when the group is
  /// ineligible or already queued (the per-gid dedupe), matching the service
  /// engine's old command arm.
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
  Future<bool> refreshAll({bool onlyAllowed = false, bool foreground = true}) async {
    if (_disposed) return false;
    return subscriptionEngine.refreshAll(
      onlyAllowed: onlyAllowed,
      foreground: foreground,
    );
  }

  /// Awaitable `subscription.refreshMany` (the WorkManager poll's reply): the
  /// queue must idle before the caller's answer settles.
  Future<void> refreshMany(Iterable<int> gids, {bool foreground = false}) async {
    if (_disposed) return;
    await subscriptionEngine.refreshMany(gids, foreground: foreground);
  }

  /// `subscription.awaitIdle`.
  Future<void> awaitIdle() => subscriptionEngine.awaitIdle();

  /// Awaitable `subscription.create`: the editor blocks until validation and
  /// the document edits finished, then gets the new group id and report text.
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

  /// Cancels the queue and the client's listeners. The owning engine calls
  /// this on dispose: a torn-down engine must not keep a queue whose next job
  /// would write through a dead host.
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    // Let the queue observe the disposed seam and settle; a hung network read
    // must not keep the engine teardown waiting forever.
    try {
      await subscriptionEngine.awaitIdle().timeout(
            const Duration(seconds: 2),
          );
    } on TimeoutException {
      // The runner is still in flight; its next host/store touch now fails.
    }
    await subscriptionEngine.dispose();
  }
}
