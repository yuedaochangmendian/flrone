package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.ktx.Logs
import java.io.File

/**
 * Process-scoped owner of one natively started core instance.
 *
 * This object deliberately has no Activity, FlutterEngine or Service reference:
 * the handle it owns survives the UI engine being destroyed, and only an
 * explicit [close] (the service stop seam) or process death releases it. A
 * later UI engine asks for the same handle through [status]/[nativeHandle] and
 * adopts it through the Dart FFI wrappers; closing the UI never closes the core.
 *
 * [start] takes an already-built `coreConfig` plus the caller's canonical
 * [identity] instead of reading a snapshot itself. The config is an opaque,
 * secret-bearing string: it is never logged, never included in an error, and
 * never copied into a reply. The snapshot store is refreshed only after a
 * successful start so a cold start can reproduce the same config later
 * (W2's [FlroneStartSnapshot] contract, unchanged).
 *
 * Everything is guarded by one lock, so start/close are idempotent and cannot
 * race. A second start while one is running is rejected; no exception crosses a
 * service boundary — every failure is a typed [StartResult.Failed].
 *
 * [adapter] is injected like the CoreAdapter used by the JVM contract tests so
 * tests never load libcore. Production uses [CoreAdapter.Native], the only
 * reference to [Core] in this file.
 */
internal class NativeCoreOwner private constructor(
    private val store: FlroneStartSnapshotStore,
    private val adapter: CoreAdapter = CoreAdapter.Native,
    private val clock: () -> Long = { System.currentTimeMillis() },
) {
    /** The narrow set of [Core] crossings this owner needs. */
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
        /** [snapshotStored] is false when the core is running but the warm-start record could not be written. */
        data class Started(val handle: Long, val snapshotStored: Boolean = true) : StartResult()
        /** A start is already owned by this process; [handle] is the existing handle. */
        data class AlreadyRunning(val handle: Long) : StartResult()
        data class Failed(val reason: Reason, val detail: String) : StartResult()

        enum class Reason {
            /** Empty config or identity: nothing safe to start or record. */
            InvalidArgument,
            /** A native crossing threw (library absent, JNI error). */
            KernelError,
            /** startInstance returned zero; [Failed.detail] is Core.lastError(). */
            StartFailed,
            /** The start succeeded but the snapshot could not be stored. */
            SnapshotWriteFailed,
        }
    }

    /** Immutable facts a caller may safely log or send over a channel. */
    data class Status(
        val handle: Long,
        val alive: Boolean,
        val running: Boolean,
        /** Aggregate kernel JSON, or empty when no core is owned / the read failed. */
        val snapshot: String,
    )

    /** Typed handle read; zero means no core is currently owned. */
    data class HandleResult(val handle: Long, val ok: Boolean)

    /** Typed close read; [closed] is true when this call released the handle. */
    data class CloseResult(val closed: Boolean)

    private val lock = Any()
    private var handle: Long = 0L
    private var snapshot: FlroneStartSnapshot? = null

    /**
     * Whether the UI engine has chosen native kernel ownership. Set through
     * `core.uiMode` before it starts/attaches a core; the service side reads it
     * to suppress its own engine. Process-scoped, like the handle: a service
     * started from a tile/boot with no UI still honours the last flag the UI set.
     *
     * A separate flag from [isRunning] on purpose: the UI may declare the mode
     * before it has built a config, and a service-owned engine already running
     * must stay untouched until the UI adopts or stops it.
     */
    @Volatile
    var uiKernelActive: Boolean = false

    /** The process singleton. One core per process until an explicit stop. */
    companion object {
        @Volatile
        private var instance: NativeCoreOwner? = null

        /**
         * Returns the process owner, creating it once. The store is rooted at
         * the application's `filesDir`; the adapter is the native one. Tests use
         * [forTesting] instead, which never touches the singleton.
         */
        fun process(filesDir: File): NativeCoreOwner =
            instance ?: synchronized(this) {
                instance ?: NativeCoreOwner(FlroneStartSnapshotStore(filesDir)).also { instance = it }
            }

        /** Installs an isolated owner for JVM tests; null clears the singleton. */
        fun forTesting(
            store: FlroneStartSnapshotStore,
            adapter: CoreAdapter,
            clock: () -> Long = { 0L },
        ): NativeCoreOwner = synchronized(this) {
            NativeCoreOwner(store, adapter, clock).also { instance = it }
        }

        internal fun clearForTesting() = synchronized(this) { instance = null }

        /**
         * Whether the UI has chosen native kernel ownership. Reads the process
         * singleton when one exists, so a service-side caller with no owner
         * reference can consult the flag without creating one. False when no
         * owner is installed (no UI has asked for the native channel yet).
         */
        fun isUiKernelActive(): Boolean = instance?.uiKernelActive == true

        /**
         * Whether the process currently owns a native core, independent of the
         * UI-mode flag. A UI engine that has been destroyed no longer holds the
         * mode flag, but its native core can still be running behind the
         * foreground service: the service engine must stay suppressed then.
         */
        fun hasProcessCore(): Boolean = instance?.isRunning == true

        /**
         * Called when the UI engine is torn down. With no native core left the
         * process can safely fall back to the service engine; a core that is
         * still running keeps native ownership so nothing creates a second one.
         */
        fun onUiEngineDetached() {
            instance?.let { owner ->
                if (!owner.isRunning) owner.uiKernelActive = false
            }
        }

        /**
         * Service stop seam: closes the process owner if one was installed,
         * without creating one just to close it. Idempotent and never throws;
         * callers hop off the main thread themselves when the native close
         * can block. A plain UI engine destroy must not call this.
         */
        fun closeProcess(): CloseResult = instance?.close() ?: CloseResult(false)
    }

    /** The owned handle, or 0 when nothing is running. Diagnostics only. */
    val nativeHandle: Long get() = synchronized(lock) { handle }

    /**
     * Whether a core is owned and its instance reports alive. Never throws.
     * Process scope: this does not consult any engine's lifecycle.
     */
    val isAlive: Boolean
        get() = synchronized(lock) {
            val owned = handle
            owned != 0L && runCatching { adapter.instanceAlive(owned) }.getOrDefault(false)
        }

    val isRunning: Boolean get() = synchronized(lock) { handle != 0L }

    /** True when this process owns a native core handle, regardless of mode. */
    val hasNativeCore: Boolean get() = isRunning

    /** The stored identity, or empty when nothing has been started. */
    val currentIdentity: String get() = synchronized(lock) { snapshot?.identity.orEmpty() }

    /**
     * Starts one kernel from an already-built config. [coreConfig] is an opaque
     * string produced by Go's configBuild; [identity] is the caller's canonical
     * description of the inputs. A successful start refreshes the W2 snapshot.
     *
     * No config or error text is logged; a kernel exception is reduced to its
     * class name in the log, while [StartResult.Failed.detail] carries only the
     * native error channel's text for the UI.
     */
    fun start(coreConfig: String, identity: String): StartResult = synchronized(lock) {
        if (handle != 0L) return@synchronized StartResult.AlreadyRunning(handle)
        if (coreConfig.isEmpty() || identity.isEmpty()) {
            return@synchronized StartResult.Failed(StartResult.Reason.InvalidArgument, "")
        }
        val started = try {
            adapter.startInstance(coreConfig)
        } catch (t: Throwable) {
            // The throwable's message may quote config values; log only its type.
            Logs.w("nativeCore: startInstance failed: ${t.javaClass.simpleName}")
            return@synchronized StartResult.Failed(
                StartResult.Reason.KernelError,
                runCatching { adapter.lastError() }.getOrDefault(""),
            )
        }
        if (started == 0L) {
            val detail = runCatching { adapter.lastError() }.getOrDefault("")
            Logs.w("nativeCore: startInstance rejected the config")
            // No handle was returned; nothing to release.
            return@synchronized StartResult.Failed(StartResult.Reason.StartFailed, detail)
        }
        val record = FlroneStartSnapshot(coreConfig, identity, runCatching(clock).getOrDefault(0L))
        val stored = runCatching { store.write(record) }.getOrDefault(false)
        if (!stored) {
            // The kernel is up and the handle is ours. A missing warm-start
            // record only costs the next cold start the full Dart path, so it
            // must not turn a successful start into a failure the caller may
            // answer by stopping the service.
            Logs.w("nativeCore: snapshot write failed; the core stays up")
        }
        handle = started
        snapshot = record
        // A doze broadcast may have arrived before this core existed; replay
        // the last desired state now that the instance can accept it.
        KernelActions.applyDozeAfterStart()
        StartResult.Started(started, snapshotStored = stored)
    }

    /** Whether the stored snapshot still matches [identity]. */
    fun isCurrent(identity: String): Boolean =
        synchronized(lock) { snapshot?.identity == identity && handle != 0L }

    /** Aggregate status and liveness of the owned handle. Never throws. */
    fun status(): Status = synchronized(lock) {
        val owned = handle
        if (owned == 0L) return@synchronized Status(0L, false, false, "")
        val alive = runCatching { adapter.instanceAlive(owned) }.getOrDefault(false)
        val snapshotJson = runCatching { adapter.instanceStatus(owned) }.getOrDefault("")
        Status(owned, alive, true, snapshotJson)
    }

    /** The stable handle Dart adopts. Never throws. */
    fun nativeHandle(): HandleResult = synchronized(lock) {
        HandleResult(handle, true)
    }

    /**
     * Service stop seam: releases the owned handle exactly once and clears the
     * snapshot. Idempotent and non-throwing, so a stop racing a destroy cannot
     * double-close the Go handle.
     *
     * Tun ordering belongs to the caller (BaseService/VpnService): close the
     * core with [close] first, then release the VpnService fd through
     * Core.stopTun / VpnService.releaseTun. The tun fd is owned by VpnService;
     * this owner never touches it.
     */
    fun close(): CloseResult = synchronized(lock) {
        if (handle == 0L) return@synchronized CloseResult(false)
        val owned = handle
        handle = 0L
        snapshot = null
        runCatching { adapter.closeInstance(owned) }
            .onFailure { Logs.w("nativeCore: closeInstance failed: ${it.javaClass.simpleName}") }
        CloseResult(true)
    }
}

/**
 * Documented seam for the process-scoped stop/start ordering. No BaseService
 * or tile wiring is installed here: the wiring agent owns that change.
 *
 * Callsite notes (integration, deliberately not wired in this branch):
 *  1. `BaseService` / `VpnService`: after `DataStore.vpnService` is set and
 *     `Core.setPlatform(FlroneCorePlatform)` has run, obtain the process owner
 *     with [NativeCoreOwner.process] and call [NativeCoreOwner.start] with the
 *     Go-built coreConfig and the caller's identity, off the main thread. The
 *     VpnService must be live because the kernel asks for a tun mid-start.
 *  2. Service stop: call [NativeCoreOwner.close] before the VpnService fd is
 *     released. [VpnService.releaseTun] closes the ParcelFileDescriptor and
 *     calls `Core.stopTun()` once per established descriptor; the Go kernel
 *     caches that fd, so stopping in this order leaves no handle or fd behind.
 *     A plain UI engine destroy must call neither.
 *  3. UI engine attach: ask [NativeCoreOwner.nativeHandle] (or have the host
 *     pass the handle in the attach payload) and let Dart adopt it with
 *     `KernelWorker.adopt(handle, ownsHandle: false)`. The UI never calls
 *     [NativeCoreOwner.close] on engine destroy.
 *  4. Process death needs no explicit close: the Go handle table and the fd die
 *     with the process.
 */
internal interface NativeCoreServiceSeam {
    /** The process-scoped stop; safe to call from a tile, notification or service destroy. */
    fun stop(): NativeCoreOwner.CloseResult

    /** No-op seam for code paths that have not adopted the native owner yet. */
    object Disabled : NativeCoreServiceSeam {
        override fun stop() = NativeCoreOwner.CloseResult(false)
    }
}
