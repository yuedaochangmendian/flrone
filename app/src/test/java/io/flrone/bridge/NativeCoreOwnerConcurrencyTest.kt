package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * CORE-02 / T-03: stale destroy threads must not close a newer core or drop a
 * newer tun. Everything is driven through the injected adapter / stopTun seam,
 * so the JVM test never loads libcore.
 */
class NativeCoreOwnerConcurrencyTest {

    private val config = """{"inbounds":[{"type":"mixed"}]}"""
    private val identity = "profile=7|route=default"

    @After
    fun tearDown() {
        NativeCoreOwner.clearForTesting()
        TunTokenOwner.resetForTesting()
    }

    private class FakeCore : NativeCoreOwner.CoreAdapter {
        @Volatile var nextHandle = 91L
        val closed = mutableListOf<Long>()
        val enteredClose = CountDownLatch(1)
        private val releaseClose = CountDownLatch(1)
        @Volatile var holdClose = false

        /** When set, startInstance parks inside the JNI crossing until [releaseStart]. */
        @Volatile var holdStart = false
        val startEntered = CountDownLatch(1)
        private val releaseStart = CountDownLatch(1)

        fun releaseClose() = releaseClose.countDown()
        fun releaseStart() = releaseStart.countDown()

        override fun startInstance(coreConfig: String): Long {
            if (holdStart) {
                startEntered.countDown()
                releaseStart.await(5, TimeUnit.SECONDS)
            }
            return nextHandle
        }
        override fun closeInstance(handle: Long) {
            closed.add(handle)
            if (holdClose) {
                enteredClose.countDown()
                releaseClose.await(5, TimeUnit.SECONDS)
            }
        }
        override fun instanceAlive(handle: Long) = true
        override fun instanceStatus(handle: Long) = "{}"
        override fun lastError() = ""
    }

    private fun owner(core: FakeCore) = NativeCoreOwner.forTesting(core)

    @Test
    fun `a stale generation cannot close a newer core`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val first = NativeCoreOwner.currentGeneration()
        assertEquals(1L, first)
        assertTrue(NativeCoreOwner.closeProcess(first).closed)

        core.nextHandle = 92L
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertEquals(2L, owner.publishedGeneration)
        assertEquals(92L, owner.nativeHandle)

        // The old destroy thread arrives late with its captured token.
        assertFalse(NativeCoreOwner.closeProcess(first).closed)
        assertEquals(91L, core.closed.single())
        assertTrue(owner.isRunning)
        assertEquals(92L, owner.nativeHandle)
    }

    @Test
    fun `a stale tun token cannot drop the newer generation's fd`() {
        val core = FakeCore()
        val owner = owner(core)
        var stopCalls = 0
        TunTokenOwner.stopTun = { stopCalls++ }

        owner.start(config, identity)
        val gen1 = NativeCoreOwner.currentGeneration()
        TunTokenOwner.publish(gen1)
        assertTrue(TunTokenOwner.release(gen1))
        assertEquals(1, stopCalls)
        assertFalse("a token is one-shot", TunTokenOwner.release(gen1))

        core.nextHandle = 92L
        assertTrue(NativeCoreOwner.closeProcess(gen1).closed)
        owner.start(config, identity)
        val gen2 = NativeCoreOwner.currentGeneration()
        TunTokenOwner.publish(gen2)
        assertFalse("the old generation must not touch the new tun", TunTokenOwner.release(gen1))
        assertEquals(1, stopCalls)
        assertTrue(TunTokenOwner.release(gen2))
        assertEquals(2, stopCalls)
    }

    @Test
    fun `an old destroy thread racing a new start leaves the new core and tun intact`() {
        val core = FakeCore().also { it.holdClose = true }
        val owner = owner(core)
        var stopCalls = 0
        TunTokenOwner.stopTun = { stopCalls++ }

        owner.start(config, identity)
        val oldGeneration = NativeCoreOwner.currentGeneration()
        TunTokenOwner.publish(oldGeneration)
        val oldHandle = owner.nativeHandle

        // Old destroy captures its token on the main thread, then blocks in
        // the native close on its own thread (the slow-close window).
        val destroyDone = CountDownLatch(1)
        Thread({
            NativeCoreOwner.closeProcess(oldGeneration)
            // The VpnService gate carries the same captured token.
            TunTokenOwner.release(oldGeneration)
            destroyDone.countDown()
        }, "old-destroy").start()
        assertTrue(core.enteredClose.await(5, TimeUnit.SECONDS))

        // A new start reserves/publishes a different generation and tun.
        core.nextHandle = 92L
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val newGeneration = NativeCoreOwner.currentGeneration()
        TunTokenOwner.publish(newGeneration)
        assertTrue(newGeneration != oldGeneration)

        core.releaseClose()
        assertTrue("the destroy thread never finished", destroyDone.await(5, TimeUnit.SECONDS))
        assertEquals(listOf(oldHandle), core.closed)
        assertEquals(92L, owner.nativeHandle)
        assertEquals("the stale destroy dropped the new tun", 0, stopCalls)

        assertTrue(TunTokenOwner.release(newGeneration))
        assertEquals(1, stopCalls)
    }

    @Test
    fun `legacy stop without a published generation still crosses once`() {
        var stopCalls = 0
        TunTokenOwner.stopTun = { stopCalls++ }
        assertTrue(TunTokenOwner.release(0L))
        assertEquals(1, stopCalls)
    }

    // ---- T18-1: a stop racing an in-flight start must cancel, not zombie ----

    @Test
    fun `a stop racing an in-flight start cancels the reservation and the start never publishes`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertTrue(NativeCoreOwner.closeProcess(NativeCoreOwner.currentGeneration()).closed)

        // The new start is in flight (reserved gen 2, tun not yet published).
        core.holdStart = true
        core.nextHandle = 92L
        val outcome = arrayOfNulls<NativeCoreOwner.StartResult>(1)
        val startThread = Thread { outcome[0] = owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))
        assertEquals(2L, NativeCoreOwner.currentGeneration())

        // The production stop path carries currentGeneration() as its token.
        assertFalse(NativeCoreOwner.closeProcess(NativeCoreOwner.currentGeneration()).closed)
        assertEquals("the in-flight reservation must be cancelled", 3L, NativeCoreOwner.currentGeneration())

        core.releaseStart()
        startThread.join(5000)
        // The start ultimately does not publish; it closed its own orphan once.
        assertEquals(listOf(91L, 92L), core.closed)
        assertFalse(owner.isRunning)
        assertEquals(0L, owner.nativeHandle)

        // A later start publishes with the advanced generation.
        core.nextHandle = 93L
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertEquals(3L, owner.publishedGeneration)
    }

    @Test
    fun `a stale token must not cancel a newer in-flight reservation`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertTrue(NativeCoreOwner.closeProcess(NativeCoreOwner.currentGeneration()).closed)

        core.holdStart = true
        core.nextHandle = 92L
        val startThread = Thread { owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))
        assertEquals(2L, NativeCoreOwner.currentGeneration())

        // An older destroy thread arrives with the spent generation: refuse
        // without cancelling the newer reservation.
        assertFalse(NativeCoreOwner.closeProcess(1L).closed)
        assertEquals(2L, NativeCoreOwner.currentGeneration())

        core.releaseStart()
        startThread.join(5000)
        assertTrue(owner.isRunning)
        assertEquals(92L, owner.nativeHandle)
        assertEquals(listOf(91L), core.closed)
    }

    // ---- T18-2: the per-instance tun token survives the cursor bump ----

    @Test
    fun `a release with the publisher's own token survives a later cursor bump`() {
        val core = FakeCore()
        val owner = owner(core)
        var stopCalls = 0
        TunTokenOwner.stopTun = { stopCalls++ }

        owner.start(config, identity)
        val gen1 = NativeCoreOwner.currentGeneration()
        TunTokenOwner.publish(gen1)

        // The core close advances the process-wide cursor to 2 — the exact
        // window where a releaseTun driven by the cursor refused to drop the
        // fd this instance cached, leaving a stale bridgeFd for the next
        // start's OpenTun. The instance's own token must still work.
        assertTrue(NativeCoreOwner.closeProcess(gen1).closed)
        assertEquals(2L, NativeCoreOwner.currentGeneration())
        assertTrue(TunTokenOwner.release(gen1))
        assertEquals(1, stopCalls)
    }

    @Test
    fun `a long-stale generation stays refused after the owner advanced twice`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val stale = NativeCoreOwner.currentGeneration()

        // Two full generations pass while the old destroy thread sits queued.
        assertTrue(NativeCoreOwner.closeProcess(stale).closed)
        core.nextHandle = 92L
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val current = NativeCoreOwner.currentGeneration()
        assertTrue(current > stale)
        assertEquals(92L, owner.nativeHandle)

        // The late thread must not close the live handle.
        assertFalse(NativeCoreOwner.closeProcess(stale).closed)
        assertEquals(91L, core.closed.single())
    }

    @Test
    fun `a zero-generation publish leaves the legacy one-shot gate intact`() {
        var stopCalls = 0
        TunTokenOwner.stopTun = { stopCalls++ }
        // No core reserved yet (openTunJson published 0): the gate must stay
        // in its pristine state so a legacy proxy-only stop still crosses.
        TunTokenOwner.publish(0L)
        assertEquals(0L, TunTokenOwner.currentGeneration())
        assertTrue(TunTokenOwner.release(0L))
        assertEquals(1, stopCalls)
        // The pristine gate has no token to consume: repeated legacy stops
        // each cross (the one-shot per descriptor is VpnService's own
        // tunReleased flag, not this gate's job).
        assertTrue(TunTokenOwner.release(0L))
        assertEquals(2, stopCalls)
    }

    // ---- T7-01/t9: the Dart-driven stop names the handle it adopted ----
    //
    // The UI engine cannot know the generation (`core.nativeClose` adopts a handle), so its stop
    // names the instance by handle. Two rules keep a *stale* UI stop from winning over a newer run.

    @Test
    fun `a close naming the current handle closes it`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val handle = owner.nativeHandle
        assertEquals(91L, handle)

        assertTrue(owner.close(expectedHandle = handle).closed)
        assertEquals(listOf(91L), core.closed)
        assertFalse(owner.isRunning)
    }

    @Test
    fun `a close naming a stale handle cannot close the newer core`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        val oldHandle = owner.nativeHandle
        assertTrue(owner.close(expectedHandle = oldHandle).closed)

        core.nextHandle = 92L
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertEquals(92L, owner.nativeHandle)

        // The UI's stop was in flight before the newer run published; it names the handle it
        // adopted, so the owner refuses instead of closing 92.
        assertFalse(owner.close(expectedHandle = oldHandle).closed)
        assertEquals(listOf(91L), core.closed)
        assertTrue(owner.isRunning)
        assertEquals(92L, owner.nativeHandle)
    }

    @Test
    fun `a handle-named close does not cancel an in-flight start`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        val oldHandle = owner.nativeHandle
        assertTrue(owner.close(expectedHandle = oldHandle).closed)

        core.holdStart = true
        core.nextHandle = 92L
        val startThread = Thread { owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))
        val reserved = NativeCoreOwner.currentGeneration()

        // A handle names a *published* instance, so it cannot identify this reservation: the
        // close must be a no rather than a cancel. Cancelling here is exactly T18-1's hole on
        // the Dart path — a stale UI stop would kill the newer start.
        assertFalse(owner.close(expectedHandle = oldHandle).closed)
        assertEquals(
            "the reservation must survive a handle-named close",
            reserved,
            NativeCoreOwner.currentGeneration(),
        )

        core.releaseStart()
        startThread.join(5000)
        assertTrue(owner.isRunning)
        assertEquals(92L, owner.nativeHandle)
        assertEquals(listOf(91L), core.closed)
    }

    @Test
    fun `a tokenless close keeps the close-what-is-current answer`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        core.nextHandle = 92L
        // A caller that never saw a handle (the platform destroy path passes only a generation,
        // and an older UI build passes nothing) must still be able to release the core.
        assertTrue(owner.close().closed)
        assertEquals(listOf(91L), core.closed)
        assertFalse(owner.isRunning)
    }
}
