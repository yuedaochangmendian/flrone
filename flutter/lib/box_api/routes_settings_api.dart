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

  /// The routing tables the library holds, with the active id. Upstream keeps
  /// several tables and selects one with `current_route_id`.
  Future<RouteProfileList> routeProfiles() async => RouteProfileList.fromWire(
    await (await _routeKernel()).invoke<Object?>(ActionMethod.getRouteProfiles),
  );

  /// The bundled routing-table presets, each with the native rules it carries.
  /// The host reads the asset; the kernel derives the rule-set providers when the
  /// table is created, so the mirror setting applies as it does for the default.
  Future<List<RoutePreset>> routePresets() async {
    final reply = json(await call('route.presets'));
    return [
      for (final item in (reply['presets'] as List? ?? const []))
        if (item is Map)
          RoutePreset(
            item['name']?.toString() ?? '',
            item['json']?.toString() ?? '',
          ),
    ];
  }

  /// Creates a table (id null) or renames one. A new table starts from the
  /// bundled default, or from [rules] when a preset supplies them, so it is
  /// immediately startable either way.
  Future<int> routeProfileSave({
    int? id,
    required String name,
    List<Object?>? rules,
  }) async {
    final reply = json(
      await (await _routeKernel()).invoke<Object?>(
        ActionMethod.saveRouteProfile,
        data: <String, dynamic>{
          'id': id ?? 0,
          'name': name,
          if (rules != null && rules.isNotEmpty) 'rules': rules,
        },
      ),
    );
    return (reply['id'] as num?)?.toInt() ?? 0;
  }

  /// Drops one table. The kernel refuses to delete the last one.
  Future<void> routeProfileDelete(int id) async {
    await (await _routeKernel()).invoke<Object?>(
      ActionMethod.deleteRouteProfile,
      data: <String, dynamic>{'id': id},
    );
  }

  Future<dynamic> settingsReset(List<String> keys) =>
      call('settings.reset', {'keys': keys});

  Future<dynamic> preferencesSet(Map<String, dynamic> values) =>
      call('preferences.set', {'value': values});
}

/// The one channel call the data plane still needs: the host answers with the
/// Room file's path and the schema version it actually opened at. Everything
/// after that is a `dart:ffi` read — see `lib/data/route_profiles_source.dart`.

/// The routing-table library as one snapshot.
class RouteProfileList {
  const RouteProfileList(this.profiles, this.current, this.version);

  final List<RouteProfile> profiles;
  final int current;
  final int version;

  factory RouteProfileList.fromWire(Object? wire) {
    final answer = json(wire);
    return RouteProfileList(
      [
        for (final item in (answer['profiles'] as List? ?? const []))
          if (item is Map)
            RouteProfile(
              (item['id'] as num?)?.toInt() ?? 0,
              item['name']?.toString() ?? '',
              rules: (item['rules'] as num?)?.toInt() ?? 0,
              ruleSets: (item['ruleSets'] as num?)?.toInt() ?? 0,
            ),
      ],
      (answer['current'] as num?)?.toInt() ?? 0,
      (answer['version'] as num?)?.toInt() ?? 0,
    );
  }
}

/// One named routing table.
/// One bundled routing-table preset: its display name and the asset text. The
/// text holds `{name, rules}` in the kernel's own rule format; [rules] is what
/// the create action seeds a table with.
class RoutePreset {
  const RoutePreset(this.name, this.text);

  final String name;
  final String text;

  /// The preset's rules, or an empty list when the asset is unreadable. The
  /// kernel validates them on create, so a bad preset fails there by name.
  List<Object?> get rules {
    try {
      final decoded = json(jsonDecode(text));
      return (decoded['rules'] as List? ?? const []).cast<Object?>();
    } catch (_) {
      return const [];
    }
  }

  /// The name the asset declares, falling back to the file name.
  String get label {
    try {
      final declared = json(jsonDecode(text))['name']?.toString() ?? '';
      return declared.isEmpty ? name : declared;
    } catch (_) {
      return name;
    }
  }
}

class RouteProfile {
  const RouteProfile(this.id, this.name, {this.rules = 0, this.ruleSets = 0});
  final int id;
  final String name;

  /// What the table carries, for the card's summary line.
  final int rules;
  final int ruleSets;
}
