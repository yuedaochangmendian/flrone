package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.ktx.Logs
import java.io.File

/**
 * The native cold-start executor.
 *
 * It uses only the JNI window on the Go kernel ([Core.startInstance] and its
 * handle helpers): no FlutterEngine, no UI, no service-engine involvement. The
 * caller is responsible for having the Android VpnService live and
 * [FlroneCorePlatform] registered before calling [start]; this class neither
 * knows nor starts an engine.
 *
 * Instances are single-use owners of one core handle. [start] is idempotent:
 * a successful start returns [StartResult.Started] for that call and
 * [StartResult.AlreadyRunning] on later calls; a failure does not leave a
 * handle behind. [close] is idempotent and releases the handle exactly once.
 * All crossings are wrapped so no exception escapes into a service boundary;
 * [StartResult.Failed] carries the typed `Core.lastError()` text (empty when
 * the kernel had nothing to report) and the caller never sees a raw JNI throw.
 *
 * [adapter] is injected so JVM tests never load libcore. Production uses
 * [CoreAdapter.Native], a thin delegate whose methods are the only references
 * to `Core` in this file.
 */
internal class FlroneColdStart(
    private val store: FlroneStartSnapshotStore,
    private val adapter: CoreAdapter = CoreAdapter.Native,
) {
    /** The methods of [Core] this owner needs, kept narrow for tests. */
    interface CoreAdapter {
        fun startInstance(coreConfig: String): Long
        fun closeInstance(handle: Long)
        fun instanceAlive(handle: Long): Boolean
        fun instanceStatus(handle: Long): String
        fun lastError(): String

        object Native : CoreAdapter {
            override fun startInstance(coreConfig: String): Long = Core.startInstance(coreConfig)
            override fun closeInstance(handle: Long) = Core.closeInstance(handle)
            override fun instanceAlive(handle: Long): Boolean = Core.instanceAlive(handle)
            override fun instanceStatus(handle: Long): String = Core.instanceStatus(handle)
            override fun lastError(): String = Core.lastError()
        }
    }

    sealed class StartResult {
        data class Started(val handle: Long) : StartResult()
        object AlreadyRunning : StartResult()
        data class Failed(val reason: Reason, val detail: String) : StartResult()

        enum class Reason {
            /** No snapshot, corrupt file, empty config, or schema mismatch. */
            NoSnapshot,
            /** The caller's current configuration identity does not match the record. */
            Stale,
            /** A native crossing threw (e.g. the library is unavailable). */
            KernelError,
            /** startInstance returned zero: detail is Core.lastError(). */
            StartFailed,
        }
    }

    @Volatile
    private var handle: Long = 0L

    /** The single owner lock: start and close cannot race over the handle. */
    private val lock = Any()

    val isAlive: Boolean
        get() = synchronized(lock) {
            handle != 0L && runCatching { adapter.instanceAlive(handle) }.getOrDefault(false)
        }

    /** Aggregate status JSON, empty when no handle is owned or the probe fails. */
    fun status(): String = synchronized(lock) {
        if (handle == 0L) "" else runCatching { adapter.instanceStatus(handle) }.getOrDefault("")
    }

    /** The owned handle, or 0 when not started. For diagnostics only. */
    fun currentHandle(): Long = synchronized(lock) { handle }

    /**
     * Reads the snapshot and starts the kernel when [identity] still matches.
     * Never throws. A failed start leaves no handle for the caller to clean up.
     *
     * The detail of a [StartResult.Failed] is diagnostic text only; the config
     * itself is never logged and never included in a failure result.
     */
    fun start(identity: String): StartResult = synchronized(lock) {
        if (handle != 0L) return@synchronized StartResult.AlreadyRunning
        val snapshot = runCatching { store.read() }.getOrNull()
            ?: return@synchronized StartResult.Failed(StartResult.Reason.NoSnapshot, "")
        if (snapshot.identity != identity) {
            return@synchronized StartResult.Failed(StartResult.Reason.Stale, "")
        }
        val started = try {
            adapter.startInstance(snapshot.coreConfig)
        } catch (t: Throwable) {
            // The exception message may quote config values; log only its type.
            Logs.w("coldStart: startInstance failed: ${t.javaClass.simpleName}")
            return@synchronized StartResult.Failed(
                StartResult.Reason.KernelError,
                runCatching { adapter.lastError() }.getOrDefault(""),
            )
        }
        if (started == 0L) {
            val detail = runCatching { adapter.lastError() }.getOrDefault("")
            // lastError can echo config fragments; keep it in the typed result
            // for the UI, not in the process log.
            Logs.w("coldStart: startInstance rejected the snapshot")
            // No handle was returned; nothing to release.
            return@synchronized StartResult.Failed(StartResult.Reason.StartFailed, detail)
        }
        handle = started
        StartResult.Started(started)
    }

    /** Releases the owned handle once. Idempotent and non-throwing. */
    fun close() {
        synchronized(lock) {
            if (handle == 0L) return
            val owned = handle
            handle = 0L
            runCatching { adapter.closeInstance(owned) }
                .onFailure { Logs.w("coldStart: closeInstance failed: ${it.javaClass.simpleName}") }
        }
    }
}

/**
 * The seam later integration calls after a VpnService exists and
 * [FlroneCorePlatform] is registered.
 *
 * This branch deliberately does not install a production implementation:
 * replacing `ServiceEngineManager` belongs to the wiring agent. The seam
 * exists so that agent has one documented call with a typed, non-throwing
 * result and so JVM tests can pin the "no owner, no start" contract.
 *
 * Integration contract for the later wiring agent (no wiring in this branch):
 *  1. after `DataStore.vpnService` is set AND `Core.setPlatform(FlroneCorePlatform)`
 *     has run (both today in SagerNet/BaseService), obtain a [FlroneColdStart]
 *     over [coldStartStore] with the production [CoreAdapter.Native];
 *  2. call [FlroneColdStart.start] with the identity of the current Dart selection
 *     and route state, off the main thread;
 *  3. on [StartResult.Started], the returned handle belongs to the caller (the
 *     gate should own it until the service stops, then call [FlroneColdStart.close]);
 *     on [StartResult.Failed], leave the existing ServiceEngineManager path in
 *     charge — never fall through to a second start of the same snapshot.
 *
 * [identity] is the canonical configuration identity produced by the caller
 * from the current Dart-owned selection and route state. Kotlin does not
 * invent it from its own settings: a wrong identity is a hard miss, never a
 * best-effort guess.
 */
internal interface FlroneColdStartGate {
    fun start(identity: String): FlroneColdStart.StartResult

    /** No-op owner, for code paths that have not adopted the native path yet. */
    object Disabled : FlroneColdStartGate {
        override fun start(identity: String): FlroneColdStart.StartResult =
            FlroneColdStart.StartResult.Failed(FlroneColdStart.StartResult.Reason.NoSnapshot, "")
    }
}

/** Convenience constructor for the production filesDir location. */
internal fun coldStartStore(filesDir: File) = FlroneStartSnapshotStore(filesDir)
