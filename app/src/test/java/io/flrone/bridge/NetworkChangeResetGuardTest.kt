package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The network-change reset through the real bus, with a fake core and a fake clock.
 * The pure rule is pinned in ConnectionResetPolicyTest; this pins the wiring: the
 * stamps the guard reads are the ones the start seam and the dispatch actually set.
 */
class NetworkChangeResetGuardTest {

    private var now = 1_000L
    private val sent = mutableListOf<String>()

    private class FakeCore : NativeCoreOwner.CoreAdapter {
        override fun startInstance(coreConfig: String) = 91L
        override fun closeInstance(handle: Long) = Unit
        override fun instanceAlive(handle: Long) = true
        override fun instanceStatus(handle: Long) = "{}"
        override fun lastError() = ""
    }

    @After
    fun tearDown() {
        NativeCoreOwner.clearForTesting()
        KernelActions.resetForTesting()
        KernelActions.resetClock = { System.nanoTime() }
    }

    private fun startCore() {
        KernelActions.resetForTesting()
        KernelActions.resetClock = { now }
        KernelActions.dispatchSink = { sent.add(it) }
        val owner = NativeCoreOwner.forTesting(FakeCore())
        assertTrue(
            owner.start("""{"inbounds":[{"type":"mixed"}]}""", "profile=7")
                is NativeCoreOwner.StartResult.Started,
        )
    }

    private fun resets() = sent.count { it.contains("connectionsCloseAll") }

    @Test
    fun `a change after the start dispatches one reset`() {
        startCore()
        now = 2_000L
        assertTrue(
            KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", now),
        )
        assertEquals(1, resets())
    }

    @Test
    fun `the same change is not answered twice`() {
        startCore()
        now = 2_000L
        assertTrue(KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", now))
        // A second callback carrying the same transition, as a burst delivers.
        assertFalse(KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", now))
        assertEquals(1, resets())
    }

    @Test
    fun `a change older than the start is not answered`() {
        startCore()
        // The listener reports a transition that predates the tunnel coming up.
        assertFalse(KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", 500L))
        assertEquals(0, resets())
    }

    @Test
    fun `a later change is answered again`() {
        startCore()
        now = 2_000L
        assertTrue(KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", now))
        now = 3_000L
        assertTrue(KernelActions.resetConnectionsForNetworkChange(true, "cell", "wifi", now))
        assertEquals(2, resets())
    }

    @Test
    fun `the setting off dispatches nothing`() {
        startCore()
        now = 2_000L
        assertFalse(KernelActions.resetConnectionsForNetworkChange(false, "wifi", "cell", now))
        assertEquals(0, resets())
    }

    // A handoff: the old network is lost, then the new one arrives. The loss must
    // not answer (nothing to rebuild on, and it would spend the guard's one answer),
    // and the arrival that follows must.

    @Test
    fun `a handoff resets on the arrival, not on the loss`() {
        startCore()
        now = 2_000L
        assertFalse(KernelActions.resetConnectionsForNetworkChange(true, "wifi", null, now))
        assertEquals(0, resets())
        now = 3_000L
        assertTrue(KernelActions.resetConnectionsForNetworkChange(true, null, "cell", now))
        assertEquals(1, resets())
    }

    @Test
    fun `a first answer after a start is still not a transition`() {
        startCore()
        now = 2_000L
        // No loss preceded it: the listener is establishing its baseline.
        assertFalse(KernelActions.resetConnectionsForNetworkChange(true, null, "wifi", now))
        assertEquals(0, resets())
    }

    @Test
    fun `a loss does not spend the guard's answer`() {
        startCore()
        now = 2_000L
        assertFalse(KernelActions.resetConnectionsForNetworkChange(true, "wifi", null, now))
        // The loss wrote no stamp, so a change at the same instant still answers.
        assertTrue(KernelActions.resetConnectionsForNetworkChange(true, "wifi", "cell", now))
        assertEquals(1, resets())
    }

    // The wake pair must cross as one ordered unit.

    @Test
    fun `a wake sends the doze hint before the reset`() {
        startCore()
        assertTrue(KernelActions.wakeAndResetConnections(enabled = true))
        assertEquals(2, sent.size)
        assertTrue(sent[0].contains("setDoze"))
        assertTrue(sent[1].contains("connectionsCloseAll"))
    }

    @Test
    fun `a wake with the setting off sends only the doze hint`() {
        startCore()
        assertTrue(KernelActions.wakeAndResetConnections(enabled = false))
        assertEquals(1, sent.size)
        assertTrue(sent[0].contains("setDoze"))
    }

    @Test
    fun `a wake with no core sends nothing`() {
        KernelActions.resetForTesting()
        KernelActions.dispatchSink = { sent.add(it) }
        NativeCoreOwner.clearForTesting()
        assertFalse(KernelActions.wakeAndResetConnections(enabled = true))
        assertEquals(0, sent.size)
    }
}
