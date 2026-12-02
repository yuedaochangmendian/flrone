package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** The headless cleanup schedule: time points, the live re-check, cancel, idempotent start. */
class HeadlessMemoryPolicyTest {

    // --- policy -------------------------------------------------------------

    @Test
    fun `gc is due at 30s, purge at 180s`() {
        assertEquals(emptyList<HeadlessMemoryPolicy.Step>(), HeadlessMemoryPolicy.due(0))
        assertEquals(emptyList<HeadlessMemoryPolicy.Step>(), HeadlessMemoryPolicy.due(29_999))
        assertEquals(
            listOf(HeadlessMemoryPolicy.Step.GC),
            HeadlessMemoryPolicy.due(30_000),
        )
        assertEquals(
            listOf(HeadlessMemoryPolicy.Step.GC),
            HeadlessMemoryPolicy.due(179_999),
        )
        assertEquals(
            listOf(HeadlessMemoryPolicy.Step.GC, HeadlessMemoryPolicy.Step.PURGE),
            HeadlessMemoryPolicy.due(180_000),
        )
    }

    @Test
    fun `shouldRun requires no ui engine and a running core`() {
        assertTrue(HeadlessMemoryPolicy.shouldRun(hasUiEngine = false, coreRunning = true))
        assertFalse(HeadlessMemoryPolicy.shouldRun(hasUiEngine = true, coreRunning = true))
        assertFalse(HeadlessMemoryPolicy.shouldRun(hasUiEngine = false, coreRunning = false))
        assertFalse(HeadlessMemoryPolicy.shouldRun(hasUiEngine = true, coreRunning = false))
    }

    // --- scheduler ------------------------------------------------------------

    /** A fake executor that just queues (delayMs, block) pairs. */
    private class FakeExecutor {
        val queue = mutableListOf<Pair<Long, () -> Unit>>()

        fun runAll() {
            // A step's block may enqueue nothing here, but run in insertion order.
            val snapshot = queue.toList()
            queue.clear()
            snapshot.forEach { it.second() }
        }
    }

    private fun scheduler(
        exec: FakeExecutor,
        ui: Boolean = false,
        core: Boolean = true,
        gcCount: IntArray = IntArray(1),
        purgeCount: IntArray = IntArray(1),
    ): HeadlessMemoryScheduler = HeadlessMemoryScheduler(
        uiEnginePresent = { ui },
        coreRunning = { core },
        gc = { gcCount[0]++ },
        purge = { purgeCount[0]++ },
        executor = { delayMs, block -> exec.queue.add(delayMs to block) },
    )

    @Test
    fun `start schedules exactly two steps`() {
        val exec = FakeExecutor()
        scheduler(exec).start()
        assertEquals(
            listOf(HeadlessMemoryPolicy.GC_DELAY_MS, HeadlessMemoryPolicy.PURGE_DELAY_MS),
            exec.queue.map { it.first },
        )
    }

    @Test
    fun `steps fire the matching action when headless and core running`() {
        val exec = FakeExecutor()
        val gcCount = IntArray(1)
        val purgeCount = IntArray(1)
        scheduler(exec, gcCount = gcCount, purgeCount = purgeCount).start()
        exec.runAll()
        assertEquals(1, gcCount[0])
        assertEquals(1, purgeCount[0])
    }

    @Test
    fun `a ui engine suppresses both actions`() {
        val exec = FakeExecutor()
        val gcCount = IntArray(1)
        val purgeCount = IntArray(1)
        scheduler(exec, ui = true, gcCount = gcCount, purgeCount = purgeCount).start()
        exec.runAll()
        assertEquals(0, gcCount[0])
        assertEquals(0, purgeCount[0])
    }

    @Test
    fun `a stopped core suppresses both actions`() {
        val exec = FakeExecutor()
        val gcCount = IntArray(1)
        val purgeCount = IntArray(1)
        scheduler(exec, core = false, gcCount = gcCount, purgeCount = purgeCount).start()
        exec.runAll()
        assertEquals(0, gcCount[0])
        assertEquals(0, purgeCount[0])
    }

    @Test
    fun `start is idempotent while in flight`() {
        val exec = FakeExecutor()
        val sched = scheduler(exec)
        sched.start()
        sched.start()
        sched.start()
        assertEquals(2, exec.queue.size)
    }

    @Test
    fun `cancel drops pending steps`() {
        val exec = FakeExecutor()
        val gcCount = IntArray(1)
        val purgeCount = IntArray(1)
        val sched = scheduler(exec, gcCount = gcCount, purgeCount = purgeCount)
        sched.start()
        sched.cancel()
        exec.runAll()
        assertEquals(0, gcCount[0])
        assertEquals(0, purgeCount[0])
    }

    @Test
    fun `restart after cancel schedules again`() {
        val exec = FakeExecutor()
        val sched = scheduler(exec)
        sched.start()
        sched.cancel()
        sched.start()
        // A fresh schedule: two new steps.
        assertEquals(4, exec.queue.size)
        exec.runAll()
    }

    @Test
    fun `cancel after a fire allows a fresh schedule`() {
        val exec = FakeExecutor()
        val sched = scheduler(exec)
        sched.start()
        exec.runAll()
        sched.cancel()
        sched.start()
        // The fresh schedule added two new steps.
        assertEquals(2, exec.queue.size)
        exec.runAll()
    }
}
