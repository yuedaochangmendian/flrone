part of '../box.dart';

extension RoutesApi on BoxController {
  // Routing is a single global rule table (`global_route_rules.json`): Go owns
  // it and is its only writer, so every call goes through the JSON action bus.
  // The per-profile CRUD, rule sets, current marker and host selection channel
  // are gone with the multi-profile UI (UI and Go delete them in the same
  // round). Only the rule-set catalog search stays local: it reads installed
  // files, not route data.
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

  /// The whole ordered rule list, read over the JSON action bus.
  ///
  /// Go owns the one global table; there is deliberately no channel fallback —
  /// without the FFI driver there is no authoritative answer, and a stale
  /// snapshot must not be shown.
  Future<dynamic> routeGlobalRules() async =>
      (await _routeKernel()).invoke<Object?>(ActionMethod.getGlobalRules);

  /// Reads the table with its revision + etag envelope, for incremental edits.
  Future<RouteRulesSnapshot> routeGlobalRulesSnapshot() async =>
      RouteRulesSnapshot.fromWire(await routeGlobalRules());

  /// Applies one incremental edit under a revision guard. A stale base is a
  /// typed [RouteRulesStale] refusal: the caller reloads and reapplies, rather
  /// than merging into a table it has not seen.
  Future<RouteRulesPatchResult> routeSaveGlobalRulesPatch(
    RouteRulesPatch patch,
  ) async {
    final kernel = await _routeKernel();
    try {
      final result = RouteRulesPatchResult.fromWire(
        await kernel.invoke<Object?>(
          ActionMethod.saveGlobalRulesPatch,
          data: patch.toWire(),
        ),
      );
      // FD-15: the global rule table is a stats input (`stats.rules` reads
      // `global_route_rules.json`), and a rules edit produces no `profiles`
      // event. Drop the card stats here or the rendered cards keep the old
      // rules count until the next profile write.
      profileStatsCache.clear();
      return result;
    } on KernelProxyException catch (error) {
      final stale = RouteRulesStale.fromError(error);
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
  }) => call('settings.patch', {
    'value': values,
    if (restart) 'restart': true,
  });

  Future<dynamic> settingsReset(List<String> keys) =>
      call('settings.reset', {'keys': keys});

  Future<dynamic> preferencesSet(Map<String, dynamic> values) =>
      call('preferences.set', {'value': values});
}

/// The one channel call the data plane still needs: the host answers with the
/// Room file's path and the schema version it actually opened at. Everything
/// after that is a `dart:ffi` read — see `lib/data/route_profiles_source.dart`.
