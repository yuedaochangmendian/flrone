package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Truth table for the SmartAutoStop decision, mirroring Bettbox's evaluate():
 * should-stop / should-not-stop / override / no-physical-network / idempotence.
 */
class SmartAutoStopTest {

    /** A mutable fake of the environment; every field is directly writable. */
    private class FakeEnv(
        var enabled: Boolean = true,
        var rules: String = "",
        var running: Boolean = true,
        var smartStopped: Boolean = false,
        var ips: List<String> = emptyList(),
        var currentGateways: List<String> = emptyList(),
        var physical: Boolean = true,
    ) : SmartAutoStopEnv {
        var stops = 0
        var resumes = 0
        var quickResponses = 0

        override fun config() = SmartAutoStopConfig(enabled, rules)
        override fun isRunning() = running
        override fun isSmartStopped() = smartStopped
        override fun getLocalIps() = ips
        override fun getGateways() = currentGateways
        override fun hasPhysicalNetwork() = physical
        override fun stop(): Boolean {
            stops++
            smartStopped = true
            running = false
            return true
        }

        override fun resume(): Boolean {
            resumes++
            smartStopped = false
            running = true
            return true
        }

        override fun quickResponse() {
            quickResponses++
        }
    }

    @Test
    fun `matching network stops a running tunnel`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(1, env.stops)
        assertTrue(env.smartStopped)
    }

    @Test
    fun `non-matching network keeps the tunnel up`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("10.20.30.40"),
            currentGateways = listOf("10.20.30.1"),
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        assertFalse(env.smartStopped)
    }

    @Test
    fun `disabled or empty rules never stop and resume a smart stop`() {
        val env = FakeEnv(
            enabled = false,
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
            smartStopped = true,
            running = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        assertEquals(1, env.resumes)
        assertFalse(env.smartStopped)

        // Empty rules behave the same.
        val env2 = FakeEnv(
            rules = "",
            ips = listOf("192.168.1.5"),
            smartStopped = true,
            running = false,
        )
        SmartAutoStop(env2).check()
        assertEquals(0, env2.stops)
        assertEquals(1, env2.resumes)
    }

    @Test
    fun `addresses not yet resolved with a physical network does nothing`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = emptyList(),
            currentGateways = emptyList(),
            physical = true,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        assertEquals(0, env.resumes)
    }

    /**
     * KB-17: the case the truth table was missing. A smart-stopped tunnel with a
     * physical network whose addresses have not resolved yet must stay stopped:
     * "no addresses" is not evidence that the rules stopped matching, so the
     * resume branch must not fire — and the decision is idempotent across ticks.
     */
    @Test
    fun `a smart stop survives a physical network with unresolved addresses`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = emptyList(),
            currentGateways = emptyList(),
            physical = true,
            smartStopped = true,
            running = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        autoStop.check()
        assertEquals(0, env.resumes)
        assertEquals(0, env.stops)
        assertTrue(env.smartStopped)
    }

    @Test
    fun `no physical network keeps a smart stop`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = emptyList(),
            currentGateways = emptyList(),
            physical = false,
            smartStopped = true,
            running = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        assertEquals(0, env.resumes)
        assertTrue(env.smartStopped)
    }

    @Test
    fun `no physical network keeps a running tunnel untouched`() {
        // Bettbox: with no addresses and no physical network, shouldStop is
        // latched to isSmartStopped — false here, and the tunnel is not
        // smart-stopped, so nothing happens (an airplane-mode tunnel stays up).
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = emptyList(),
            currentGateways = emptyList(),
            physical = false,
            smartStopped = false,
            running = true,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        assertEquals(0, env.resumes)
        assertTrue(env.running)
    }

    @Test
    fun `override pins the tunnel up on its granted network`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
        )
        val autoStop = SmartAutoStop(env)
        autoStop.grantOverride()
        autoStop.check()
        assertEquals(0, env.stops)
        assertFalse(env.smartStopped)
    }

    @Test
    fun `override clears on a network change but a non-matching network does not stop`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
        )
        val autoStop = SmartAutoStop(env)
        autoStop.grantOverride()
        autoStop.check()
        assertEquals(0, env.stops)

        // Roam to a different network: the pin drops, but the new network does
        // not match the rules, so the tunnel stays up (resume-on-roam is the
        // wiring's business, not the policy's).
        env.ips = listOf("10.0.0.5")
        autoStop.check()
        assertEquals(0, env.stops)
        assertFalse(env.smartStopped)

        // And a later matching network is free to stop again.
        env.ips = listOf("192.168.9.9")
        autoStop.check()
        assertEquals(1, env.stops)
        assertTrue(env.smartStopped)
    }

    @Test
    fun `override without running rules clears and cannot stop`() {
        val env = FakeEnv(rules = "192.168.0.0/16", ips = listOf("192.168.1.5"))
        val autoStop = SmartAutoStop(env)
        autoStop.grantOverride()
        // The user turns the feature off (or clears the rules): the pin drops.
        // Disabled rules never stop — the tunnel is not taken down by turning
        // the feature off.
        env.enabled = false
        autoStop.check()
        assertEquals(0, env.stops)
        // Re-enabling with a matching network stops (pin is gone).
        env.enabled = true
        autoStop.check()
        assertEquals(1, env.stops)
    }

    @Test
    fun `grantOverride without rules does not pin`() {
        val env = FakeEnv(rules = "", ips = listOf("192.168.1.5"))
        val autoStop = SmartAutoStop(env)
        autoStop.grantOverride()
        autoStop.check()
        // Empty rules never stop, and the pin was not granted.
        assertEquals(0, env.stops)
    }

    @Test
    fun `a matching network holds a smart stop down instead of resuming`() {
        // shouldStop is still true, so the smart stop is kept: no resume churn.
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
            smartStopped = true,
            running = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        autoStop.check()
        autoStop.check()
        assertEquals(0, env.stops)
        assertEquals(0, env.resumes)
        assertTrue(env.smartStopped)
    }

    @Test
    fun `resume happens once, not on every tick`() {
        // The rules no longer match: the smart stop is lifted exactly once.
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("10.9.9.9"),
            smartStopped = true,
            running = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        autoStop.check()
        assertEquals(1, env.resumes)
        assertFalse(env.smartStopped)
    }

    @Test
    fun `defaultChanged quick response only when no state change fires`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("10.9.9.9"),
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check(defaultChanged = true)
        assertEquals(1, env.quickResponses)

        // A tick that stops the tunnel does not also quick-respond.
        env.ips = listOf("192.168.1.5")
        autoStop.check(defaultChanged = true)
        assertEquals(1, env.stops)
        assertEquals(1, env.quickResponses)
    }

    @Test
    fun `stop is refused when the tunnel is not running`() {
        val env = FakeEnv(
            rules = "192.168.0.0/16",
            ips = listOf("192.168.1.5"),
            running = false,
            smartStopped = false,
        )
        val autoStop = SmartAutoStop(env)
        autoStop.check()
        assertEquals(0, env.stops)
        // No state change fired, so the defaultChanged pass ran.
        env.quickResponses = 0
        autoStop.check(defaultChanged = true)
        assertEquals(1, env.quickResponses)
    }
}
