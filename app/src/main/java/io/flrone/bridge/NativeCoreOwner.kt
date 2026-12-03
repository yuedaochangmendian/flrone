package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.bg.CoreRuntime
import io.nekohasekai.sagernet.ktx.Logs

/**
 * Process-scoped owner of one natively started core instance.
 *
 * This object deliberately has no Activity, FlutterEngine or Service reference:
 * the handle it owns survives the UI engine being destroyed, and only an
 * explicit [close] (the service stop seam) or process death releases it. A
 * later UI engine asks for the same handle through [status]/[nativeHandle] and
 * adopts it through the Dart FFI wrappers; closing the UI never closes the core.
 *
 * [start] takes an already-built `coreConfig`. The config is an opaque,
 * secret-bearing string: it is never logged, never included in an error, and
 * never copied into a reply. The accepted-config record for the next cold start
 * is `AppliedConfigStore` (written by the Dart build or [NativeConfigBuild]),
 * not a second snapshot file.
 *
 * Concurrency model (KB-01/CORE-03): no lock is ever held across a JNI
 * crossing. The published state is a single immutable (handle, generation)
 * [OwnerSnapshot] released through one `@Volatile` reference, so every reader —
 * [nativeHandle], [isRunning], [hasNativeCore], [isAlive], [status],
 * [nativeHandle()], the companion helpers and the main-thread channel/doze
 * paths — observes a consistent (handle, generation) pair without taking a
 * lock or waiting on a lifecycle writer. A short-lived [stateLock] serialises
 * the writer state machine only (generation reservation, publication,
 * invalidation) and is never held while JNI runs.
 *
 * Writer order: [start] reserves a generation under [stateLock], runs
 * `startInstance` outside any lock, then either publishes the snapshot (when
 * its reservation still stands) or closes the orphan handle itself. [close]
 * clears the snapshot under [stateLock] first, then runs `closeInstance`
 * outside any lock. A close that races an in-flight start only invalidates the
 * reservation; the start thread closes what it opened, so a failed or
 * cancelled start never leaks a handle.
 *
 * [adapter] is injected like the CoreAdapter used by the JVM contract tests so
 * tests never load libcore. Production uses [CoreAdapter.Native], the only
 * reference to [Core] in this file.
 */
internal class NativeCoreOwner private constructor(
    private val adapter: CoreAdapter = CoreAdapter.Native,
) {
    /** The narrow set of [Core] crossings this owner needs. */
    interface CoreAdapter {
        fun startInstance(coreConfig: String): Long
        fun closeInstance(handle: Long)
        fun instanceAlive(handle: Long): Boolean
        fun instanceStatus(handle: Long): String
        fun lastError(): String

        object Native : CoreAdapter {
            // CORE-07/T7-12: the app's platform registration and Go setup run on
            // CoreRuntime's cold-start worker. These crossings are already on
            // background threads (the channel executor, a reload coroutine, the
            // service stop path), so wait there — bounded — before touching the
            // kernel instead of racing a half-initialised Go runtime.
            override fun startInstance(coreConfig: String): Long {
                CoreRuntime.awaitReady()
                return Core.startInstance(coreConfig)
            }

            override fun closeInstance(handle: Long) {
                CoreRuntime.awaitReady()
                Core.closeInstance(handle)
            }

            override fun instanceAlive(handle: Long): Boolean {
                CoreRuntime.awaitReady()
                return Core.instanceAlive(handle)
            }

            override fun instanceStatus(handle: Long): String {
                CoreRuntime.awaitReady()
                return Core.instanceStatus(handle)
            }

            override fun lastError(): String {
                CoreRuntime.awaitReady()
                return Core.lastError()
            }
        }
    }

    sealed class StartResult {
        data class Started(val handle: Long) : StartResult()
        /** A start is already owned by this process; [handle] is the existing handle. */
        data class AlreadyRunning(val handle: Long) : StartResult()
        data class Failed(val reason: Reason, val detail: String) : StartResult()

        enum class Reason {
            /** Empty config or identity: nothing safe to start. */
            InvalidArgument,
            /** A native crossing threw (library absent, JNI error). */
            KernelError,
            /** startInstance returned zero; [Failed.detail] is Core.lastError(). */
            StartFailed,
            /**
             * Another start's JNI crossing is still in flight; this call was
             * rejected immediately instead of waiting behind it (no lock is
             * held across JNI, so there is nothing to queue on).
             */
            StartInProgress,
            /**
             * A concurrent close superseded this start: the handle it opened
             * was released and nothing was published. The caller lost the race
             * with the process deciding to stop.
             */
            Cancelled,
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

    /**
     * Typed close read; [closed] is true when this call released the handle.
     * [failed] is true when the native close threw (the process still dropped
     * the handle — retrying it would double-close); diagnostics only.
     */
    data class CloseResult(val closed: Boolean, val failed: Boolean = false)

    /**
     * The (handle, generation) pair published to readers. Immutable and
     * released through one `@Volatile` reference, so handle and generation are
     * always observed together.
     */
    private data class OwnerSnapshot(val handle: Long, val generation: Long)

    /**
     * Writer state lock. Guards reservation/publication/invalidation only; it
     * is never held while an adapter (JNI) method runs, and readers never take
     * it (KB-01/CORE-03).
     */
    private val stateLock = Any()

    /** The published (handle, generation) pair, or null when nothing is owned. */
    @Volatile
    private var snapshot: OwnerSnapshot? = null

    /** The generation a start would reserve next; guarded by [stateLock]. */
    private var generationCounter: Long = 1L

    /** Whether a start's JNI crossing is in flight; guarded by [stateLock]. */
    private var starting: Boolean = false

    /**
     * The generation reserved by the latest start, or left behind by the
     * latest close. Unlike [snapshot] this is non-zero while a start is still
     * crossing JNI (the tun is established mid-start), which is when a
     * VpnService must capture its ownership token (CORE-02). Lock-free.
     */
    @Volatile
    private var activeGeneration: Long = 0L

    /**
     * The generation the in-flight start reserved; meaningful only while
     * [starting]. A close carrying exactly this token (or no token) cancels
     * the reservation (T18-1); a stale token must not cancel a newer one.
     */
    private var reservedGeneration: Long = 0L

    /**
     * Whether the UI engine has chosen native kernel ownership. Set through
     * `core.uiMode` before it starts/attaches a core. Process-scoped, like the
     * handle: a tile/boot start with no UI still honours the last flag.
     *
     * A separate flag from [isRunning] on purpose: the UI may declare the mode
     * before it has built a config.
     */
    @Volatile
    var uiKernelActive: Boolean = false

    /** The process singleton. One core per process until an explicit stop. */
    companion object {
        @Volatile
        private var instance: NativeCoreOwner? = null

        /**
         * Returns the process owner, creating it once. Tests use [forTesting]
         * instead, which never touches the singleton.
         */
        fun process(): NativeCoreOwner =
            instance ?: synchronized(this) {
                instance ?: NativeCoreOwner().also { instance = it }
            }

        /** Installs an isolated owner for JVM tests; null clears the singleton. */
        fun forTesting(adapter: CoreAdapter): NativeCoreOwner = synchronized(this) {
            NativeCoreOwner(adapter).also { instance = it }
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
         *
         * Lock-free: a `@Volatile` snapshot read, safe on the main thread even
         * while a start or close is crossing JNI (KB-01/CORE-03).
         */
        fun hasProcessCore(): Boolean = instance?.isRunning == true

        /**
         * Called when the UI engine is torn down. With no native core left the
         * process can safely fall back to the service engine; a core that is
         * still running keeps native ownership so nothing creates a second one.
         * Lock-free: only volatile reads/writes, no JNI, no lock.
         */
        fun onUiEngineDetached() {
            instance?.let { owner ->
                if (!owner.isRunning) owner.uiKernelActive = false
            }
        }

        /**
         * Service stop seam: closes the process owner if one was installed,
         * without creating one just to close it. A stale destroy thread passes
         * the generation it captured before the native close: if a newer start
         * has reserved/published a different generation, the close is refused
         * and the newer core survives (CORE-02). Null means "close whatever is
         * current" (the normal stop path).
         */
        fun closeProcess(expectedGeneration: Long? = null): CloseResult =
            instance?.close(expectedGeneration) ?: CloseResult(false)

        /**
         * The generation a tun-opening caller should capture as its ownership
         * token. Set at reservation time, so it is available while
         * `startInstance` is still establishing the tun; zero before any start.
         * Lock-free, safe on the platform thread.
         */
        fun currentGeneration(): Long = instance?.activeGeneration ?: 0L
    }

    /** The owned handle, or 0 when nothing is running. Diagnostics only. Lock-free. */
    val nativeHandle: Long get() = snapshot?.handle ?: 0L

    /**
     * The generation of the published snapshot, or 0 when nothing is owned.
     * Internal: the token `close(expectedGeneration)` and the T7-01/CORE-02
     * generation-close work are built on. Lock-free.
     */
    internal val publishedGeneration: Long get() = snapshot?.generation ?: 0L

    /**
     * Whether a core is owned and its instance reports alive. Never throws.
     * Process scope: this does not consult any engine's lifecycle. The JNI
     * probe runs on the caller's thread against the snapshot handle, without
     * holding any lock; a close that lands mid-probe cannot be blocked by it
     * (the reverse ordering — a probe on a just-closed handle — is the
     * accepted CL-02 exposure and degrades to `false` on any throw).
     */
    val isAlive: Boolean
        get() {
            val owned = snapshot?.handle ?: return false
            return runCatching { adapter.instanceAlive(owned) }.getOrDefault(false)
        }

    /** Lock-free: true when a (handle, generation) pair is published. */
    val isRunning: Boolean get() = snapshot != null

    /** True when this process owns a native core handle, regardless of mode. */
    val hasNativeCore: Boolean get() = isRunning

    /**
     * Starts one kernel from an already-built config. [coreConfig] is an opaque
     * string produced by Go's configBuild; [identity] is the caller's canonical
     * description of the inputs (kept for the empty-input guard and diagnostics
     * only — the durable accepted record is AppliedConfigStore).
     *
     * Two-phase publication (KB-01/CORE-03): a generation is reserved under
     * [stateLock], `startInstance` runs outside any lock, then the reservation
     * is re-checked and the snapshot published — or, if a close invalidated it
     * meanwhile, the freshly opened handle is closed by this thread and
     * nothing is published. A start that arrives while another one's JNI
     * crossing is in flight is rejected immediately with
     * [StartResult.Reason.StartInProgress] rather than queued behind it.
     *
     * No config or error text is logged; a kernel exception is reduced to its
     * class name in the log, while [StartResult.Failed.detail] carries only the
     * native error channel's text for the UI.
     */
    fun start(coreConfig: String, identity: String): StartResult {
        synchronized(stateLock) {
            snapshot?.let { return StartResult.AlreadyRunning(it.handle) }
            if (starting) return StartResult.Failed(StartResult.Reason.StartInProgress, "")
        }
        if (coreConfig.isEmpty() || identity.isEmpty()) {
            return StartResult.Failed(StartResult.Reason.InvalidArgument, "")
        }
        val reserved: Long
        synchronized(stateLock) {
            // Re-check: a concurrent writer may have published or started
            // while the arguments were validated.
            snapshot?.let { return StartResult.AlreadyRunning(it.handle) }
            if (starting) return StartResult.Failed(StartResult.Reason.StartInProgress, "")
            reserved = generationCounter
            reservedGeneration = reserved
            starting = true
            activeGeneration = reserved
        }
        val started = try {
            // JNI crossing with no lock held; a start can take seconds.
            adapter.startInstance(coreConfig)
        } catch (t: Throwable) {
            // The throwable's message may quote config values; log only its type.
            Logs.w("nativeCore: startInstance failed: ${t.javaClass.simpleName}")
            finishStart()
            return StartResult.Failed(
                StartResult.Reason.KernelError,
                runCatching { adapter.lastError() }.getOrDefault(""),
            )
        }
        if (started == 0L) {
            val detail = runCatching { adapter.lastError() }.getOrDefault("")
            Logs.w("nativeCore: startInstance rejected the config")
            finishStart()
            // No handle was returned; nothing to release.
            return StartResult.Failed(StartResult.Reason.StartFailed, detail)
        }
        var superseded = false
        synchronized(stateLock) {
            // This thread owns `starting` exclusively: no other start can be
            // in flight. A close during the JNI crossing bumped the generation
            // counter, which is what turns this start into an orphan.
            starting = false
            superseded = generationCounter != reserved
            if (!superseded) snapshot = OwnerSnapshot(started, reserved)
        }
        if (superseded) {
            // The process decided to stop while the start was crossing JNI:
            // close what this thread opened so no handle leaks.
            Logs.w("nativeCore: start superseded by a concurrent close; closing the orphan handle")
            runCatching { adapter.closeInstance(started) }
                .onFailure { Logs.w("nativeCore: orphan close failed: ${it.javaClass.simpleName}") }
            return StartResult.Failed(StartResult.Reason.Cancelled, "")
        }
        // A doze broadcast may have arrived before this core existed; replay
        // the last desired state now that the instance can accept it. Runs
        // after publication, outside [stateLock].
        KernelActions.applyDozeAfterStart()
        return StartResult.Started(started)
    }

    /**
     * Clears the in-flight flag of a failed start. The reservation is dropped:
     * nothing was published, and a close that raced the crossing already
     * bumped the generation counter, which is all the invalidation a failed
     * start needs.
     */
    private fun finishStart() {
        synchronized(stateLock) {
            // This thread owns `starting` exclusively; no close ever writes it.
            starting = false
        }
    }

    /**
     * Aggregate status and liveness of the owned handle. Never throws. Reads
     * the snapshot without a lock; the JNI probes run on the caller's thread
     * against that handle (same accepted CL-02 exposure as [isAlive]).
     */
    fun status(): Status {
        val owned = snapshot ?: return Status(0L, false, false, "")
        val alive = runCatching { adapter.instanceAlive(owned.handle) }.getOrDefault(false)
        val snapshotJson = runCatching { adapter.instanceStatus(owned.handle) }.getOrDefault("")
        return Status(owned.handle, alive, true, snapshotJson)
    }

    /** The stable handle Dart adopts. Never throws. Lock-free snapshot read. */
    fun nativeHandle(): HandleResult = HandleResult(snapshot?.handle ?: 0L, true)

    /**
     * Service stop seam: releases the owned handle exactly once. Idempotent and
     * non-throwing, so a stop racing a destroy cannot double-close the Go
     * handle.
     *
     * Generation protocol (KB-01/CORE-03, consumed by T7-01/CORE-02): the
     * published snapshot carries a generation; [expectedGeneration] closes
     * only when it still matches, so a stale `onDestroy` can never kill a
     * newer core. With nothing published a plain [close] also invalidates an
     * in-flight start's reservation — that start then closes its own orphan
     * handle — while an expected-generation close of nothing is a plain no.
     *
     * Handle protocol (T7-01/t9, the Dart-driven stop): the UI engine's
     * `core.nativeClose` cannot know the generation — it adopted a handle — so
     * it names the instance by [expectedHandle], the handle [start]/[nativeHandle]
     * gave it. Two rules follow, and both exist so a *stale* UI stop cannot win
     * over a newer run:
     *
     *  * a published core whose handle differs is left alone (`CloseResult(false)`),
     *    exactly like a mismatched generation;
     *  * a handle-named close of *nothing* (no snapshot) must not cancel an in-flight
     *    reservation: it cannot tell whether that start is the one it means, and the
     *    T18-1 cancel rule is only safe for the callers that carry the reservation's
     *    own token (the platform destroy/stop paths, which pass a generation or no
     *    token at all).
     *
     * Both tokens may be given; then both must match. The tokenless call keeps the
     * "close whatever is current" answer the platform paths were built around.
     *
     * Tun ordering belongs to the caller (BaseService/VpnService): close the
     * core with [close] first, then release the VpnService fd through
     * Core.stopTun / VpnService.releaseTun. The tun fd is owned by VpnService;
     * this owner never touches it.
     */
    fun close(expectedGeneration: Long? = null, expectedHandle: Long = 0L): CloseResult {
        val owned: Long
        synchronized(stateLock) {
            val published = snapshot
            if (published == null) {
                // A handle names a published instance; nothing published means this close cannot
                // identify what it would cancel, so it must be a no rather than a guess.
                if (expectedHandle != 0L) return CloseResult(false)
                // Nothing published; only an in-flight start can own a handle
                // that is not visible yet. A stop carrying the reserved token
                // (or no token) CANCELS the reservation — bump the counter so
                // the in-flight publication loses the race and closes its own
                // orphan; otherwise a stop racing a start leaves a zombie core
                // (T18-1). A stale token must not cancel a newer reservation.
                if (starting && (expectedGeneration == null || expectedGeneration == reservedGeneration)) {
                    generationCounter += 1
                    activeGeneration = generationCounter
                }
                return CloseResult(false)
            }
            if (expectedHandle != 0L && expectedHandle != published.handle) {
                return CloseResult(false)
            }
            if (expectedGeneration != null && expectedGeneration != published.generation) {
                return CloseResult(false)
            }
            snapshot = null
            generationCounter += 1
            // Any further stale close carrying the just-spent generation is
            // now rejected; a new start reserves the advanced generation.
            activeGeneration = generationCounter
            owned = published.handle
        }
        // JNI crossing with no lock held. The Go close is bounded (CORE-06);
        // a throw is reported instead of being silently turned into success.
        val failed = runCatching { adapter.closeInstance(owned) }
            .onFailure { Logs.w("nativeCore: closeInstance failed: ${it.javaClass.simpleName}") }
            .isFailure
        return CloseResult(closed = true, failed = failed)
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
 *     A plain UI engine destroy must call neither. Once T7-01/CORE-02 lands,
 *     `VpnService.onDestroy` passes the generation it observed at start
 *     (`close(expectedGeneration)`), so a stale destroy cannot close a newer
 *     core.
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
