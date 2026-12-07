package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * A settings write's follow-up is decided by the key, not by the caller's UI
 * hint. The access page saves a whole patch through `settings.patch`, while
 * individual toggles use `settings.set`; both must reach the same decision.
 *
 * TUN/per-app keys are special: a core reload rebuilds the sing-box instance
 * but reuses the kernel's cached VpnService fd, so the established tunnel keeps
 * its old allow/deny list and link properties. Those keys need TunnelRestart;
 * everything else keeps its existing Reload/AppRestart/None semantics.
 */
class SettingsApplyTest {

    private val applyOf: (String) -> Apply? = { key ->
        when (key) {
            "perAppEnabled", "perAppMode", "perAppList",
            "vpnMtu", "vpnIpv6", "vpnTunIpv4Cidr", "vpnTunIpv6Cidr",
            "enableTunRouting", "vpnPrivateRanges", "vpnAllowBypass",
            "allowBypass", "appendHttpProxy", "httpProxyBypass",
            "meteredNetwork",
            -> Apply.TunnelRestart

            "logBufSize" -> Apply.AppRestart
            "remoteDns", "serviceMode", "fakeDns" -> Apply.Reload
            "theme", "fontSize", "unknownKey" -> Apply.None
            else -> null
        }
    }

    @Test
    fun `per-app and tun shape keys require a tunnel restart`() {
        for (key in TUNNEL_RESTART_KEYS) {
            assertEquals(key, Apply.TunnelRestart, settingsApplyFor(listOf(key), applyOf))
        }
    }

    @Test
    fun `an ordinary service key still only reloads the core`() {
        for (key in listOf("remoteDns", "serviceMode", "fakeDns")) {
            assertEquals(key, Apply.Reload, settingsApplyFor(listOf(key), applyOf))
        }
    }

    @Test
    fun `non-service and unknown keys carry no action`() {
        for (key in listOf("theme", "fontSize", "unknownKey")) {
            assertEquals(key, Apply.None, settingsApplyFor(listOf(key), applyOf))
        }
    }

    @Test
    fun `the heaviest action in a patch wins`() {
        assertEquals(
            Apply.TunnelRestart,
            settingsApplyFor(listOf("remoteDns", "perAppList", "theme"), applyOf),
        )
        assertEquals(
            Apply.AppRestart,
            settingsApplyFor(listOf("perAppList", "logBufSize", "remoteDns"), applyOf),
        )
        assertEquals(
            Apply.None,
            settingsApplyFor(listOf("theme", "fontSize"), applyOf),
        )
    }

    @Test
    fun `schema entries agree with the tunnel restart decision`() {
        // Guards against adding a per-app/TUN entry with Apply.Reload (the bug
        // this fix addresses) or marking an unrelated key TunnelRestart.
        for (key in TUNNEL_RESTART_KEYS) {
            assertEquals(key, Apply.TunnelRestart, Settings.applyFor(key))
        }
        assertEquals(Apply.Reload, Settings.applyFor("remoteDns"))
        assertEquals(Apply.AppRestart, Settings.applyFor("logBufSize"))
        assertEquals(Apply.None, Settings.applyFor("networkChangeResetConnections"))
        assertEquals(null, Settings.applyFor("unknownKey"))
    }

    @Test
    fun `retired DNS object rows are not bridge settings`() {
        // The document migration drops use_dns_object / dns_object on every write;
        // a bridge key that writes them would silently revert and trigger a reload.
        assertEquals(false, Settings.has("useDnsObject"))
        assertEquals(false, Settings.has("dnsObject"))
        assertEquals(null, Settings.applyFor("useDnsObject"))
        assertEquals(null, Settings.applyFor("dnsObject"))
    }
}
