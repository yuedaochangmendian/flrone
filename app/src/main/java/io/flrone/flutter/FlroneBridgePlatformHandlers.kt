package io.flrone.flutter

import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.bridge.AppliedConfigStore
import io.flrone.bridge.ChinaApps
import io.flrone.bridge.FlroneApps
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneCommands
import io.flrone.bridge.FlroneMemory
import io.flrone.bridge.FlroneLogcat
import io.flrone.bridge.FlroneLogs
import io.flrone.bridge.FlroneProfileDuty
import io.flrone.bridge.LogCapture
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.bg.CoreForeground
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsRegistry
import io.nekohasekai.sagernet.utils.CrashStore
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/**
 * The platform/live-view half of the `io.flrone/box` channel: per-app data,
 * LAN/egress probes, logs/crashes diagnostics, updates and Android system
 * screens. Every handler is a thin extension on [FlronePlatformBridge] so the
 * dispatch table stays in one place while the bodies live by domain.
 */

internal fun FlronePlatformBridge.handlePermissionsCamera(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        (activity as? FlroneActivity)?.ensureCameraPermission() ?: false
    }
}

internal fun FlronePlatformBridge.handleScanQr(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        (activity as? FlroneActivity)?.scanQrCode()
    }
}

internal fun FlronePlatformBridge.handleUrlOpen(call: MethodCall, result: MethodChannel.Result) {
    val url = call.argument<String>("url").orEmpty()
    FlroneCommands.openUrl(url)
    result.success(null)
}

internal fun FlronePlatformBridge.setLogsVisible(visible: Boolean) {
    // Capture is opt-in: with openLogs off the core writes nothing, so there
    // is no tail to poll. The UI gates the subscription too; this is the
    // host-side belt for a caller that asks anyway.
    if (!visible || !LogCapture.enabled) {
        FlroneLogs.stop()
        return
    }
    // wire() now runs inside FlroneLogs on a background dispatcher; emit posts to UI.
    FlroneLogs.start(scope) { emitBulk("logs", it) }
}

internal fun FlronePlatformBridge.handleLogsClear(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        val batch = withContext(Dispatchers.IO) {
            FlroneLogs.clear()
            FlroneLogs.Batch(reset = true, defaultLogLevel = FlroneLogs.level())
        }
        emitBulk("logs", FlroneLogs.wire(batch))
        null
    }
}

internal fun FlronePlatformBridge.handleCrashesList(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        withContext(Dispatchers.IO) {
            // Prune on read too: records older than the window otherwise
            // survive until the next crash happens to fire.
            CrashStore.prune()
            CrashStore.list().map { file ->
                mapOf("name" to file.name, "size" to file.length(), "time" to file.lastModified())
            }
        }
    }
}

internal fun FlronePlatformBridge.handleCrashesRead(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        val name = crashRecordName(call.argument<String>("name"))
        withContext(Dispatchers.IO) { mapOf("name" to name, "content" to CrashStore.read(name)) }
    }
}

internal fun FlronePlatformBridge.handleDiagnosticsFacts(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        mapOf(
            "versionCode" to BuildConfig.VERSION_CODE,
            "flavor" to BuildConfig.FLAVOR,
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "sdk" to Build.VERSION.SDK_INT,
            "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
            // What the last accepted start was built from, and what the inputs
            // stamp as now: a mismatch means a change is waiting to be applied.
            "appliedFingerprint" to AppliedConfigStore.appliedFingerprint(),
            "configFingerprint" to AppliedConfigStore.fingerprint(),
        )
    }
}

internal fun FlronePlatformBridge.handleLogcatVisible(call: MethodCall, result: MethodChannel.Result) {
    // Capture is opt-in (openLogs): with it off no reader process is spawned at
    // all. The UI gates the subscription too; this is the host-side belt for a
    // caller that asks anyway.
    if (call.argument<Boolean>("visible") == true && LogCapture.enabled) {
        // The level arrives with the subscription and becomes logcat's filter
        // spec, so the ring records at the floor the screen shows.
        // wire() maps up to 1500 entries: build it on the ordered log worker
        // (off Main), then emit posts to UI. The single-thread dispatcher keeps
        // batch order and reset/firstId semantics identical.
        FlroneLogcat.start(scope, call.argument<String>("level")) { batch ->
            scope.launch(logWireDispatcher) { emitBulk("logcat", FlroneLogcat.wire(batch)) }
        }
    } else {
        FlroneLogcat.stop()
    }
    result.success(null)
}

internal fun FlronePlatformBridge.handleLogcatClear(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        withContext(Dispatchers.IO) { FlroneLogcat.clear() }
        null
    }
}

internal fun FlronePlatformBridge.handleDashboardMemoryVisible(call: MethodCall, result: MethodChannel.Result) {
    setMemoryVisible(
        call.argument<Boolean>("visible")
            ?: invalidArgument("dashboard.memory.visible requires visible"),
    )
    result.success(null)
}

private fun FlronePlatformBridge.setMemoryVisible(visible: Boolean) {
    memoryJob?.cancel()
    memoryJob = null
    if (!visible) return
    memoryJob = scope.launch {
        while (isActive) {
            // memoryWire() only calls Debug.getMemoryInfo and Runtime (no HTTP
            // any more), but a 2 s sample still belongs off the main looper.
            emit("memory", withContext(Dispatchers.IO) { memoryWire() })
            delay(2000)
        }
    }
}

internal fun FlronePlatformBridge.handleDashboardReleaseMemory(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        // ART + decoded-image trim only. Run the complete trim on IO (it notifies the
        // UI to drop decoded images, then ART gc/trimHeap) and answer true only when it
        // actually ran. The Go heap is NOT collected here: the memory page pairs this
        // with the core's `forceGc(full=true)` so it can measure freed Go bytes; a
        // caller invoking this alone must not report a whole-process release.
        withContext(Dispatchers.IO) { FlroneMemory.release() }
        true
    }
}

internal fun FlronePlatformBridge.handleRevisionTicket(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        @Suppress("UNCHECKED_CAST")
        val payload = call.argument<Map<String, Any?>>("payload").orEmpty()
        FlroneProfileDuty.invoke("revision.ticket", payload)
    }
}

internal fun FlronePlatformBridge.handleRevisionHolds(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        @Suppress("UNCHECKED_CAST")
        val payload = call.argument<Map<String, Any?>>("payload").orEmpty()
        FlroneProfileDuty.invoke("revision.holds", payload)
    }
}

internal fun FlronePlatformBridge.handleSubscriptionForeground(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        // KB-14: an absent `active` used to read as false and release the
        // foreground hold, which can get the subscription queue killed.
        val active = call.argument<Boolean>("active")
            ?: invalidArgument("subscription.foreground requires active")
        if (active) {
            CoreForeground.acquire("subscriptions")
        } else {
            CoreForeground.release("subscriptions")
        }
        null
    }
}

internal fun FlronePlatformBridge.handleDashboardEgress(call: MethodCall, result: MethodChannel.Result) {
    result.respond { egressWire(force = call.argument<Boolean>("force") == true) }
}

internal fun FlronePlatformBridge.handleDashboardLanRefresh(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo { lanWire() }
}

internal fun FlronePlatformBridge.handleDashboardLanSet(call: MethodCall, result: MethodChannel.Result) {
    // KB-14: an absent `enabled` used to read as false and silently turn LAN
    // access OFF (writing the loopback inbound address and reloading the running
    // service). Dart always sends it.
    val enabled = call.argument<Boolean>("enabled")
        ?: invalidArgument("dashboard.lan.set requires enabled")
    val port = call.argument<Int>("port")
    // The form's optimistic-lock value, as transport invariant 4 promises;
    // without it a stale form silently overwrote a newer change.
    val revision = call.argument<String>("revision")
    result.respond { lanSet(enabled, port, revision) }
}

private suspend fun FlronePlatformBridge.lanSet(
    enabled: Boolean,
    port: Int?,
    revision: String?,
): Map<String, Any?> = withContext(Dispatchers.IO) {
    if (lanBusy) error("Already switching the LAN listener")
    lanBusy = true
    try {
        // The form's revision guard: a save over a change it never saw is
        // refused instead of overwriting it. An empty revision is an older
        // UI and keeps last-write-wins.
        val current = io.flrone.bridge.LanRevision.current(
            DataStore.inboundSocksPort, DataStore.inboundAddress
        )
        if (!io.flrone.bridge.LanRevision.matches(revision, current)) {
            error("The LAN listener changed since this form was opened; reload and try again")
        }
        if (port != null) DataStore.inboundSocksPort = port
        // One "on" value for the whole app: SettingsRegistry.LAN_ADDRESS ("::"),
        // the same literal the settings schema writes and the consumers
        // (FlroneEgress, Nets) special-case. Writing "0.0.0.0"
        // here made every `if (it == "::")` check miss and left the LAN
        // listener bound to an address the rest of the code did not expect.
        val address = if (enabled) SettingsRegistry.LAN_ADDRESS else SettingsRegistry.LOOPBACK_ADDRESS
        if (address != DataStore.inboundAddress) {
            DataStore.inboundAddress = address
            if (DataStore.serviceState.canStop) SagerNet.reloadService()
        }
        lanWire().also { emit("lan", it) }
    } finally {
        lanBusy = false
    }
}

internal fun FlronePlatformBridge.handleAppsList(call: MethodCall, result: MethodChannel.Result) {
    val refresh = call.argument<Boolean>("refresh") == true
    val system = call.argument<Boolean>("system") == true
    val nonInternet = call.argument<Boolean>("nonInternet") == true
    // Package-manager scans belong off the main thread (the channel thread is it).
    result.respond {
        withContext(Dispatchers.IO) { FlroneApps.list(refresh, system, nonInternet) }
            .map(FlroneApps.App::wire)
    }
}

internal fun FlronePlatformBridge.handleAppsIcon(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        withContext(Dispatchers.IO) { FlroneApps.icon(call.argument<String>("package").orEmpty()) }
    }
}

internal fun FlronePlatformBridge.handleAppsProcess(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        FlroneApps.process(call.argument<String>("path").orEmpty())
    }
}

internal fun FlronePlatformBridge.handleAppsChina(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        withContext(Dispatchers.IO) { ChinaApps.packages() }
    }
}

internal fun FlronePlatformBridge.handleUpdatesCheck(call: MethodCall, result: MethodChannel.Result) {
    result.respond { updatesWire() }
}

internal fun FlronePlatformBridge.handleUpdatesInstall(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo { updatesInstall(call.argument<String>("path")) }
}

internal fun FlronePlatformBridge.handleBatteryOpen(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        openBatterySettings(activity)
        settingsWire()
    }
}

internal fun FlronePlatformBridge.handleSystemAutostart(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        openAutostartSettings(activity)
        settingsWire()
    }
}

internal fun FlronePlatformBridge.handleSystemProxySet(call: MethodCall, result: MethodChannel.Result) {
    // Upstream's switch: the VPN service writes its mixed inbound into the system
    // settings, which API 29 allows and the proxy-only mode cannot do at all.
    // KB-14: an absent `enabled` used to read as false and disable the system
    // HTTP proxy silently.
    val enabled = call.argument<Boolean>("enabled")
        ?: invalidArgument("systemProxy.set requires enabled")
    if (!systemProxyAvailable()) {
        result.error("unsupported", "The system HTTP proxy needs VPN mode and Android 10 or newer", null)
    } else {
        // DataStore is a Room row: the write and the read-back are both queries.
        result.respondIo {
            DataStore.appendHttpProxy = enabled
            if (DataStore.serviceState.canStop) {
                SagerNet.reloadService()
                FlroneBridge.routeMoved()
            }
            mapOf("available" to true, "enabled" to DataStore.appendHttpProxy)
        }
    }
}
