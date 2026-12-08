part of '../box.dart';

extension RoutesApi on BoxController {
  // Routing is one native sing-box route object (`route_object.json`): Go owns
  // it and is its only writer, so every call goes through the JSON action bus.
  // The retired Throne rule table and its actions are gone. Only the rule-set
  // catalog search stays local: it reads installed files, not route data.
  //
  // The bus is attached on demand and attaching is not starting: the prewarmed
  // service engine opens the FFI driver without a box (`KernelService.initialize`),
  // and a connect only resolves that engine's port and says hello (see
  // [attachKernel]). Waiting for a `running` dashboard event before connecting
  // made opening Routing before a start read as "start the VPN first", which a
  // route read or write never needed.
  Future<ActionInvoker> _routeKernel() async {
    final attached = kernel.attached;
    if (attached != null) return attached;
    try {
      await attachKernel(timeout: BoxController.kernelAttachTimeout);
    } catch (_) {
      // The engine is still booting (or gone); the typed answer below is the
      // one the routing screen shows, not the transport's internal wording.
    }
    return kernel.attached ??
        (throw const KernelProxyException(
          'The core is still starting. Try routing again in a moment.',
          unanswered: true,
        ));
  }

  /// The native sing-box route object: the whole route surface the kernel
  /// emits (providers, rules, final, default resolver) with its revision.
  Future<RouteObjectSnapshot> routeObjectSnapshot() async =>
      RouteObjectSnapshot.fromWire(
        await (await _routeKernel()).invoke<Object?>(
          ActionMethod.getRouteObject,
        ),
      );

  /// Replaces the native route document under a revision guard. A stale base
  /// is a typed [RouteObjectStale] refusal: reload and reapply, never merge.
  Future<RouteObjectSaveResult> routeObjectSave(
    Json route, {
    required int baseVersion,
  }) async {
    final kernel = await _routeKernel();
    try {
      return RouteObjectSaveResult.fromWire(
        await kernel.invoke<Object?>(
          ActionMethod.saveRouteObject,
          data: <String, dynamic>{'route': route, 'baseVersion': baseVersion},
        ),
      );
    } on KernelProxyException catch (error) {
      final stale = RouteObjectStale.fromError(error);
      if (stale != null) throw stale;
      rethrow;
    }
  }

  /// The managed-configuration policy (`managed_config.json`): the switches and
  /// optional template the managed pipeline emits dns/route from. Go owns the
  /// document; a missing one reads as the disabled default.
  Future<ManagedConfigSnapshot> managedConfigSnapshot() async =>
      ManagedConfigSnapshot.fromWire(
        await (await _routeKernel()).invoke<Object?>(
          ActionMethod.getManagedConfig,
        ),
      );

  /// Replaces the managed policy under a revision guard, with the same typed
  /// stale refusal the route document uses.
  Future<ManagedConfigSnapshot> managedConfigSave(
    Json managed, {
    required int baseVersion,
  }) async {
    final kernel = await _routeKernel();
    try {
      return ManagedConfigSnapshot.fromWire(
        await kernel.invoke<Object?>(
          ActionMethod.saveManagedConfig,
          data: <String, dynamic>{
            'managed': managed,
            'baseVersion': baseVersion,
          },
        ),
      );
    } on KernelProxyException catch (error) {
      final stale = RouteObjectStale.fromError(error);
      if (stale != null) throw stale;
      rethrow;
    }
  }

  /// The rule-set catalog search. This is not route data: it reads the
  /// installed `srslist.h` file through [DataApi.dataPath]'s directory fact
  /// (ADR 0005 phase 3), so the `routes.ruleSets` channel arm is gone. No FFI
  /// driver is needed, only the host's `data.path`.
  Future<dynamic> routeRuleSets(String query, int limit, {int offset = 0}) =>
      ruleSets.search(query, limit, offset: offset);
}

/// The native route document as one consistent snapshot: the route object plus
/// the revision and digest Go stamped on it. A save is only valid while
/// [version] still matches the store's revision.
class RouteObjectSnapshot {
  const RouteObjectSnapshot(this.route, this.version, this.etag);

  final Json route;
  final int version;
  final String etag;

  factory RouteObjectSnapshot.fromWire(Object? wire) {
    final answer = json(wire);
    final route = answer['route'];
    return RouteObjectSnapshot(
      route is Map
          ? Json.from(route.cast<String, dynamic>())
          : <String, dynamic>{},
      (answer['version'] as num?)?.toInt() ?? 0,
      answer['etag']?.toString() ?? '',
    );
  }
}

/// The result of an accepted route save: the new revision and digest.
class RouteObjectSaveResult {
  const RouteObjectSaveResult(this.route, this.version, this.etag);

  final Json route;
  final int version;
  final String etag;

  factory RouteObjectSaveResult.fromWire(Object? wire) {
    final snapshot = RouteObjectSnapshot.fromWire(wire);
    return RouteObjectSaveResult(
      snapshot.route,
      snapshot.version,
      snapshot.etag,
    );
  }
}

/// A refused route save because the store moved since the snapshot was taken.
class RouteObjectStale implements Exception {
  const RouteObjectStale(this.currentVersion, this.etag, this.message);

  final int currentVersion;
  final String etag;
  final String message;

  static RouteObjectStale? fromError(Object? error) {
    if (error is RouteObjectStale) return error;
    if (error is! KernelProxyException) return null;
    final details = error.details;
    if (details is! Map || details['kind'] != 'stale') return null;
    return RouteObjectStale(
      (details['version'] as num?)?.toInt() ?? 0,
      details['etag']?.toString() ?? '',
      error.message,
    );
  }

  @override
  String toString() =>
      'RouteObjectStale(version=$currentVersion, etag=$etag): $message';
}

// Settings authoritative rows stay on the channel (ADR 0002 amended, ADR 0005
// phase 2): Room is the only writer for `ThroneSettings`. UI-only keys are Dart's
// `preferences` document (uiOnlyKeys / ui_overlay.dart) and never cross it. A
// bus-first arm here silently swallowed every write once the FFI driver attached,
// so the authoritative domain stays channel-only.
extension SettingsApi on BoxController {
  Future<dynamic> settingsSet(
    String key,
    dynamic value, {
    bool restart = false,
  }) => call('settings.set', {
    'key': key,
    'value': value,
    if (restart) 'restart': true,
  });

  /// [restart] is the UI's explicit "rebuild the running service for this patch"
  /// intent. The host still derives the real apply level from the keys (a patch
  /// can arrive from other callers), but carrying the intent keeps the channel
  /// contract observable in widget tests.
  Future<dynamic> settingsPatch(
    Map<String, dynamic> values, {
    bool restart = false,
  }) => call('settings.patch', {'value': values, if (restart) 'restart': true});

  Future<dynamic> settingsReset(List<String> keys) =>
      call('settings.reset', {'keys': keys});

  Future<dynamic> preferencesSet(Map<String, dynamic> values) =>
      call('preferences.set', {'value': values});
}

/// The one channel call the data plane still needs: the host answers with the
/// Room file's path and the schema version it actually opened at. Everything
/// after that is a `dart:ffi` read — see `lib/data/route_profiles_source.dart`.

/// The managed policy as one consistent snapshot: the policy object plus the
/// revision and digest Go stamped on it.
class ManagedConfigSnapshot {
  const ManagedConfigSnapshot(
    this.managed,
    this.version,
    this.etag, [
    this.rules = const [],
  ]);

  final Json managed;
  final int version;
  final String etag;

  /// The routing table Go resolved for this policy: one row per rule with its
  /// key, its outbound, and whether that outbound can be changed.
  final List<ManagedRouteRule> rules;

  /// Whether the managed pipeline generates dns/route for this container.
  /// Absent means on: the managed template is the default surface, and only an
  /// explicit false opts back into the per-setting generators.
  bool get enabled => managed['enabled'] != false;

  factory ManagedConfigSnapshot.fromWire(Object? wire) {
    final answer = json(wire);
    final managed = answer['managed'];
    return ManagedConfigSnapshot(
      managed is Map
          ? Json.from(managed.cast<String, dynamic>())
          : <String, dynamic>{},
      (answer['version'] as num?)?.toInt() ?? 0,
      answer['etag']?.toString() ?? '',
      [
        for (final item in (answer['rules'] as List? ?? const []))
          if (item is Map)
            ManagedRouteRule.fromWire(Json.from(item.cast<String, dynamic>())),
      ],
    );
  }
}

/// One row of the managed routing table.
class ManagedRouteRule {
  const ManagedRouteRule({
    required this.key,
    required this.outbound,
    required this.action,
    required this.editable,
  });

  /// The rule's identity for a saved outbound choice (its first rule-set tag,
  /// or `action:<name>` for the pipeline's own steps).
  final String key;
  final String outbound;
  final String action;

  /// Only a rule that routes can be retargeted; sniff / hijack / resolve cannot.
  final bool editable;

  /// The label the list shows: a rule-set tag reads as itself, an action row
  /// reads as its action.
  String get label =>
      key.startsWith('action:') ? key.substring('action:'.length) : key;

  factory ManagedRouteRule.fromWire(Json wire) => ManagedRouteRule(
    key: wire['key']?.toString() ?? '',
    outbound: wire['outbound']?.toString() ?? '',
    action: wire['action']?.toString() ?? '',
    editable: wire['editable'] == true,
  );
}
