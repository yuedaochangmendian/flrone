package io.flrone.bridge

import io.flrone.core.Core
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

    fun setDoze(enabled: Boolean) {
        dozeWanted = enabled
        // With no core yet, remember only: applyDozeAfterStart replays it on
        // the start thread, so Application.onCreate never dlopen()s on main.
        if (!NativeCoreOwner.hasProcessCore()) return
        dispatch("setDoze", JSONObject().put("enabled", enabled))
    }

    /** Re-apply a doze hint that arrived before the native core existed. */
    fun applyDozeAfterStart() {
        val wanted = dozeWanted ?: return
        dispatch("setDoze", JSONObject().put("enabled", wanted))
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
        Thread({
            // Load inside the worker: a main-thread callback (doze broadcast,
            // trim) must not pay the first dlopen.
            if (!coreLoaded) return@Thread
            runCatching { Core.runAction(action) }
        }, "flrone-$method").start()
    }
}
