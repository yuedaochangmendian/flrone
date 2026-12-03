package io.flrone.bridge

import io.nekohasekai.sagernet.bg.CoreRuntime
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.TimeUnit

/**
 * CORE-07/T7-12: the off-main cold-start gate.
 *
 * `CoreStartup` is Android-free: production hands it `Core.setPlatform(...)` and
 * `CoreRuntime.setup(app)` as lambdas (CoreRuntime wires them at the top of
 * `Application.onCreate`), so the ordering, the bounded wait, the one-shot
 * dispatch, the "the bootstrap never waits for itself" rule and the availability
 * rule ("a failed bootstrap still opens the gate") are all pinned on a bare JVM.
 * The behaviour these tests protect is what keeps the platform thread free of the
 * first dlopen and of the blocking Go setup, without deadlocking a native caller
 * that wins the race against the worker.
 */
class CoreStartupTest {

    /** An executor that queues the block; the test picks the thread that runs it. */
    private class QueuedExecutor {
        private val blocks = ArrayList<() -> Unit>()

        fun submit(block: () -> Unit) {
            blocks.add(block)
        }

        fun runAll() = blocks.forEach { it() }

        val size: Int get() = blocks.size
    }

    @Test
    fun `platform install and setup run in order on the executor thread, never on the caller`() {
        val caller = Thread.currentThread().name
        val events = ArrayList<String>()
        val gate = CoreStartup(
            installPlatform = { events.add("install:${Thread.currentThread().name}") },
            setup = { events.add("setup:${Thread.currentThread().name}") },
        )
        val queued = QueuedExecutor()

        gate.start(queued::submit)

        // Dispatching must not run either step on the caller (Application.onCreate):
        // that is the whole point of the gate.
        assertTrue("the bootstrap ran on the caller", events.isEmpty())
        assertEquals("the bootstrap must be handed to the executor once", 1, queued.size)

        val worker = Thread({ queued.runAll() }, "test-core-startup").apply { start() }
        worker.join(TimeUnit.SECONDS.toMillis(5))
        assertTrue("the bootstrap did not finish", gate.awaitReady(2_000))

        // Platform registration before the Go setup: early Go lines must find the
        // platform object already registered.
        assertEquals(listOf("install:test-core-startup", "setup:test-core-startup"), events)
        assertTrue("the bootstrap ran on the caller thread $caller", events.none { it.endsWith(":$caller") })
    }

    @Test
    fun `awaitReady stays closed until the bootstrap finishes, then opens`() {
        val queued = QueuedExecutor()
        val gate = CoreStartup(installPlatform = {}, setup = {})
        gate.start(queued::submit)

        assertFalse("a queued bootstrap must not report ready", gate.awaitReady(50))
        assertFalse("isReady is the non-blocking form of the same fact", gate.isReady)

        queued.runAll()

        assertTrue(gate.awaitReady(2_000))
        assertTrue(gate.isReady)
        assertNull(gate.failureText)
    }

    @Test
    fun `the wait is bounded while the bootstrap is stuck`() {
        val queued = QueuedExecutor()
        val gate = CoreStartup(installPlatform = {}, setup = {})
        gate.start(queued::submit)

        val began = System.nanoTime()
        val ready = gate.awaitReady(100)
        val waitedMs = TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - began)

        assertFalse("a stuck bootstrap must not answer ready", ready)
        assertTrue("awaitReady returned instantly instead of waiting: ${waitedMs}ms", waitedMs >= 50)
        assertTrue("awaitReady ignored its timeout: ${waitedMs}ms", waitedMs < 5_000)
        // The bootstrap never ran: the gate is still actionable for a later finish.
        queued.runAll()
        assertTrue(gate.awaitReady(2_000))
    }

    @Test
    fun `a failed bootstrap is recorded, logged and still opens the gate`() {
        val warnings = ArrayList<String>()
        val queued = QueuedExecutor()
        val gate = CoreStartup(
            installPlatform = {},
            setup = { throw UnsatisfiedLinkError("dlopen failed: library \"libthrone.so\" not found") },
            logWarning = warnings::add,
        )
        gate.start(queued::submit)

        // A missing library must not take the process down from the bootstrap
        // thread: the failure is a recorded fact, not an uncaught exception.
        queued.runAll()

        assertTrue("a failed bootstrap must not hang the caller", gate.awaitReady(2_000))
        assertEquals(
            "UnsatisfiedLinkError: dlopen failed: library \"libthrone.so\" not found",
            gate.failureText,
        )
        assertEquals(
            listOf(
                "core: cold-start bootstrap failed: " +
                    "UnsatisfiedLinkError: dlopen failed: library \"libthrone.so\" not found",
            ),
            warnings,
        )
    }

    @Test
    fun `a finished bootstrap reports its elapsed time`() {
        val infos = ArrayList<String>()
        var now = 1_000L
        val queued = QueuedExecutor()
        val gate = CoreStartup(
            installPlatform = {},
            setup = { now = 1_234L },
            logInfo = infos::add,
            clockMs = { now },
        )
        gate.start(queued::submit)

        assertEquals(-1L, gate.elapsed)
        queued.runAll()

        assertEquals(234L, gate.elapsed)
        assertEquals(listOf("core: cold-start bootstrap finished in 234ms on ${Thread.currentThread().name}"), infos)
    }

    @Test
    fun `the bootstrap is dispatched exactly once`() {
        val queued = QueuedExecutor()
        var runs = 0
        val gate = CoreStartup(installPlatform = {}, setup = { runs++ })
        gate.start(queued::submit)
        gate.start(queued::submit)

        assertEquals(1, queued.size)
        queued.runAll()
        assertEquals(1, runs)
    }

    @Test
    fun `a crossing on the bootstrap thread does not wait for itself`() {
        val queued = QueuedExecutor()
        lateinit var gate: CoreStartup
        var answered: Boolean? = null
        gate = CoreStartup(
            installPlatform = {},
            setup = { answered = gate.awaitReady(0) },
        )
        gate.start(queued::submit)

        queued.runAll()

        // The setup's own host calls run on the bootstrap thread; waiting for the
        // gate there would deadlock until the timeout.
        assertEquals(true, answered)
        assertTrue(gate.awaitReady(1_000))
    }

    @Test
    fun `the gate is open before a bootstrap is scheduled`() {
        val gate = CoreStartup(
            installPlatform = { throw AssertionError("must not run before start") },
            setup = { throw AssertionError("must not run before start") },
        )
        assertTrue("an unscheduled gate must not block the first crossing", gate.awaitReady(0))
        assertFalse(gate.isReady)
    }

    @Test
    fun `CoreRuntime opens the gate when no bootstrap was scheduled in this process`() {
        // JVM tests (and any host without SagerNet.onCreate) never call
        // CoreRuntime.start: the crossings must behave exactly as before CORE-07.
        assertTrue(CoreRuntime.awaitReady(0))
        assertEquals(-1L, CoreRuntime.startupElapsedMs())
        assertNull(CoreRuntime.startupFailure())
    }
}
