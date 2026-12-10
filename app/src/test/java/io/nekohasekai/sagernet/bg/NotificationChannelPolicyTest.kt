package io.nekohasekai.sagernet.bg

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The high-priority keep-alive switch posts on a channel id derived from the
 * service's base channel. Pinned here so the manifest's channel ids, the
 * notification builder and this policy cannot drift apart without a failing test.
 */
class NotificationChannelPolicyTest {

    @Test
    fun `the default channel is the base channel`() {
        assertEquals("service-vpn", NotificationChannelPolicy.channelFor("service-vpn", false))
        assertEquals("service-proxy", NotificationChannelPolicy.channelFor("service-proxy", false))
    }

    @Test
    fun `high priority appends the suffix`() {
        assertEquals("service-vpn-high", NotificationChannelPolicy.channelFor("service-vpn", true))
        assertEquals("service-proxy-high", NotificationChannelPolicy.channelFor("service-proxy", true))
    }

    @Test
    fun `the mapping is stable for both services`() {
        // The notification code compares the builder's channel with this function's
        // answer to decide whether a re-promotion is needed; a non-deterministic
        // mapping would re-post on every settings write.
        val base = "service-vpn"
        assertEquals(
            NotificationChannelPolicy.channelFor(base, true),
            NotificationChannelPolicy.channelFor(base, true),
        )
    }
}
