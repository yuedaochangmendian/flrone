package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

/**
 * The runtime wiring of the headless cleanup: the facts (UI visible / core
 * running) drive the pure scheduler, and the schedule fires the real action
 * split (30 s light GC, 180 s full purge). The executor and both actions are
 * replaced with recording fakes, so no test waits a real 180 s or touches a
 * looper, the Go runtime or the service bridge.
 *
 * The runtime's install state is "no UI, core stopped" (a tile/boot process has
 * no Activity): a core report schedules immediately. A UI start's first resume
 * cancels any schedule that raced the first frame; the tests pin both orders.
 */
class HeadlessMemoryRuntimeTest {

    /** A recording executor: queued (delayMs, block) pairs, fired manually. */
    private class FakeExecutor {
        val queue = mutableListOf<Pair<Long, () -> Unit>>()

        fun fire(delayMs: Long) {
            val snapshot = queue.filter { it.first == delayMs }.map { it.second }
            queue.removeAll { it.first == delayMs }
            snapshot.forEach { it() }
        }
    }

    private lateinit var exec: FakeExecutor
    private var gcCount: Int = 0
    private var purgeCount: Int = 0

    @Before
    fun setUp() {
        HeadlessMemoryRuntime.resetForTest()
        exec = FakeExecutor()
        gcCount = 0
        purgeCount = 0
        HeadlessMemoryRuntime.scheduler = HeadlessMemoryRuntime.buildScheduler(
            gc = { gcCount++ },
            purge = { purgeCount++ },
            executor = { delayMs, block -> exec.queue.add(delayMs to block) },
        )
    }

    @After
    fun tearDown() {
        // Back to the install state with the production scheduler, so anything
        // running after a test in the same JVM sees no leaked fact.
        HeadlessMemoryRuntime.resetForTest()
    }

    /** The headless premise: the app is paused (no visible UI). */
    private fun goHeadless() {
        HeadlessMemoryRuntime.setUiVisible(false)
    }

    // --- scheduling gates -----------------------------------------------------

    @Test
    fun `core running with no UI schedules both steps`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        assertEquals(
            listOf(HeadlessMemoryPolicy.GC_DELAY_MS, HeadlessMemoryPolicy.PURGE_DELAY_MS),
            exec.queue.map { it.first },
        )
    }

    @Test
    fun `core running while the UI is visible schedules nothing`() {
        HeadlessMemoryRuntime.setUiVisible(true)
        HeadlessMemoryRuntime.setCoreRunning(true)
        assertEquals(0, exec.queue.size)
    }

    @Test
    fun `the UI becoming visible cancels a pending schedule`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        assertTrue(exec.queue.isNotEmpty())
        HeadlessMemoryRuntime.setUiVisible(true)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(0, gcCount)
        assertEquals(0, purgeCount)
    }

    @Test
    fun `a stopped core cancels a pending schedule`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(false)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(0, gcCount)
        assertEquals(0, purgeCount)
    }

    @Test
    fun `repeat markRunning is idempotent`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(true)
        // Still exactly one schedule: two steps.
        assertEquals(2, exec.queue.size)
    }

    @Test
    fun `restart after a core stop schedules again from zero`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(false)
        HeadlessMemoryRuntime.setCoreRunning(true)
        // A fresh schedule: two new steps after the cancelled ones.
        assertEquals(4, exec.queue.size)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        // The cancelled schedule's steps are dropped by the generation guard:
        // only the live schedule's steps run.
        assertEquals(1, gcCount)
        assertEquals(1, purgeCount)
    }

    // --- action split ---------------------------------------------------------

    @Test
    fun `the 30s step runs the light GC only`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        assertEquals(1, gcCount)
        assertEquals(0, purgeCount)
    }

    @Test
    fun `the 180s step runs the full purge only`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(0, gcCount)
        assertEquals(1, purgeCount)
    }

    @Test
    fun `the full sequence is gc at 30s then purge at 180s once`() {
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        assertEquals(1, gcCount)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(1, gcCount)
        assertEquals(1, purgeCount)
        // The schedule is over: firing again is a no-op.
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(1, gcCount)
        assertEquals(1, purgeCount)
    }

    // --- state transitions ----------------------------------------------------

    @Test
    fun `the first resume of a fresh app schedules nothing`() {
        // No core and no schedule: the first resumed callback only flips the
        // fact. Nothing may be queued by the callback alone.
        HeadlessMemoryRuntime.setUiVisible(true)
        assertEquals(0, exec.queue.size)
    }

    @Test
    fun `pause then resume then pause schedules once per headless span`() {
        // Start under the open UI: the first resume precedes the core report,
        // so nothing schedules while the activity is up.
        HeadlessMemoryRuntime.setUiVisible(true)
        HeadlessMemoryRuntime.setCoreRunning(true)
        assertEquals(0, exec.queue.size)
        // Home: headless now -> one schedule.
        goHeadless()
        assertEquals(2, exec.queue.size)
        // Back: cancel; headless again: a fresh schedule (two more).
        HeadlessMemoryRuntime.setUiVisible(true)
        goHeadless()
        assertEquals(4, exec.queue.size)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertEquals(1, gcCount)
        assertEquals(1, purgeCount)
    }

    @Test
    fun `suppressed steps still end the schedule`() {
        // Core start/stop pairs below leave dead steps queued; the object must
        // end up free of a stuck in-flight flag, so the last start schedules.
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(false)
        HeadlessMemoryRuntime.setCoreRunning(true)
        HeadlessMemoryRuntime.setCoreRunning(false)
        HeadlessMemoryRuntime.setCoreRunning(true)
        // Dead schedules: 2 + 2, then the live one: 2.
        assertEquals(6, exec.queue.size)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        // The generation guard drops the three dead schedules' GC steps; only
        // the live schedule's runs.
        assertEquals(1, gcCount)
    }

    // --- seams ----------------------------------------------------------------

    @Test
    fun `buildScheduler reads the runtime's live state`() {
        val sched = HeadlessMemoryRuntime.buildScheduler(executor = { d, b -> exec.queue.add(d to b) })
        HeadlessMemoryRuntime.scheduler = sched
        // The production actions in a JVM test: FlroneMemory.gc is Runtime.gc
        // (safe), purgeMemory is a no-op below SDK 28 or a reflective trim that
        // runCatching swallows, ServiceBridge has no channel (no-op), CoreHost
        // answers false without the native library. Nothing may throw.
        goHeadless()
        HeadlessMemoryRuntime.setCoreRunning(true)
        exec.fire(HeadlessMemoryPolicy.GC_DELAY_MS)
        exec.fire(HeadlessMemoryPolicy.PURGE_DELAY_MS)
        assertTrue(exec.queue.isEmpty())
    }
}
