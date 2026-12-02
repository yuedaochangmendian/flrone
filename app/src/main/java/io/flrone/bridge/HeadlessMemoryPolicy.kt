// The timing half of Bettbox 1.20.3's ColdStart.scheduleCleanup, ported to
// Flrone's seams. Bettbox's version lives in its launch path: after the core
// comes up it schedules `Core.gc()` (30 s) then `Core.purge(all=true)` +
// `Core.dropCodePages()` (180 s), each guarded by a live `headless()` re-check.
//
// Flrone's equivalents are already built and owned elsewhere — the Go heap GC is
// the service engine's `forceGc` action (ServiceBridge.forceGc), the ART trim is
// FlroneMemory.gc/purgeMemory, the native malloc purge is
// CoreHost.purgeNativeMemory. There is no drop-code-pages action in the Throne
// core surface, so that step is not attempted. This scheduler only times those
// existing calls and refuses to run under a UI engine; it never fires when
// FlroneMemory.onTrim already did the same work (each action is self-contained
// and the 30 s first fire only runs a light GC — see the class doc).
package io.flrone.bridge

/**
 * Pure, testable timing policy for the headless cleanup. The scheduler below
 * consumes it; a JVM test pins the schedule without a looper.
 *
 * The first fire is deliberately the *light* collection (no FreeOSMemory pass):
 * the 180 s purge is where the OS-returning work belongs, mirroring Bettbox's
 * `Core.gc()` / `purge(all=true)` split.
 */
object HeadlessMemoryPolicy {
    const val GC_DELAY_MS: Long = 30_000L
    const val PURGE_DELAY_MS: Long = 180_000L

    enum class Step { GC, PURGE }

    /** The steps of the schedule at [elapsedMs] since the schedule started. */
    fun due(elapsedMs: Long): List<Step> = buildList {
        if (elapsedMs >= GC_DELAY_MS) add(Step.GC)
        if (elapsedMs >= PURGE_DELAY_MS) add(Step.PURGE)
    }

    /** Whether the cleanup should still run: no UI engine attached and the core up. */
    fun shouldRun(hasUiEngine: Boolean, coreRunning: Boolean): Boolean =
        !hasUiEngine && coreRunning
}

/**
 * Runs the schedule once per headless start. [start] is idempotent — a second
 * call while the schedule is in flight is a no-op — and [cancel] drops any
 * pending step. Re-starting after a cancel begins the schedule from zero.
 *
 * Callers supply the two facts the policy needs ([uiEnginePresent] — the UI
 * engine attaches/detaches around the app being open — and [coreRunning]) and
 * the two actions. Every re-check and action runs on the executor; nothing
 * here touches FlroneMemory.onTrim (that reacts to system pressure, this to
 * elapsed quiet time — overlapping is harmless: the actions are hints).
 */
class HeadlessMemoryScheduler(
    private val uiEnginePresent: () -> Boolean,
    private val coreRunning: () -> Boolean,
    private val gc: () -> Unit,
    private val purge: () -> Unit,
    private val executor: (delayMs: Long, block: () -> Unit) -> Unit,
) {
    private val lock = Any()

    /** Whether a schedule is currently in flight. Nothing is at construction. */
    private var inFlight = false

    /** Schedules the 30 s GC + 180 s purge if not already scheduled. */
    fun start() {
        synchronized(lock) {
            if (inFlight) return // already in flight
            inFlight = true
        }
        scheduleStep(HeadlessMemoryPolicy.GC_DELAY_MS)
        scheduleStep(HeadlessMemoryPolicy.PURGE_DELAY_MS)
    }

    /** Drops pending steps; a later [start] begins the schedule anew. */
    fun cancel() {
        synchronized(lock) { inFlight = false }
    }

    private fun scheduleStep(delayMs: Long) {
        executor(delayMs) {
            synchronized(lock) { if (!inFlight) return@executor }
            if (!HeadlessMemoryPolicy.shouldRun(uiEnginePresent(), coreRunning())) {
                // The purge step is the schedule's end even when suppressed,
                // so a later [start] can schedule again.
                if (delayMs == HeadlessMemoryPolicy.PURGE_DELAY_MS) {
                    synchronized(lock) { inFlight = false }
                }
                return@executor
            }
            if (delayMs == HeadlessMemoryPolicy.GC_DELAY_MS) {
                gc()
            } else {
                synchronized(lock) { inFlight = false }
                purge()
            }
        }
    }
}
