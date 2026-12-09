package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.bg.CoreRuntime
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

    /** Clears doze state and the test seam between JVM tests. */
    internal fun resetForTesting() {
        dozeWanted = null
        dispatchSink = null
    }
}
