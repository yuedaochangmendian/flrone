// W3a: the runtime half of the headless memory cleanup. The timing and the
// live re-check live in HeadlessMemoryPolicy/HeadlessMemoryScheduler (pure,
// JVM-tested); this object supplies the real facts and the real actions:
//
//   core running  — FlroneKernel.markRunning / clearRunning (the kernel's own
//                   running-state reports, the same facts the service state
//                   follows)
//   UI visible    — Application activity-lifecycle callbacks (resumed/paused),
//                   registered from SagerNet.onCreate so the fact exists before
//                   any engine or service
//   30 s GC       — FlroneMemory.gc() (ART hint) + KernelActions.forceGc(false)
//                   (the Go heap's light runtime.GC())
//   180 s purge   — FlroneMemory.purgeMemory() (ART trimHeap) +
//                   KernelActions.forceGc(true) (debug.FreeOSMemory) +
//                   CoreHost.purgeNativeMemory() (mallopt(M_PURGE))
//
// No Go export is added: every action is an existing one. Nothing here touches
// FlroneMemory.onTrim (system pressure) — that path keeps its own semantics,
// and the two overlap harmlessly (the actions are hints).
package io.flrone.bridge

import android.os.Handler
import android.os.Looper
import io.flrone.core.CoreHost
import io.nekohasekai.sagernet.ktx.Logs

object HeadlessMemoryRuntime {

    /**
     * Test seam: builds a scheduler wired to this runtime's state and the
     * given (default: production) actions and executor. Tests rebuild
     * [scheduler] with a recording executor and counting actions so the
     * schedule is pinned without a looper or a real 180 s wait.
     */
    internal fun buildScheduler(
        gc: () -> Unit = ::runGc,
        purge: () -> Unit = ::runPurge,
        executor: (delayMs: Long, block: () -> Unit) -> Unit = ::postDelayed,
    ): HeadlessMemoryScheduler {
        // The guard wraps whatever executor is given (production's postDelayed
        // included) so cancel semantics hold for every caller — see
        // [guardWithGeneration].
        val guarded: (Long, () -> Unit) -> Unit = { delayMs, block ->
            val gen = currentGeneration()
            executor(delayMs) {
                if (gen == currentGeneration()) block()
            }
        }
        return HeadlessMemoryScheduler(
            uiEnginePresent = { uiVisible },
            coreRunning = { coreRunning },
            gc = gc,
            purge = purge,
            executor = guarded,
        )
    }

    /** Test seam: the scheduler under this runtime. Production builds one per install. */
    internal var scheduler: HeadlessMemoryScheduler = buildScheduler()

    /**
     * Test seam: the install-time state (no UI yet, core stopped, production
     * scheduler). The object is process-level, so a JVM test must start each
     * case from the same facts or one test's transition leaks into the next.
     */
    internal fun resetForTest() {
        uiVisible = false
        coreRunning = false
        scheduler = buildScheduler()
    }

    // --- state --------------------------------------------------------------

    @Volatile
    private var uiVisible: Boolean = false

    /** The visibility fact for paths that need "is there a window to start an activity from" (T7-08). */
    val uiIsVisible: Boolean get() = uiVisible

    @Volatile
    private var coreRunning: Boolean = false

    /**
     * The UI's visibility. The process starts with **no UI**: a tile, boot or
     * always-on start has no Activity, so the headless cleanup must be allowed
     * to schedule before the first resume. The first [setUiVisible] is the
     * activity callback; a repeated value is a no-op so it cannot invalidate a
     * schedule that is already in flight.
     */
    fun setUiVisible(visible: Boolean) {
        if (uiVisible == visible) return
        uiVisible = visible
        reevaluate("ui=${if (visible) "visible" else "hidden"}")
    }

    /**
     * The kernel's running fact. `markRunning` reports a started core,
     * `clearRunning` reports nothing running any more.
     */
    fun setCoreRunning(running: Boolean) {
        if (coreRunning == running) return
        coreRunning = running
        reevaluate("core=${if (running) "running" else "stopped"}")
    }

    /**
     * One transition — a start or a cancel. The scheduler is idempotent while
     * in flight, so a repeated `core running` report cannot stack schedules;
     * any move to a non-headless state cancels what is pending.
     */
    private fun reevaluate(reason: String) {
        // Both arms invalidate every step posted before this transition (see
        // the executor's generation guard): a start owns the schedule it
        // begins, a cancel owns everything pending.
        bumpGeneration()
        if (HeadlessMemoryPolicy.shouldRun(uiVisible, coreRunning)) {
            Logs.i("headlessMemory: schedule started ($reason)")
            scheduler.start()
        } else {
            scheduler.cancel()
        }
    }

    // --- actions ------------------------------------------------------------

    /** The 30 s step: the light collection on both heaps. Best effort, always. */
    private fun runGc() {
        runCatching { FlroneMemory.gc() }.onFailure { Logs.w(it) }
        KernelActions.forceGc(full = false)
    }

    /**
     * The 180 s step: the OS-returning purge on ART, the native allocator and
     * the Go runtime (the full FreeOSMemory pass). Best effort, always.
     */
    private fun runPurge() {
        runCatching { FlroneMemory.purgeMemory() }.onFailure { Logs.w(it) }
        KernelActions.forceGc(full = true)
        runCatching { CoreHost.purgeNativeMemory() }.onFailure { Logs.w(it) }
    }

    // --- executor -----------------------------------------------------------

    /**
     * Generation guard state. The pure scheduler's [cancel] only clears its
     * in-flight flag; a step's block re-checks that flag when it fires, so a
     * block queued by a *cancelled* schedule would still run under a *later*
     * schedule's in-flight window — and a stale purge block could end the live
     * schedule early and run the purge twice. [buildScheduler] wraps whatever
     * executor it is given so every posted block carries the generation it was
     * queued under: a block whose generation is no longer current drops itself
     * before it reaches the scheduler, so only the live schedule's steps ever
     * execute. [reevaluate] bumps the generation on every transition, so both
     * a start and a cancel invalidate everything posted before them.
     */
    private val generationLock = Any()
    private var generation: Long = 0L

    private fun bumpGeneration() {
        synchronized(generationLock) { generation += 1L }
    }

    private fun currentGeneration(): Long = synchronized(generationLock) { generation }

    /** The main-looper postDelayed. No looper (JVM tests/exotic host): run nothing — a fire-and-forget hint must not crash. */
    private fun postDelayed(delayMs: Long, block: () -> Unit) {
        val looper = runCatching { Looper.getMainLooper() }.getOrNull() ?: return
        Handler(looper).postDelayed(block, delayMs)
    }
}
