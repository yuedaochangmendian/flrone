package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.bg.CoreRuntime
import io.nekohasekai.sagernet.ktx.Logs
import org.json.JSONObject

/**
 * The small set of process-wide Go actions the Kotlin side drives directly.
 *
 * The service engine used to be the only action-bus host; it is gone from the
 * runtime. These actions must still work while the UI engine is absent (device
 * doze, memory trim) or before it attaches, so they cross the same JNI
 * `Core.runAction` entry the route writers use. Each call is off-main: the
 * Go handlers can block, and a broadcast/handler callback must not park the
 * platform thread.
 */
object KernelActions {

    /**
     * Whether the JNI pair is loadable in this process. On a JVM test it is
     * absent; touching [Core] there would poison its class initialization and
     * break later `Core.lastError()` contracts even though the failed call was
     * caught. The check itself does not initialize [Core].
     */
    private val coreLoaded: Boolean by lazy {
        runCatching {
            System.loadLibrary("throne")
            System.loadLibrary("core")
            true
        }.getOrDefault(false)
    }

    /** The last desired doze state; replayed once a core has actually started. */
    @Volatile
    private var dozeWanted: Boolean? = null

    /**
     * Whether the core is asked to be device-paused. The notification reads it to
     * stop claiming a special foreground-service type while the box is suspended,
     * as Bettbox does (`useSpecialType = !isSuspended`).
     */
    val isDozeSuspended: Boolean get() = dozeWanted == true

    /**
     * When the running core started, on [resetClock]. Recorded at the post-start
     * seam so a network change that predates the tunnel is not answered. Zero until
     * a core has started in this process.
     */
    @Volatile
    private var coreStartedAt: Long = 0L

    /** When the last network-change reset was dispatched, same clock. */
    @Volatile
    private var lastNetworkResetAt: Long = 0L

    /**
     * Whether the last callback the default-network listener delivered was a loss.
     * A handoff is a loss followed by an arrival, and the arrival must not read as
     * the listener's first answer. See [ConnectionResetPolicy].
     */
    @Volatile
    private var lastNetworkWasLoss: Boolean = false

    /**
     * The clock all three stamps share. `System.nanoTime` rather than
     * `SystemClock.elapsedRealtime`: the guard only needs one monotonic source used
     * by every stamp, and nanoTime is available to a JVM unit test, where the
     * Android clock is not mocked and throws. It excludes deep sleep, which does
     * not matter here because no stamp is compared against an outside clock.
     */
    @Volatile
    internal var resetClock: () -> Long = { System.nanoTime() }

    /**
     * Test seam: when set, [dispatch] delivers the action JSON here instead of
     * spawning a worker thread, so JVM tests can observe doze dispatches
     * without loading libcore.
     */
    @Volatile
    internal var dispatchSink: ((action: String) -> Unit)? = null

    fun setDoze(enabled: Boolean) {
        dozeWanted = enabled
        // hasProcessCore() is a @Volatile snapshot read (KB-01/CORE-03): this
        // path runs on the main thread from a doze broadcast and must never
        // wait on a lifecycle writer or JNI. With no core yet, remember only:
        // applyDozeAfterStart replays it on the start thread, so
        // Application.onCreate never dlopen()s on main.
        if (!NativeCoreOwner.hasProcessCore()) return
        dispatch("setDoze", JSONObject().put("enabled", enabled))
    }

    /** Re-apply a doze hint that arrived before the native core existed. */
    fun applyDozeAfterStart() {
        // The start seam, whether or not a doze hint is pending: the timing guard
        // needs the stamp even when nothing is replayed.
        coreStartedAt = resetClock()
        val wanted = dozeWanted ?: return
        dispatch("setDoze", JSONObject().put("enabled", wanted))
    }

    /**
     * Closes every tracked connection and resets the network stack, the same pair
     * the connections page's "close all" runs. The core belongs to the Dart
     * driver, so a host surface (the notification action, a wake or network
     * broadcast) reaches it through this bus rather than a host-side box.
     *
     * Fire-and-forget like the other hints: the caller is a broadcast on the main
     * thread and must not wait on JNI. With no process core there is nothing to
     * reset, so the request is dropped rather than queued — a reset only means
     * something for the instance running now.
     */
    fun resetConnections() {
        if (!NativeCoreOwner.hasProcessCore()) return
        dispatch("connectionsCloseAll", JSONObject())
    }

    /**
     * The wake path's reset: the doze hint and the reset reach the core as ONE
     * action, in that order, on one thread.
     *
     * The host used to send them as two independent dispatches, each on a thread
     * of its own, so nothing said which reached Go first. It matters: every group
     * outbound's `InterfaceUpdated` returns early while the core is device-paused
     * (`protocol/group/{urltest,loadbalance,smart}.go`), so a reset that overtook
     * its wake closed the connections and then refreshed nothing — the tunnel came
     * back up with the stale interface and resolver state the reset was meant to
     * clear. Go's own resume (`applyDozeResume`) wakes before it resets for that
     * reason; this is the host's half of the same rule.
     *
     * Returns whether anything was dispatched.
     */
    fun wakeAndResetConnections(enabled: Boolean): Boolean {
        dozeWanted = false
        if (!NativeCoreOwner.hasProcessCore()) {
            Logs.i("wake: no core to wake; reset skipped")
            return false
        }
        Logs.i("wake: doze off, reset=${if (enabled) "on" else "off"}")
        dispatchWake(enabled)
        return true
    }

    /**
     * The network-change path, under the timing guard. Returns whether a reset was
     * dispatched, so a caller can log the decision. [changedAt] is when the listener
     * saw the transition, on the same monotonic clock as the two stamps here.
     *
     * A loss (`next == null`) is remembered rather than answered: the arrival that
     * follows it is the handoff's real transition, and it would otherwise look like
     * the listener's first answer. See [ConnectionResetPolicy].
     */
    fun resetConnectionsForNetworkChange(
        enabled: Boolean,
        previous: Any?,
        next: Any?,
        changedAt: Long,
    ): Boolean {
        val afterLoss = next == null || lastNetworkWasLoss
        lastNetworkWasLoss = next == null
        if (!NativeCoreOwner.hasProcessCore()) {
            Logs.d("network: no core; $previous -> $next")
            return false
        }
        if (
            !ConnectionResetPolicy.shouldResetOnNetworkChange(
                enabled,
                previous,
                next,
                changedAt,
                coreStartedAt,
                lastNetworkResetAt,
                afterLoss,
            )
        ) {
            // The decision is logged: this path is where a reset silently goes
            // missing, and the stamps are the only way to tell which rule refused it.
            Logs.d(
                "network: no reset for $previous -> $next " +
                    "(enabled=$enabled afterLoss=$afterLoss " +
                    "changedAt=$changedAt startedAt=$coreStartedAt lastResetAt=$lastNetworkResetAt)",
            )
            return false
        }
        lastNetworkResetAt = changedAt
        Logs.i("network: reset for $previous -> $next")
        dispatch("connectionsCloseAll", JSONObject())
        return true
    }

    fun forceGc(full: Boolean) {
        dispatch("forceGC", JSONObject().put("full", full))
    }

    private fun dispatch(method: String, data: JSONObject) {
        val action = JSONObject()
            .put("id", "host-$method")
            .put("method", method)
            .put("data", data)
            .toString()
        dispatchSink?.let { sink ->
            sink(action)
            return
        }
        Thread({
            // CORE-07/T7-12: the platform registration and the Go setup arrive on
            // CoreRuntime's cold-start worker; a doze/trim hint can fire before it
            // finishes. Wait (bounded) before the first crossing.
            CoreRuntime.awaitReady()
            // Load inside the worker: a main-thread callback (doze broadcast,
            // trim) must not pay the first dlopen.
            if (!coreLoaded) return@Thread
            runCatching { Core.runAction(action) }
        }, "flrone-$method").start()
    }

    /**
     * The wake pair on one thread, in order: the doze hint first, then the reset
     * if the setting asks for it. Both cross on the same worker so the reset can
     * never reach a core that is still device-paused — see
     * [wakeAndResetConnections].
     */
    private fun dispatchWake(reset: Boolean) {
        val doze = actionJSON("setDoze", JSONObject().put("enabled", false))
        val close = if (reset) actionJSON("connectionsCloseAll", JSONObject()) else null
        dispatchSink?.let { sink ->
            sink(doze)
            close?.let(sink)
            return
        }
        Thread({
            CoreRuntime.awaitReady()
            if (!coreLoaded) return@Thread
            runCatching { Core.runAction(doze) }
            if (close != null) runCatching { Core.runAction(close) }
        }, "flrone-wake").start()
    }

    private fun actionJSON(method: String, data: JSONObject): String = JSONObject()
        .put("id", "host-$method")
        .put("method", method)
        .put("data", data)
        .toString()

    /** Clears doze state and the test seam between JVM tests. */
    internal fun resetForTesting() {
        dozeWanted = null
        dispatchSink = null
        coreStartedAt = 0L
        lastNetworkResetAt = 0L
        lastNetworkWasLoss = false
    }
}
