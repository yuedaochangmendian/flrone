part of '../box.dart';

extension ConnectionsApi on BoxController {
  /// Starts (`visible`), parks (`visible: false, pause: true`) or closes the core feed.
  ///
  /// The page's activity gate keeps its three states: full while on screen,
  /// parked while covered or backgrounded (the rows already rendered stay, but
  /// the core stops sampling), and off on dispose (the rendered rows are
  /// dropped too). The core computes rates and the closed ring; the feed is a
  /// push, so there is no host-side sampler to park.
  Future<bool> connectionsSetVisible(bool visible, {bool pause = false}) async {
    final sent = await watchConnectionFeed('rows', visible, intervalMs: 1500);
    if (!visible && !pause) clearConnections();
    return sent;
  }

  Future<bool> connectionsCloseAll() =>
      invokeConnectionAction(ActionMethod.connectionsCloseAll);

  Future<bool> connectionsClose(dynamic id) =>
      invokeConnectionAction(ActionMethod.connectionsClose, {'id': '$id'});
}

extension GroupCatalogApi on BoxController {
  /// Drops the cached node catalog so the next [groupNodes] re-reads the bridge.
  ///
  /// Call this from a profile/group *write* path when the write does not itself
  /// raise a `state` aspect (the regular host push does, and is picked up by the
  /// revision check in [groupNodes]).
  void invalidateGroupNodesCache() {
    groupNodesCache = null;
    groupNodesCacheRevision = -1;
  }

  /// Attaches the kernel on demand for the catalog read. Attaching is not
  /// starting: the prewarmed service engine opens the FFI driver with no box
  /// ([RoutesApi._routeKernel] does the same). The picker works before a VPN
  /// start; only a document that Dart has not written yet has no answer.
  Future<ActionInvoker> _catalogKernel() async {
    final attached = kernel.attached;
    if (attached != null) return attached;
    try {
      await attachKernel(timeout: BoxController.kernelAttachTimeout);
    } catch (_) {
      // The engine is still booting (or gone); the typed answer below is the
      // one the picker shows, not the transport's internal wording.
    }
    return kernel.attached ??
        (throw const KernelProxyException(
          'The core is still starting. Try the picker again in a moment.',
          unanswered: true,
        ));
  }

  /// The outbound picker's list: every node of every group, id and tag only.
  ///
  /// ADR 0004 P4: the bus is the single read of the Dart-owned profiles.json
  /// (Go `handleGroupNodes` / `readProfilesDocument`). The old `groups.nodes`
  /// channel arm read the *same* file, so keeping it as a fallback was a second,
  /// duplicate read, not a Room rescue; it is gone. A failed or missing document
  /// is an error rather than a silent empty list.
  ///
  /// The picker is opened repeatedly while profiles/groups stay untouched, and
  /// these rows are the largest payload the bridge builds. A non-empty result
  /// is cached on the controller and returned for repeat calls until the
  /// `state` aspect revision moves (the aspect notifier covers both the host
  /// `profiles`/`groups` pushes and the local write paths). Empty results are
  /// never cached, so a profile set written after an empty read is picked up
  /// on the next open.
  Future<List<Json>> groupNodes() async {
    final revision = revisionOf(BoxAspect.state);
    final cached = groupNodesCache;
    if (cached != null && groupNodesCacheRevision == revision) return cached;

    final nodes = rows(
      json(
        await (await _catalogKernel()).invoke<Object?>(ActionMethod.groupNodes),
      )['nodes'],
    );
    // Only non-empty results are worth caching; an empty catalog keeps trying
    // the bus so a newly written profile set is picked up immediately.
    if (nodes.isNotEmpty) {
      // Only cache when the state aspect did not move during the fetch: a
      // write landing mid-flight would otherwise be masked by storing the
      // *new* revision next to pre-write rows.
      if (revisionOf(BoxAspect.state) == revision) {
        groupNodesCache = nodes;
        groupNodesCacheRevision = revision;
      }
    } else {
      invalidateGroupNodesCache();
    }
    return nodes;
  }
}

extension SpeedTestApi on BoxController {
  /// The running box's outbound tags, the speed screen's outbound picker.
  ///
  /// Needs a live core: Go's `currentInstance()` reports "instance is not
  /// running" when the VPN is down, so callers must either start the VPN first
  /// or use [GroupCatalogApi.groupNodes] (which needs no running core).
  Future<List<String>> speedTestOutbounds() async {
    final attached = kernel.attached;
    if (attached == null) {
      throw StateError(
        'The outbound list needs the running core; start the VPN first',
      );
    }
    final result = await attached.invoke<Object?>(
      ActionMethod.speedTestOutbounds,
    );
    final list = json(result)['outbounds'];
    return [for (final value in list as List? ?? const []) value.toString()];
  }
}

/// Bridge-performance reads on the JSON action bus (performance_actions.go).
///
/// These need a live core: the Go handlers resolve the running instance through
/// `currentInstance()`, so a stopped VPN is an error rather than silent zeros.
/// The bus is attached without starting anything — a read here is as harmless
/// as a route read before a connect.
extension BridgePerformanceApi on BoxController {
  Future<ActionInvoker> _performanceKernel() async {
    final attached = kernel.attached;
    if (attached != null) return attached;
    try {
      await attachKernel(timeout: BoxController.kernelAttachTimeout);
    } catch (_) {
      // The engine may still be booting; the typed precondition below is the
      // one a caller shows, not the transport's internal wording.
    }
    return kernel.attached ??
        (throw const KernelProxyException(
          'The core is still starting. Try again in a moment.',
          unanswered: true,
        ));
  }

  /// Tells the core whether the app is backgrounded: auto-selectors probe less
  /// often. This deliberately does not pause the instance — doing so would
  /// suppress the auto-selector/URLTest/WireGuard periodic recovery the tunnel
  /// needs. Device doze is the separate setDoze action, driven by the host.
  ///
  /// Process-wide and idempotent: the lifecycle observer only sends on a real
  /// state transition, so a resume/pause pair is one action each.
  Future<bool> setScreenOff(bool off) async {
    final reply = await (await _performanceKernel()).invoke<Object?>(
      ActionMethod.setScreenOff,
      data: {'off': off},
    );
    return reply is bool ? reply : true;
  }
}

/// Go runtime memory accounting on the JSON action bus.
///
/// Unlike the bridge-performance reads above, [runtimeMemory] is answered even
/// with no running instance — the Go handler reads the runtime directly — so a
/// stopped core reports its own (idle) footprint rather than an error. The two
/// control calls are process-wide and idempotent.
extension KernelMemoryApi on BoxController {
  Future<KernelMemoryStats> runtimeMemory() async {
    final reply = json(
      await (await _performanceKernel()).invoke<Object?>(
        ActionMethod.runtimeMemory,
      ),
    );
    return KernelMemoryStats.fromJson(reply);
  }

  /// [full] runs `debug.FreeOSMemory()`; false is the light `runtime.GC()` used
  /// for ordinary memory-pressure hints. It is required: the Go handler refuses
  /// a missing/mistyped flag rather than silently picking the expensive path.
  /// Both values work with no running instance.
  ///
  /// This is the Go half of the user-facing "release memory" action. The ART /
  /// decoded-image half is [DashboardApi.dashboardTrimArtMemory]; neither half
  /// alone releases the whole process, so callers that report a single
  /// "released" result must run both (as components/memory_panel.dart does).
  Future<bool> forceGc({required bool full}) async {
    final reply = await (await _performanceKernel()).invoke<Object?>(
      ActionMethod.forceGC,
      data: {'full': full},
    );
    return reply is bool ? reply : true;
  }

  /// The lifecycle hook's trim (`forceGc` action with `idleOnly: true`): one
  /// light runtime.GC followed by the platform's native allocator purge, both
  /// refused by the Go side while a kernel instance runs. Distinct from
  /// [forceGc] above — that is the panel's contract (a mandatory `full` flag),
  /// this one answers {collected, idle}.
  Future<IdleGcResult> forceGcIdle() async {
    final reply = await (await _performanceKernel()).invoke<Object?>(
      ActionMethod.forceGc,
      data: {'idleOnly': true},
    );
    return IdleGcResult.fromJson(reply);
  }

  /// Raw runtime metrics (`memoryMetrics` action): the MemStats fields the
  /// background hook records plus whether a kernel instance is running.
  /// Works with no running instance, like [runtimeMemory] above.
  Future<KernelRuntimeMetrics> memoryMetrics() async {
    final reply = json(
      await (await _performanceKernel()).invoke<Object?>(
        ActionMethod.memoryMetrics,
      ),
    );
    return KernelRuntimeMetrics.fromJson(reply);
  }

  Future<bool> setLogStream(bool enabled) async {
    final reply = await (await _performanceKernel()).invoke<Object?>(
      ActionMethod.setLogStream,
      data: {'enabled': enabled},
    );
    return reply is bool ? reply : true;
  }
}
