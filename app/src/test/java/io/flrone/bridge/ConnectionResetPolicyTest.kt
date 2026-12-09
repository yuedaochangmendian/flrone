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
}
