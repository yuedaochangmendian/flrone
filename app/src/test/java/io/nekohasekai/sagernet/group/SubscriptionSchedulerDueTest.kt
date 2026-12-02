// The pure half of the missed-update catch-up (Bettbox's
// `checkAndUpdateMissedProfiles`): which subscriptions the UI should refresh
// when it comes back. No Android state — the group list, settings and clock are
// all injected.

package io.nekohasekai.sagernet.group

import io.nekohasekai.sagernet.database.ProxyGroup
import io.nekohasekai.sagernet.database.SubUserInfo
import io.nekohasekai.sagernet.database.SubscriptionOptions
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SubscriptionSchedulerDueTest {

    private val now = 1_700_000_000L
    private val oneDayMinutes = 1_440
    private val oneDaySeconds = 24 * 3_600L

    private fun group(
        id: Long,
        url: String = "https://example.test/sub",
        lastUpdate: Long = 0L,
        options: SubscriptionOptions = SubscriptionOptions(),
        metadata: SubUserInfo = SubUserInfo(),
        archive: Boolean = false,
        skip: Boolean = false,
    ) = ProxyGroup(
        id = id,
        url = url,
        archive = archive,
        skipAutoUpdate = skip,
        subLastUpdate = lastUpdate,
        subOptions = options,
        subMetadata = metadata,
    )

    private fun due(
        groups: List<ProxyGroup>,
        global: Int = oneDayMinutes,
        respectServer: Boolean = true,
    ) = SubscriptionScheduler.dueGroups(groups, now, global, respectServer)

    @Test
    fun `a subscription that was never updated is due immediately`() {
        assertEquals(listOf(1L), due(listOf(group(1))))
    }

    @Test
    fun `a subscription inside its interval is not due`() {
        val recent = group(1, lastUpdate = now - 600)
        assertTrue(due(listOf(recent)).isEmpty())
    }

    @Test
    fun `the minute grace keeps a just-expired subscription out`() {
        val expired = group(1, lastUpdate = now - oneDaySeconds - 30)
        assertTrue(due(listOf(expired)).isEmpty())
    }

    @Test
    fun `a subscription past its interval and grace is due`() {
        val stale = group(1, lastUpdate = now - oneDaySeconds - 61)
        assertEquals(listOf(1L), due(listOf(stale)))
    }

    @Test
    fun `a future last update is not due after a clock rollback`() {
        val future = group(1, lastUpdate = now + 3_600)
        assertTrue(due(listOf(future)).isEmpty())
    }

    @Test
    fun `local groups are never due`() {
        assertTrue(due(listOf(group(1, url = ""))).isEmpty())
    }

    @Test
    fun `archived and opt-out groups are never due`() {
        assertTrue(due(listOf(group(1, archive = true), group(2, skip = true))).isEmpty())
    }

    @Test
    fun `nothing is due while the global automatic update is off`() {
        assertTrue(due(listOf(group(1)), global = SubscriptionScheduler.MIN_INTERVAL_MINUTES - 1).isEmpty())
    }

    @Test
    fun `the group interval overrides the global one`() {
        val hourly = group(
            1,
            lastUpdate = now - 3_661,
            options = SubscriptionOptions(updateInterval = 60),
        )
        assertEquals(listOf(1L), due(listOf(hourly)))
        val insideHour = hourly.copy(subLastUpdate = now - 3_630)
        assertTrue(due(listOf(insideHour)).isEmpty())
    }

    @Test
    fun `the server interval wins while it is respected`() {
        val serverDriven = group(
            1,
            lastUpdate = now - 3_600,
            options = SubscriptionOptions(updateInterval = 30),
            metadata = SubUserInfo(valid = true, serverInterval = 2),
        )
        // serverInterval = 2 h; one hour has passed, so it is not due.
        assertTrue(due(listOf(serverDriven)).isEmpty())
        // Respecting it off falls back to the group's 30-minute interval.
        assertEquals(listOf(1L), due(listOf(serverDriven), respectServer = false))
    }

    @Test
    fun `the selection keeps tab order and skips groups that are not subscriptions`() {
        val groups = listOf(
            group(3, lastUpdate = now - 3 * oneDaySeconds),
            group(4, url = ""),
            group(5),
        )
        assertEquals(listOf(3L, 5L), due(groups))
    }
}
