package io.nekohasekai.sagernet.bg

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * T7-02/T7-06: the bounded wait a start uses when the core it needs is produced by somebody else.
 *
 * The point of the seam is that a JVM test owns the clock: [KernelStartWatchdog.await] is driven
 * with a fake `now`/`sleep` pair, so the real 15 s / 60 s windows never elapse here. The cases
 * pinned are the ones the service decides on: who wins when two facts hold at once, and what a
 * bounded window means when nothing happens at all.
 */
class KernelStartWatchdogTest {

    /** A clock the injected [KernelStartWatchdog.await] sleep advances. */
    private class FakeClock(var now: Long = 0L) {
        val sleeps = mutableListOf<Long>()

        fun sleep(ms: Long) {
            sleeps += ms
            now += ms
        }
    }

    private fun await(
        clock: FakeClock,
        windowMs: Long,
        isRunning: () -> Boolean = { false },
        isStopped: () -> Boolean = { false },
        isSuperseded: () -> Boolean = { false },
    ): KernelStartWatchdog.Outcome = runBlocking {
        KernelStartWatchdog.await(
            isRunning = isRunning,
            isStopped = isStopped,
            windowMs = windowMs,
            isSuperseded = isSuperseded,
            now = { clock.now },
            sleep = { clock.sleep(it) },
            pollMs = 100L,
        )
    }

    @Test
    fun `a kernel that is already running answers immediately`() {
        val clock = FakeClock()
        assertEquals(
            KernelStartWatchdog.Outcome.RUNNING,
            await(clock, KernelStartWatchdog.NO_UI_WINDOW_MS, isRunning = { true }),
        )
        assertTrue("the wait must not sleep when the fact already holds: ${clock.sleeps}", clock.sleeps.isEmpty())
    }

    @Test
    fun `a running kernel wins over a stop that lands in the same poll`() {
        // The report can land while the stop is being prepared; the tunnel existed, so the
        // promotion is the truthful answer and the stop's own rule takes it from Connected.
        val clock = FakeClock()
        assertEquals(
            KernelStartWatchdog.Outcome.RUNNING,
            await(clock, KernelStartWatchdog.NO_UI_WINDOW_MS, isRunning = { true }, isStopped = { true }),
        )
    }

    @Test
    fun `a stop ends the wait even before the window`() {
        val clock = FakeClock()
        assertEquals(
            KernelStartWatchdog.Outcome.STOPPED,
            await(clock, KernelStartWatchdog.NO_UI_WINDOW_MS, isStopped = { true }),
        )
    }

    @Test
    fun `nothing happening ends as a timeout only when the window is spent`() {
        val clock = FakeClock()
        val outcome = await(clock, windowMs = 1_000L)
        assertEquals(KernelStartWatchdog.Outcome.TIMED_OUT, outcome)
        // Ten 100 ms polls (the helper's poll, not the production one) reach the deadline; the
        // eleventh check answers without sleeping.
        assertEquals(1_000L, clock.now)
        assertEquals(100L, clock.sleeps.first())
        assertTrue(clock.sleeps.size >= 10)
    }

    @Test
    fun `the wait ends as soon as the kernel reports running mid window`() {
        val clock = FakeClock()
        var polls = 0
        val outcome = await(
            clock,
            windowMs = 10_000L,
            isRunning = { ++polls > 3 },
        )
        assertEquals(KernelStartWatchdog.Outcome.RUNNING, outcome)
        // Three polls that were not running plus the one that was; no more.
        assertEquals(4, polls)
    }

    @Test
    fun `another owner taking the wait over ends it without a timeout`() {
        val clock = FakeClock()
        val outcome = await(
            clock,
            windowMs = KernelStartWatchdog.UI_HANDOFF_WINDOW_MS,
            isSuperseded = { true },
        )
        assertEquals(KernelStartWatchdog.Outcome.SUPERSEDED, outcome)
        assertTrue("a superseded wait must not spend the window: ${clock.sleeps}", clock.sleeps.isEmpty())
    }

    @Test
    fun `an automatic start only hands off to a UI engine that is actually attached`() {
        // T7-06: with no engine attached there is nothing to hand the start to, so the honest
        // answer stays "fail closed" instead of waiting out the hand-off window.
        assertTrue(KernelStartWatchdog.handsOffToUi(uiOwnerAttached = true))
        assertFalse(KernelStartWatchdog.handsOffToUi(uiOwnerAttached = false))
    }

    // t13: which Kotlin→Dart hook the hand-off asks. The dedicated start channel wins because it is
    // the only one that can answer "there is no core yet"; the older reload hook is the fallback for
    // a UI build that predates it, and no hook at all means there is nothing to wait for.

    @Test
    fun `the start channel is preferred when the UI bound it`() {
        assertEquals(
            KernelStartWatchdog.HandoffChannel.START,
            KernelStartWatchdog.handoffChannel(hasStartChannel = true, hasReloadChannel = true),
        )
        assertEquals(
            KernelStartWatchdog.HandoffChannel.START,
            KernelStartWatchdog.handoffChannel(hasStartChannel = true, hasReloadChannel = false),
        )
    }

    @Test
    fun `a UI build without the start channel falls back to the reload hook`() {
        assertEquals(
            KernelStartWatchdog.HandoffChannel.RELOAD,
            KernelStartWatchdog.handoffChannel(hasStartChannel = false, hasReloadChannel = true),
        )
    }

    @Test
    fun `no bound channel is not worth a wait`() {
        assertEquals(
            KernelStartWatchdog.HandoffChannel.NONE,
            KernelStartWatchdog.handoffChannel(hasStartChannel = false, hasReloadChannel = false),
        )
    }

    @Test
    fun `the hand-off window covers a full UI start and the no-UI window does not`() {
        // The UI builds the config and starts the core itself (its host ops are bounded at 30 s);
        // a start with nobody attached only waits for the process to finish what it began.
        assertTrue(KernelStartWatchdog.UI_HANDOFF_WINDOW_MS > 30_000L)
        assertTrue(KernelStartWatchdog.NO_UI_WINDOW_MS < KernelStartWatchdog.UI_HANDOFF_WINDOW_MS)
    }
}
