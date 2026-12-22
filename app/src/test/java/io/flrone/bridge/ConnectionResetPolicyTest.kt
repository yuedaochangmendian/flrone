package io.flrone.bridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class ConnectionResetPolicyTest {

    @Test
    fun `the wake reset follows the setting`() {
        assertTrue(ConnectionResetPolicy.shouldResetOnWake(true))
        assertFalse(ConnectionResetPolicy.shouldResetOnWake(false))
    }

    @Test
    fun `the first network answer never resets`() {
        // Nothing was left behind: the listener's first report establishes the network.
        assertFalse(ConnectionResetPolicy.shouldResetOnNetworkChange(true, null, "wifi"))
    }

    @Test
    fun `a capabilities refresh of the same network never resets`() {
        // The callback fires repeatedly for one network; only a change counts.
        assertFalse(ConnectionResetPolicy.shouldResetOnNetworkChange(true, "wifi", "wifi"))
    }

    @Test
    fun `a real transition resets while the setting is on`() {
        assertTrue(ConnectionResetPolicy.shouldResetOnNetworkChange(true, "wifi", "cell"))
    }

    @Test
    fun `a real transition is ignored while the setting is off`() {
        assertFalse(ConnectionResetPolicy.shouldResetOnNetworkChange(false, "wifi", "cell"))
    }

    // A handoff is two callbacks: the old network is lost, then the new one arrives.
    // The reset belongs to the arrival — it is the moment there is a network to
    // rebuild on. Answering the loss tears connections down against nothing and
    // spends the timing guard's one answer on it, so the arrival that follows is
    // refused as "already answered" and the handoff ends with no reset at all.

    @Test
    fun `losing the network does not reset`() {
        assertFalse(ConnectionResetPolicy.shouldResetOnNetworkChange(true, "wifi", null))
    }

    @Test
    fun `arriving after a loss resets`() {
        assertTrue(
            ConnectionResetPolicy.shouldResetOnNetworkChange(true, null, "cell", afterLoss = true),
        )
    }

    @Test
    fun `arriving after a loss is ignored while the setting is off`() {
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(false, null, "cell", afterLoss = true),
        )
    }

    // The timing guard, ported from Bettbox's handleQuickResponse: the change must
    // postdate both the running tunnel and the last answer.

    @Test
    fun `a change after the tunnel started resets`() {
        assertTrue(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", "cell", changedAt = 200, tunnelStartedAt = 100, lastResetAt = 0,
            ),
        )
    }

    @Test
    fun `a change older than the tunnel is not answered`() {
        // The listener can report a transition that predates the start; resetting
        // for it would tear down what the new tunnel just built.
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", "cell", changedAt = 50, tunnelStartedAt = 100, lastResetAt = 0,
            ),
        )
    }

    @Test
    fun `a change already answered is not answered twice`() {
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", "cell", changedAt = 200, tunnelStartedAt = 100, lastResetAt = 200,
            ),
        )
    }

    @Test
    fun `a later change after an answer resets again`() {
        assertTrue(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "cell", "wifi", changedAt = 300, tunnelStartedAt = 100, lastResetAt = 200,
            ),
        )
    }

    @Test
    fun `no tunnel means no reset even for a real transition`() {
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", "cell", changedAt = 200, tunnelStartedAt = 0, lastResetAt = 0,
            ),
        )
    }

    @Test
    fun `the timing guard does not revive a refused transition`() {
        // Same network, and the setting off: the stamps must not override either.
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", "wifi", changedAt = 200, tunnelStartedAt = 100, lastResetAt = 0,
            ),
        )
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                false, "wifi", "cell", changedAt = 200, tunnelStartedAt = 100, lastResetAt = 0,
            ),
        )
    }

    @Test
    fun `an arrival after a loss answers under the timing guard`() {
        assertTrue(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, null, "cell", changedAt = 200, tunnelStartedAt = 100, lastResetAt = 0,
                afterLoss = true,
            ),
        )
    }

    @Test
    fun `a loss never answers under the timing guard`() {
        assertFalse(
            ConnectionResetPolicy.shouldResetOnNetworkChange(
                true, "wifi", null, changedAt = 200, tunnelStartedAt = 100, lastResetAt = 0,
            ),
        )
    }
}
