#!/usr/bin/env python3
"""Regression tests for the FFI hardening (2026-11-04).

These are static contract tests: they run on any CI image without Go, the NDK
or an Android device, and fail the moment one of the runtime fixes is regressed
by a regenerated file or an over-eager refactor. Architecture-level symbol
equality is covered by symbol_audit.py; this file covers *behavioural intent*.

Run:  python3 tools/diagnostics/ffi_regression_test.py
"""

from __future__ import annotations

import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "buildScript" / "core-patch" / "core" / "mobile"
CORE = ROOT / "flutter" / "lib" / "core"
LIVE = ROOT / "tools" / "bindgen" / "live_exports.txt"


def load_live_exports() -> set[str]:
    syms = set()
    for line in LIVE.read_text(encoding="utf-8").splitlines():
        code = line.split("#", 1)[0].strip()
        if code:
            syms.add(code)
    return syms


def export_body(source: str, name: str) -> str:
    match = re.search(rf"^//export {name}\s*$\n^func {name}\(.*?^\}}", source, re.S | re.M)
    if not match:
        raise AssertionError(f"missing export body: {name}")
    return match.group(0)


class FfiHardeningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.calls = (PATCH / "bridge_calls.go").read_text(encoding="utf-8")
        cls.runtime = (PATCH / "bridge_runtime.go").read_text(encoding="utf-8")
        cls.dartbridge = (PATCH / "dartbridge.go").read_text(encoding="utf-8")
        cls.service = (CORE / "kernel_service.dart").read_text(encoding="utf-8")
        cls.worker = (CORE / "kernel_worker.dart").read_text(encoding="utf-8")
        cls.box = (ROOT / "flutter" / "lib" / "box.dart").read_text(encoding="utf-8")
        cls.lifecycle = (
            ROOT / "flutter" / "lib" / "data" / "box_lifecycle.dart"
        ).read_text(encoding="utf-8")

    def test_pinned_exports_are_on_the_live_surface(self) -> None:
        """Every throne_* symbol this file pins must exist in live_exports.txt.

        A regression test that silently pins a pruned export is worse than no
        test: it passes against a file the app no longer links. Keep the pins
        honest by checking them against the same whitelist symbol_audit uses.
        """
        live = load_live_exports()
        pinned = {
            "throne_handle_stats", "throne_Instance_close", "throne_handle_release",
            "throne_status_snapshot", "throne_Instance_alive", "throne_Instance_start",
            "throne_TunOptions_toJSON", "throne_start_tun", "throne_register_callbacks",
            "throne_run_action", "throne_host_call", "throne_free",
            "throne_detach_message_port",
        }
        self.assertLessEqual(pinned, live,
                             f"pinned exports missing from the whitelist: {sorted(pinned - live)}")
        for name, source in (("calls", self.calls), ("runtime", self.runtime)):
            exports = set(re.findall(r"^//export (throne_\w+)", source, re.M))
            self.assertLessEqual(exports, live,
                                 f"{name} exports missing from the whitelist: {sorted(exports - live)}")

    def test_panics_cannot_cross_cgo(self) -> None:
        for name, source in (("calls", self.calls), ("runtime", self.runtime),
                             ("dartbridge", self.dartbridge)):
            self.assertNotRegex(source, r"\bpanic\(", f"{name} can still abort the process")
        self.assertIn("func guardExport(name string)", self.calls)
        self.assertIn("func initDartApi(api unsafe.Pointer) error", self.dartbridge)

    def test_handle_table_is_observable_and_releasable(self) -> None:
        self.assertIn("handleCreated++", self.calls)
        self.assertIn("handleReleased++", self.calls)
        self.assertIn("handleWarnThreshold", self.calls)
        self.assertIn("throne_handle_stats", self.calls)
        close = export_body(self.calls, "throne_Instance_close")
        self.assertIn("throne_handle_release(handle)", close,
                      "closing an Instance must drop its handle")

    def test_status_snapshot_is_one_crossing_without_a_handle(self) -> None:
        snap = export_body(self.runtime, "throne_status_snapshot")
        self.assertNotIn("marshal_handle", snap)
        # The export is a thin thunk; the one-crossing read (and its degraded
        # fence) lives in the plain-Go body so a Go test can exercise it.
        self.assertIn("statusSnapshotJSON(int64(handle))", snap)
        start = self.runtime.index("func statusSnapshotJSON(")
        body = self.runtime[start:self.runtime.index("\nfunc ", start + 10)]
        for field in ("memory", "goroutines", "connectionsIn", "connectionsOut",
                      "uplink", "downlink", "uplinkTotal", "downlinkTotal"):
            self.assertIn(f'"{field}"', body)
        self.assertIn("emitStatusFrame(snap)", body,
                      "the UI is driven by a pushed binary status frame, not by a poll result")

    def test_ui_isolate_never_opens_the_ffi_library(self) -> None:
        # The service engine owns the FFI in its main isolate (Bettbox-style).
        # The UI side must still never touch DynamicLibrary; the service-side
        # worker opens the library directly, with no second isolate or port hop.
        self.assertNotIn("Isolate.run", self.service)
        self.assertNotIn("DynamicLibrary.open", self.service)
        self.assertIn("KernelWorker.spawn()", self.service)
        self.assertNotIn("dart:isolate", self.worker,
                         "the in-process worker must not depend on dart:isolate")
        self.assertNotIn("Isolate.spawn", self.worker,
                         "the worker must not spin up a second isolate")
        self.assertNotIn("ReceivePort", self.worker)
        self.assertNotIn("SendPort", self.worker)
        self.assertIn("DynamicLibrary.open('libthrone.so')", self.worker,
                      "the service engine's worker must hold the FFI directly")
        self.assertIn("KernelHeartbeatPolicy", self.worker)

    def test_temporary_wrappers_are_released_explicitly(self) -> None:
        for call in ("options.release()", "current.release()", "result.release()"):
            self.assertIn(call, self.worker, f"missing explicit release: {call}")

    def test_startup_failure_is_visible_to_the_ui(self) -> None:
        # The lifecycle extraction moved the driver attach from box.dart to
        # BoxLifecycle.start(); the invariant is the same: connect sits in a try
        # whose failure reaches the controller, and a failed `ready` answer still
        # lands in startupError. The kernel service itself stays optional.
        init = self.lifecycle.index("await _kernel().connect();")
        catch = self.lifecycle.find("_onConnectFailed();", init)
        self.assertGreater(catch, init,
                           "kernel.connect() must be inside a try that reports the failure")
        self.assertIn("onConnectFailed:", self.box,
                      "the lifecycle's connect-failure callback must stay wired to the controller")
        self.assertIn("startupError = describe(error);", self.box)

    def test_lost_core_is_detected_and_recovered(self) -> None:
        self.assertIn("'type': 'lost'", self.worker)
        self.assertIn("throneStatusSnapshot(ffi, current.handle)", self.worker)
        # A status read that fails is not a dead core: the cheap liveness probe
        # must be asked before a miss is counted, or a busy box gets restarted.
        self.assertIn("throne_Instance_alive(current.handle)", self.worker)
        self.assertIn("_recoverOnce()", self.service)
        self.assertIn("the kernel stopped responding", self.service)

    def test_worker_covers_every_kernel_operation(self) -> None:
        # With the command enum gone, the contract is now the concrete methods
        # implemented by the in-process worker (they back the KernelWorker
        # interface the service engine drives). Keep every operation pinned.
        for method in ("createInstance", "start", "stop", "setHeartbeat",
                       "needWifiState", "updateWifiState", "updateRuleSets",
                       "dispose"):
            self.assertIsNotNone(
                re.search(rf"^\s*Future<.*>\s+{method}\s*\(", self.worker, re.M),
                f"worker is missing the {method} operation",
            )
        self.assertNotIn("KernelCommand", self.worker,
                         "the command enum must not survive the no-worker refactor")

    def test_ffi_path_registers_vpn_service_before_open_tun(self) -> None:
        """The FFI start skips startProcesses(), so openTun would see a null service."""
        base = (ROOT / "app" / "src" / "main" / "java" / "io" / "nekohasekai" /
                "sagernet" / "bg" / "BaseService.kt").read_text(encoding="utf-8")
        platform = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" /
                    "bridge" / "FlroneCorePlatform.kt").read_text(encoding="utf-8")
        self.assertIn("DataStore.vpnService ?: run", platform,
                      "openTun must still depend on the registered VpnService")
        self.assertIn("openTun without a live VpnService", platform,
                      "a missing VpnService must be logged instead of failing silently")
        start = base.index("fun startProxy()")
        # The service engine is the sole kernel owner; BaseService no longer branches on
        # FlroneKernel.ffiMode (Dart pushes it via `driver.ready` after a real attach). The
        # boundary that still matters is the job that lets the core ask for the tun.
        ffi_return = base.index("val job = CoroutineScope", start)
        self.assertIn("if (this is VpnService) DataStore.vpnService = this",
                      base[start:ffi_return],
                      "startProxy must register the VpnService before the FFI early return")

    def test_service_start_waits_for_the_vpn_service(self) -> None:
        """`service.start` only posted an intent, so Dart's FFI start raced the service.

        The channel answer must come after the live VpnService exists; otherwise
        the core's openTun runs first and the start dies with
        "configure tun interface: bridge: platform callback failed".
        """
        bridge = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" /
                  "flutter" / "FlronePlatformBridge.kt").read_text(encoding="utf-8")
        actions = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" /
                   "flutter" / "KernelServiceActions.kt").read_text(encoding="utf-8")
        self.assertIn('"service.start" -> result.respond {', bridge,
                      "service.start must answer only after the service is ready")
        self.assertIn("KernelServiceActions.startServiceAndAwaitTun()", bridge,
                      "the bridge must delegate to the shared wait, not answer early")
        self.assertNotIn('"service.start" -> {\n                    if (!DataStore.serviceState.canStop) SagerNet.startService()\n                    result.success(null)\n                }',
                         bridge,
                         "service.start must not answer before the service exists")
        # The wait itself moved into KernelServiceActions (shared by the UI and
        # service-engine bridges); the behaviour it pins is unchanged.
        wait = actions.index("suspend fun startServiceAndAwaitTun(")
        body = actions[wait:actions.index("\n    }", wait)]
        self.assertIn("SagerNet.startService(flags)", body)
        self.assertIn("while (DataStore.vpnService == null)", body)
        self.assertIn("SERVICE_READY_TIMEOUT_MS", body,
                      "the wait needs a timeout so a broken start fails loudly")
        self.assertIn("Key.MODE_VPN", body,
                      "the tun only exists in VPN mode; proxy mode must not wait")


    def test_tun_spec_json_tolerates_a_disabled_http_proxy(self) -> None:
        """GetHTTPProxyServer() dereferences the nil TunPlatformOptions.HTTPProxy.

        Calling the proxy getters unconditionally panicked inside
        throne_TunOptions_toJSON, so the spec reached VpnService empty and every
        start died with "configure tun interface: bridge: platform callback
        failed" (really: JSONException "End of input at character 0").
        """
        runtime = (ROOT / "buildScript" / "core-patch" / "core" / "mobile" /
                   "bridge_runtime.go").read_text(encoding="utf-8")
        self.assertIn("if httpProxy := o.IsHTTPProxyEnabled(); httpProxy {", runtime,
                      "the HTTP proxy getters must stay behind the enabled guard")
        self.assertNotIn('dto["httpProxyServer"] = o.GetHTTPProxyServer()\n\tdto["httpProxyServerPort"]',
                         runtime,
                         "unguarded GetHTTPProxyServer() panics when the option is off")
        # The guarded branch must still report the full spec when it is on.
        for key in ('dto["httpProxyEnabled"] = true', 'dto["httpProxyServer"] = ""',
                    'dto["httpProxyServerPort"] = int32(0)', 'dto["httpProxyBypassDomain"] = []string{}'):
            self.assertIn(key, runtime, f"missing proxy field default: {key}")

    def test_ip_probe_uses_the_live_core(self) -> None:
        # P5: the typed throne_Mobile_startIPTest export (which used to call
        # startIPTestLive) is off the live surface -- tests now run through the
        # action/host-call bus. The live-core implementation itself is retained
        # in bridge_runtime.go, so assert the behaviour there rather than at the
        # pruned export's call site. All the substantive checks below are
        # unchanged: the IP probe must measure the running core, not a new box.
        self.assertIn("func startIPTestLive(", self.runtime,
                      "the live-core IP probe implementation must survive pruning")
        self.assertIn("probe.LiveInstance(probe.TestContext())", self.runtime)
        self.assertIn("prepareTestEnv(current, true, platform, request)", self.runtime)

    def test_url_probe_uses_the_live_core_for_the_running_exit(self) -> None:
        # P5: same as above -- the pruned typed export called startURLTestLive;
        # the live-core URL-probe logic remains in bridge_runtime.go.
        self.assertIn("func startURLTestLive(", self.runtime,
                      "the live-core URL probe implementation must survive pruning")
        self.assertIn("request.TestCurrent", self.runtime)
        self.assertIn("lastInstance.inst", self.runtime)
        self.assertIn("probe.BatchURLTest(testCtx, env.Box, env.Tags, request.URL, "
                      "int(request.MaxConcurrency), false, timeout)", self.runtime,
                      "a proxy probe must issue one request like FlClash, not two timed requests")
        self.assertIn('probe.BatchIPTest(testCtx, env.Box, env.Tags, int(request.MaxConcurrency), '
                      'false, timeout, "")', self.runtime,
                      "the IP probe follows BatchIPTest's provider argument")
        commands = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" / "bridge" /
                    "FlroneCommands.kt").read_text(encoding="utf-8")
        self.assertIn("persistCurrentResult = live", commands)
        # The probe URL is resolved by one helper (configured test_url or the
        # documented fallback), not a literal at the call site (T27).
        self.assertIn("val url = effectiveTestUrl(DataStore.testUrl)", commands,
                      "the URL probe must resolve test_url through effectiveTestUrl")
        spec = (ROOT / "app" / "src" / "main" / "java" / "io" / "nekohasekai" /
                "sagernet" / "bg" / "test" / "TestSpec.kt").read_text(encoding="utf-8")
        self.assertIn('internal const val DEFAULT_TEST_URL = "https://cp.cloudflare.com/"', spec,
                      "the documented probe fallback must stay pinned")
        self.assertIn("configured.trim().ifEmpty { DEFAULT_TEST_URL }", spec,
                      "a blank test_url must fall back to the documented default")
        self.assertIn("maxOf(DataStore.urlTestTimeoutMs, FLCLASH_TEST_TIMEOUT_MS)", commands)

    def test_tun_spec_json_marshals_every_builder_field(self) -> None:
        """VpnService.Builder needs the same fields the old gobind path fed it."""
        runtime = (ROOT / "buildScript" / "core-patch" / "core" / "mobile" /
                   "bridge_runtime.go").read_text(encoding="utf-8")
        start = runtime.index("func throne_TunOptions_toJSON")
        body = runtime[start:runtime.index("var _ = unsafe.Pointer(nil)", start)]
        for field in ("mtu", "autoRoute", "inet4Address", "inet6Address", "inet4RouteAddress",
                      "inet6RouteAddress", "inet4RouteExcludeAddress", "inet6RouteExcludeAddress",
                      "inet4RouteRange", "inet6RouteRange", "includePackage", "excludePackage",
                      "dnsMode", "dnsServerAddress"):
            self.assertIn(f'"{field}"', body, f"tun spec is missing {field}")


    def test_stop_releases_the_cached_tun_descriptor(self) -> None:
        """The kernel caches the fd from throne_start_tun and reuses it.

        Nothing called Core.stopTun(), so a stop left the cached descriptor behind
        and the next start skipped establishing the interface: no tun0 and no VPN
        network while the dashboard still said Running. The one-shot drop is now
        generation-gated (CORE-02): a stale destroy must not drop a newer tun.
        """
        vpn = (ROOT / "app" / "src" / "main" / "java" / "io" / "nekohasekai" /
               "sagernet" / "bg" / "VpnService.kt").read_text(encoding="utf-8")
        # The idempotent releaseTun(expectedGeneration) owns the close + one-shot
        # gated Core.stopTun(); killProcesses and an abrupt onDestroy both carry
        # the generation they captured before the close. The public entry point
        # delegates to releaseTunLocked(), where the descriptor close lives.
        self.assertIn("fun releaseTun(expectedGeneration: Long = tunGeneration)", vpn,
                      "releaseTun must compare against this instance's own tun token, "
                      "not the process-wide generation cursor (T18-2)")
        release = vpn.index("private fun releaseTunLocked(")
        release_body = vpn[release:vpn.index("override suspend fun killProcesses", release)]
        self.assertIn("TunTokenOwner.release(expectedGeneration)", release_body,
                      "releaseTun must gate the cached tun drop by generation")
        self.assertIn("tunGeneration = io.flrone.bridge.NativeCoreOwner.currentGeneration()",
                      vpn,
                      "the instance must capture its tun generation when the fd is armed")
        self.assertIn("TunTokenOwner.publish(tunGeneration)", vpn,
                      "the tun must be claimed by the generation that opened it")
        kill = vpn.index("override suspend fun killProcesses()")
        body = vpn[kill:vpn.index("override fun onBind", kill)]
        self.assertIn("releaseTun()", body,
                      "killProcesses must release the tun descriptor with the instance token")
        destroy = vpn.index("override fun onDestroy()")
        # T7-03 moved the destroy path onto the shared teardown; the blocking core
        # close + tun drop still run on the destroy worker, with the instance's own
        # tun token captured on the main thread (T18-2).
        window = vpn[destroy:vpn.index("super.onDestroy()",
                                       vpn.index("vpnDestroyExecutor.execute", destroy))]
        self.assertIn("teardownAfterDestroy()", window,
                      "a service torn down without killProcesses must use the shared teardown")
        self.assertIn("val tunToken = tunGeneration", window,
                      "onDestroy must capture the instance token before the worker runs")
        self.assertIn("releaseTun(tunToken)", window,
                      "the destroy worker must drop the tun with the captured token")
        self.assertIn("NativeCoreOwner.closeProcess(generation)", window,
                      "the destroy worker must close the core with the captured generation")
        self.assertIn("notification?.destroy()", window,
                      "a system teardown must also release the screen receiver")
        # The publish side must record which generation owns the cached fd.
        self.assertIn("TunTokenOwner.publish(", vpn,
                      "the tun must be claimed by the generation that opened it")


    def test_notification_teardown_guards_late_builds(self) -> None:
        """destroy() must stop a queued show/update and still unregister.

        ServiceNotification's init posts updateActions/show on the main
        dispatcher, and speed updates can be in flight while the service is
        torn down. Without a destroyed check those late builders call
        startForeground/notify after stopForeground and resurrect the
        notification. The unregister must also run even when stopForeground
        throws, or the original receiver leak remains.
        """
        path = (ROOT / "app" / "src" / "main" / "java" / "io" / "nekohasekai" /
                "sagernet" / "bg" / "ServiceNotification.kt")
        notification = path.read_text(encoding="utf-8")
        builder = notification.index("private suspend fun useBuilder")
        builder_body = notification[builder:notification.index("init {", builder)]
        self.assertIn("destroyed.get()", builder_body,
                      "a queued builder must not post after destroy")

        destroy = notification.index("fun destroy()")
        destroy_body = notification[destroy:notification.index("\n    }", destroy)]
        self.assertIn("finally", destroy_body,
                      "unregisterReceiver must run even if stopForeground fails")
        self.assertIn("unregisterReceiver", destroy_body)
        self.assertNotIn("runCatching", destroy_body,
                         "the caller records a real unregister failure")


    def test_set_mode_refreshes_the_pushed_dashboard(self) -> None:
        """The FFI mode switch persisted the mode but never refreshed the UI state.

        FlroneBridge caches dashboard.mode and the bridge re-publishes that cache on
        every change. FlroneKernel.setMode only wrote the store, so the next push
        carried the previous mode, Dart applied it and the chips snapped back: the
        switch looked dead even though the store already held the new value.
        """
        kernel = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" /
                  "bridge" / "FlroneKernel.kt").read_text(encoding="utf-8")
        start = kernel.index("fun setMode(mode: String)")
        body = kernel[start:kernel.index("\n    }", start)]
        self.assertIn("FlroneMode.set(", body, "the mode must reach the store")
        self.assertIn("FlroneBridge.scheduleRefresh(immediate = true)", body,
                      "without a refresh the cached dashboard keeps the old mode")

    def test_dashboard_wire_reads_the_stored_mode(self) -> None:
        """The wire must never echo a cached mode back to Dart.

        Even with the refresh above, a push can race the catalog reload. Reading the
        store makes every emission self-consistent, so the highlight cannot revert.
        """
        bridge = (ROOT / "app" / "src" / "main" / "java" / "io" / "flrone" /
                  "flutter" / "FlronePlatformBridge.kt").read_text(encoding="utf-8")
        start = bridge.index("private fun dashboardWire(")
        body = bridge[start:bridge.index("private fun profilesWire", start)]
        # The wire may read the store inline or hoist it into a local (`val mode =
        # FlroneMode.get().id`) for the route stamp; both are the same rule. What must
        # never appear is the cached dashboard copy.
        self.assertIn("FlroneMode.get().id", body,
                      "dashboardWire must read the stored mode, not dashboard.mode")
        self.assertRegex(body, r'"mode"\s+to\s+(?:mode|FlroneMode\.get\(\)\.id)\b')
        self.assertNotIn('"mode" to dashboard.mode', body)
        self.assertIn("import io.flrone.bridge.FlroneMode", bridge)


class JniCgoBoundaryTests(unittest.TestCase):
    """WS-P2-03 behavioural pins: the JNI shim's error/handle/panic edges.

    Static contract tests like the ones above, but for the C++ shim and the
    async goroutines (CORE-01/08/09/12/13). They run without the NDK and pin
    the code shapes the device behaviour depends on.
    """

    @classmethod
    def setUpClass(cls) -> None:
        cls.core_cpp = (ROOT / "core" / "src" / "main" / "cpp" / "core.cpp").read_text(encoding="utf-8")
        cls.jni_helper = (ROOT / "core" / "src" / "main" / "cpp" / "jni_helper.cpp").read_text(encoding="utf-8")
        cls.jni_header = (ROOT / "core" / "src" / "main" / "cpp" / "jni_helper.h").read_text(encoding="utf-8")
        cls.runtime = (PATCH / "bridge_runtime.go").read_text(encoding="utf-8")
        cls.test_go = (PATCH / "test.go").read_text(encoding="utf-8")
        cls.instance_go = (PATCH / "instance.go").read_text(encoding="utf-8")

    def test_start_failure_keeps_the_error_for_kotlin(self) -> None:
        """CORE-01: a failed Start's reason must survive the instance close.

        The Go error channel is read-once and `throne_Instance_close` clears it
        again at entry, so the shim must buffer the text it consumed to detect
        the failure and nativeLastError must drain that buffer first.
        """
        self.assertIn("static std::string g_start_error", self.core_cpp)
        start = self.core_cpp.index("Java_io_flrone_core_Core_startInstance")
        body = self.core_cpp[start:self.core_cpp.index("throne_Instance_close(instance)", start)]
        self.assertIn("clear_start_error();", body,
                      "each startInstance crossing owns the buffer slot")
        self.assertIn("set_start_error(last)", body,
                      "the failure text must be buffered before the close")
        native = self.core_cpp.index("Java_io_flrone_core_Core_nativeLastError")
        drain = self.core_cpp[native:self.core_cpp.index("JNI_OnLoad", native)]
        self.assertIn("take_start_error()", drain)
        self.assertLess(drain.index("take_start_error()"), drain.index("throne_last_error()"),
                        "the buffered start error must be drained before the live channel")

    def test_exchange_raw_success_never_hands_null_to_gobytes(self) -> None:
        """CORE-13: a failed GetByteArrayElements must not reach C.GoBytes(nil, len>0)."""
        start = self.core_cpp.index("Java_io_flrone_core_Core_exchangeRawSuccess")
        body = self.core_cpp[start:self.core_cpp.index("Java_io_flrone_core_Core_exchangeErrorCode", start)]
        self.assertIn("if (bytes == nullptr)", body)
        self.assertIn("throne_ExchangeContext_errnoCode(handle, ENOMEM)", body,
                      "a failed element fetch must become an errno failure, not a nil memmove")
        self.assertIn("ExceptionClear()", body)

    def test_jni_attach_and_lookup_failures_are_reported(self) -> None:
        """CORE-09: attach/FindClass/GetMethodID failures are errors, not crashes."""
        self.assertIn("bool jni_attach_thread", self.jni_helper,
                      "attach must report success instead of leaking a null env")
        self.assertIn("const bool _jni_attached = jni_attach_thread(&_jni);", self.jni_header)
        for match in re.finditer(r"ATTACH_JNI\(\);", self.core_cpp):
            window = self.core_cpp[match.end():match.end() + 120]
            self.assertIn("if (!_jni_attached)", window,
                          "an ATTACH_JNI call site must check the attach result")
        onload = self.core_cpp[self.core_cpp.index("JNI_OnLoad"):]
        self.assertIn("if (c_tun == nullptr || c_platform == nullptr)", onload,
                      "FindClass failures must fail the load, not crash")
        self.assertIn("m_tun_protect == nullptr", onload,
                      "GetMethodID failures must fail the load, not crash")
        self.assertIn("if (!initialize_jni(vm, env))", onload,
                      "a failed String-helper registration must refuse to load")
        self.assertIn("std::mutex g_platform_mu", self.core_cpp,
                      "setPlatform replacement must not race concurrent platformRequest reads")

    def test_callback_handle_release_counts_released(self) -> None:
        """CORE-12: handleRelease (tun/DNS callbacks) must bump handleReleased."""
        start = self.runtime.index("func handleRelease(")
        body = self.runtime[start:self.runtime.index("//export throne_TunOptions_toJSON", start)]
        self.assertIn("handleReleased++", body,
                      "throne_handle_stats' created/released must not drift")
        self.assertIn("if _, ok := handles[h]; ok {", body,
                      "an unknown handle must not be counted as released")

    def test_async_goroutines_are_fenced(self) -> None:
        """CORE-08: every async goroutine registers the recover fence first.

        Registered first so it runs LAST: OnDone still releases the Dart
        completer and env.Close still runs when the body panics, and a panic in
        the cleanup defers is caught too.
        """
        self.assertIn("func recoverGoroutine(what string)", self.test_go)
        for what in ("url test", "ip test", "speed test", "test reporter"):
            self.assertIn(f'defer recoverGoroutine("{what}")', self.test_go,
                          f"the {what} goroutine lost its panic fence")
        self.assertIn('defer recoverGoroutine("live ip test")', self.runtime)
        self.assertIn('defer recoverGoroutine("live url test")', self.runtime)
        close = self.instance_go.index("func closeBoxWithTimeout")
        body = self.instance_go[close:]
        self.assertIn('fmt.Errorf("box close panicked: %v", r)', body,
                      "a panicking closer must be reported as the close error")
        self.assertIn("close(done)\n\t\t}()", body.replace("\r", ""),
                      "the done channel must be closed in the fence defer")


class P3LifecycleTests(unittest.TestCase):
    """P3 pins for the remaining FFI/lifecycle findings (CORE-11/14/15/19).

    Same static-contract style as JniCgoBoundaryTests: they hold the *shape* the
    device behaviour depends on, so a regeneration or refactor cannot silently
    drop the ownership/degraded/detach semantics again.
    """

    @classmethod
    def setUpClass(cls) -> None:
        cls.calls = (PATCH / "bridge_calls.go").read_text(encoding="utf-8")
        cls.runtime = (PATCH / "bridge_runtime.go").read_text(encoding="utf-8")
        cls.worker = (CORE / "kernel_worker.dart").read_text(encoding="utf-8")
        cls.reads = (CORE / "kernel_ffi_reads.dart").read_text(encoding="utf-8")
        cls.kernel = (CORE / "throne_kernel.dart").read_text(encoding="utf-8")
        cls.ffi = (CORE / "throne_ffi.dart").read_text(encoding="utf-8")

    def test_message_port_detach_uses_the_callers_token(self) -> None:
        """CORE-19: a torn-down engine's detach must not silence its successor."""
        detach = export_body(self.runtime, "throne_detach_message_port")
        self.assertIn("detachMessagePort(int64(port))", detach)
        self.assertIn("func detachMessagePort(port int64) bool", self.runtime)
        self.assertIn("detached := messagePort == port", self.runtime,
                      "a detach must only clear the port it was given")
        # A dead port must not be spammed once per event.
        self.assertIn("warnPortDrop(port)", self.runtime)
        self.assertIn("portDropWarned = false", self.runtime,
                      "attaching resets the drop warning")
        # The Dart engine detaches before closing its ports and ignores late events.
        self.assertIn("throne_detach_message_port(_port.sendPort.nativePort)", self.kernel)
        self.assertIn("if (_disposed) return;", self.kernel)
        self.assertIn("if (_disposed) return;\n    _disposed = true;", self.kernel,
                      "dispose must be idempotent")

    def test_status_snapshot_panic_is_degraded_not_healthy(self) -> None:
        """CORE-14: the panic fence answers a marker the heartbeat cannot count."""
        start = self.runtime.index("func statusSnapshotJSON(")
        body = self.runtime[start:self.runtime.index("\nfunc ", start + 10)]
        self.assertIn("recover()", body)
        self.assertIn('"degraded":1', body,
                      "a panicking status read must be distinguishable from a healthy beat")
        self.assertIn('`{"alive":1,"degraded":1}`', body)
        self.assertNotIn("setErr", body,
                         "the status panic must not poison the typed error channel")
        # Dart: the marker is parsed, then excluded from the heartbeat's beat test.
        # CORE-04 moved the read off the engine isolate, so the policy now takes
        # the beat object's answer; the exclusion lives in `_readBeat`'s inline
        # path and in the off-isolate reader, which both use the helper above.
        self.assertIn("bool statusSnapshotCountersAvailable(Map<String, int> snapshot)", self.ffi)
        self.assertIn("snapshot['degraded']", self.ffi)
        self.assertIn("snapshotReadable: beat.readable", self.worker)
        self.assertIn("statusSnapshotCountersAvailable(snapshot)", self.worker)
        self.assertIn("statusSnapshotCountersAvailable(snapshot)", self.reads,
                      "the off-isolate reader must exclude the degraded marker too")

    def test_update_rule_sets_owns_its_error_slot(self) -> None:
        """CORE-15: the crossing clears a stale error and never leaks its handle."""
        export = export_body(self.calls, "throne_Instance_updateRuleSets")
        self.assertIn("return C.int64_t(updateRuleSetsFor(int64(handle)))", export)
        start = self.runtime.index("func updateRuleSetsFor(")
        body = self.runtime[start:self.runtime.index("\nfunc ", start + 10)]
        self.assertIn("clearErr()", body, "the crossing must clear the previous message")
        self.assertLess(body.index("clearErr()"), body.index("updateRuleSetsCrossing"),
                        "the clear must happen before the crossing reads the channel")
        # The reader side releases a handle it already received before throwing.
        self.assertIn("void _checkErrReleasing(ThroneFFI ffi, int handle)", self.ffi)
        self.assertIn("ffi.throne_handle_release(handle);", self.ffi)
        self.assertIn("_checkErrReleasing(_ffi, r);", self.ffi)
        # Other crossings whose Dart wrapper reads the error channel own it too.
        setup = export_body(self.calls, "throne_Mobile_setup")
        self.assertIn("clearErr()", setup)

    def test_adopt_ownership_is_honoured(self) -> None:
        """CORE-11: ownsHandle decides release, and attachment never re-starts."""
        self.assertIn("_instanceOwned = adoptedHandle == null || ownsHandle", self.worker)
        self.assertIn("_attached = adoptedHandle != null", self.worker)
        self.assertIn("? ThroneInstance(ffi, adoptedHandle)", self.worker,
                      "an owned adoption must use the wrapper that releases")
        self.assertIn(": ThroneInstance.adopted(ffi, adoptedHandle)", self.worker)
        adopt_handle = self.worker[self.worker.index("Future<void> adoptHandle("):]
        self.assertIn("_instanceOwned = ownsHandle;", adopt_handle,
                      "adoptHandle must honour the ownership it is given")
        self.assertIn("if (_attached) {", self.worker,
                      "an attached (already-started) box must never be started again")
        self.assertNotIn("bool get _adopted", self.worker,
                         "the dead ownsHandle-era getter must stay gone")


if __name__ == "__main__":
    unittest.main(verbosity=2)
