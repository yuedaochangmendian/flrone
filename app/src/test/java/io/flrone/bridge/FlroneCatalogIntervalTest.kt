package io.flrone.bridge

import io.nekohasekai.sagernet.database.ProxyGroup
import io.nekohasekai.sagernet.database.SubscriptionOptions
import org.junit.Assert.assertEquals
import org.junit.Test

/** The subscription card must not promise a cadence the scheduler will not run. */
class FlroneCatalogIntervalTest {

    private fun card(minutes: Int) = FlroneCatalog.profileOf(
        ProxyGroup(
            id = 1L,
            name = "sub",
            url = "https://example.test/sub",
            subOptions = SubscriptionOptions().apply { updateInterval = minutes },
        ),
        emptyList(),
        0L,
    )

    @Test
    fun `a Dart-accepted sub-floor interval is reported at the scheduler floor`() {
        // The Dart group editor validates >= 15 minutes and writes the value
        // verbatim into sub_options_json; SubscriptionScheduler.interval()
        // floors every automatic refresh at 30 minutes.
        assertEquals(30, card(15).interval)
        assertEquals(30, card(29).interval)
    }

    @Test
    fun `a normal interval and the auto default are unchanged`() {
        assertEquals(120, card(120).interval)
        assertEquals(0, card(0).interval)
    }
}
