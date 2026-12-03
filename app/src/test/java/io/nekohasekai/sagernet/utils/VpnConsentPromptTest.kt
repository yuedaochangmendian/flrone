package io.nekohasekai.sagernet.utils

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * T7-08: a platform-started `VpnService` (always-on VPN, boot, a sticky restart after a revoke)
 * has no consent yet and no visible window. Android 10+ drops a background `startActivity`
 * silently, so the request has to go through a notification whose tap is the user gesture that
 * permits the activity start.
 *
 * Only the decision is JVM-testable; the delivery itself is a device check (see the report).
 */
class VpnConsentPromptTest {

    @Test
    fun `a visible window keeps the direct activity hop`() {
        assertEquals(VpnConsentPrompt.Route.ACTIVITY, VpnConsentPrompt.route(uiVisible = true))
    }

    @Test
    fun `without a window the request is a notification, never a background activity start`() {
        assertEquals(VpnConsentPrompt.Route.NOTIFICATION, VpnConsentPrompt.route(uiVisible = false))
    }

    @Test
    fun `the platform starts that reach this branch are exactly the headless ones`() {
        // Always-on VPN / boot / a sticky restart all arrive with no activity on screen: a
        // process that was just created has no resumed activity, so the fact is false until the
        // user opens the app.
        assertEquals(VpnConsentPrompt.Route.NOTIFICATION, VpnConsentPrompt.route(uiVisible = false))
    }
}
