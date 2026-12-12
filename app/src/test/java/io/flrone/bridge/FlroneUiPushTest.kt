package io.flrone.bridge

import io.flrone.model.DashboardState
import io.flrone.model.FlroneStatus
import io.flrone.model.FlroneUiState
import io.flrone.model.MemoryInfo
import io.flrone.model.ProfileInfo
import io.flrone.model.Traffic
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The 1 Hz push split (P1-1): a rates tick with no state move must not rebuild the dashboard wire,
 * a real state move must always rebuild it, and memory must still reach the UI after leaving the
 * per-second `rates` map.
 *
 * `pushState` used to build the whole dashboard (a settings point-query snapshot plus a structural
 * compare) on every call, i.e. on the state collector *and* on the 1 s rates tick. These tests pin
 * the pure decision the bridge now makes so a device is not needed to catch a regression.
 */
class FlroneUiPushTest {

    private fun state(
        running: Boolean = false,
        transitioning: Boolean = false,
        startedAt: Long? = null,
        profileId: Long? = null,
        mode: String = "rule",
        memory: Long? = null,
        uploadRate: Long = 0,
        downloadRate: Long = 0,
        uploadTotal: Long = 0,
        downloadTotal: Long = 0,
    ): FlroneUiState = FlroneUiState(
        dashboard = DashboardState(
            status = FlroneStatus(running = running, transitioning = transitioning, startedAt = startedAt),
            traffic = Traffic(
                uploadRate = uploadRate,
                downloadRate = downloadRate,
                uploadTotal = uploadTotal,
                downloadTotal = downloadTotal,
            ),
            mode = mode,
            profile = profileId?.let { ProfileInfo(id = it, name = "profile $it") },
            memory = memory?.let { MemoryInfo(inUse = it, total = 1_000) },
        ),
    )

    private fun key(state: FlroneUiState, revision: Long = 7): String =
        FlroneUiPush.dashboardStateKey(state, revision)

    @Test
    fun `an unchanged state does not rebuild the dashboard on a rates tick`() {
        val s = state(running = true, memory = 64, uploadRate = 1, downloadRate = 2)
        val current = key(s)
        assertFalse(
            "a rates tick with no state move must skip the dashboard build",
            FlroneUiPush.shouldBuildDashboard(current, current),
        )
        // The rates map is still produced for the tick that skips the dashboard.
        assertEquals(mapOf<String, Any?>("upload" to 1L, "download" to 2L), FlroneUiPush.rates(s))
    }

    @Test
    fun `the first push and every state move rebuild the dashboard`() {
        val base = state(running = false, mode = "rule", profileId = 3, memory = 100, uploadTotal = 10)
        assertTrue("no baseline yet", FlroneUiPush.shouldBuildDashboard(null, key(base)))

        val movedStates = listOf(
            "status" to base.copy(dashboard = base.dashboard.copy(status = base.dashboard.status.copy(running = true))),
            "profile" to base.copy(dashboard = base.dashboard.copy(profile = ProfileInfo(id = 4, name = "other"))),
            "mode" to base.copy(dashboard = base.dashboard.copy(mode = "global")),
            "memory" to base.copy(dashboard = base.dashboard.copy(memory = MemoryInfo(inUse = 200, total = 1_000))),
            "total" to base.copy(dashboard = base.dashboard.copy(traffic = base.dashboard.traffic.copy(uploadTotal = 11))),
        )
        movedStates.forEach { (name, moved) ->
            assertTrue(
                "a $name move must rebuild the dashboard",
                FlroneUiPush.shouldBuildDashboard(key(base), key(moved)),
            )
        }
        // The catalog revision is part of the state half too.
        assertTrue(FlroneUiPush.shouldBuildDashboard(key(base, revision = 7), key(base, revision = 8)))
    }

    @Test
    fun `memory still updates through the dashboard after leaving rates`() {
        val before = state(memory = 100)
        val after = state(memory = 260)
        assertNotEquals("a memory move changes the rebuild key", key(before), key(after))
        assertTrue(FlroneUiPush.shouldBuildDashboard(key(before), key(after)))
        assertEquals(260L, FlroneUiPush.dashboardMemory(after))
    }

    @Test
    fun `rates no longer carries memoryBytes`() {
        val rates = FlroneUiPush.rates(state(memory = 999, uploadRate = 5, downloadRate = 6))
        assertEquals(setOf<String>("upload", "download"), rates.keys)
        assertFalse(rates.containsKey("memoryBytes"))
    }

    @Test
    fun `wire key halves move only with their own fields`() {
        val base = state(running = true, mode = "rule", memory = 10, uploadRate = 1, downloadRate = 2, uploadTotal = 3)

        // A rates/total move leaves the state half alone; a state move leaves the traffic half alone.
        val ratesMoved = base.copy(dashboard = base.dashboard.copy(
            traffic = base.dashboard.traffic.copy(uploadRate = 9, downloadRate = 8),
        ))
        assertEquals(FlroneUiPush.stateKey(base, 1), FlroneUiPush.stateKey(ratesMoved, 1))
        assertNotEquals(FlroneUiPush.trafficKey(base), FlroneUiPush.trafficKey(ratesMoved))

        val stateMoved = base.copy(dashboard = base.dashboard.copy(memory = MemoryInfo(inUse = 99, total = 1_000)))
        assertNotEquals(FlroneUiPush.stateKey(base, 1), FlroneUiPush.stateKey(stateMoved, 1))
        assertEquals(FlroneUiPush.trafficKey(base), FlroneUiPush.trafficKey(stateMoved))
    }

    @Test
    fun `a display latency move rebuilds the dashboard without a catalog reload`() {
        // P0-2: the status card's show-only measurement rides the dashboard state, so a new
        // number must move the state key (push + rebuild) while the catalog revision stays put.
        val base = state(running = true, memory = 10)
        val measured = base.copy(dashboard = base.dashboard.copy(displayLatency = 11L to (85 to 1_000L)))
        assertNotEquals(FlroneUiPush.stateKey(base, 1), FlroneUiPush.stateKey(measured, 1))
        assertTrue(FlroneUiPush.shouldBuildDashboard(key(base), key(measured)))
        assertEquals(FlroneUiPush.trafficKey(base), FlroneUiPush.trafficKey(measured))
        // Clearing the overlay (a stop/route move) is a state move too.
        assertNotEquals(FlroneUiPush.stateKey(measured, 1), FlroneUiPush.stateKey(base, 1))
    }

    @Test
    fun `the newer measurement wins between the display overlay and the catalog`() {
        // A display run measured after the stored value serves the display number.
        assertEquals(85 to 1_000L, FlroneUiPush.selectedLatency(85 to 1_000L, 120, 500L))
        // A storing test measured after the overlay wins — the pre.57 regression was the
        // overlay outranking the catalog forever, so the card never caught up with the
        // Proxy page.
        assertEquals(120 to 1_500L, FlroneUiPush.selectedLatency(85 to 1_000L, 120, 1_500L))
        // Equal stamps: the stored value is authoritative.
        assertEquals(120 to 1_000L, FlroneUiPush.selectedLatency(85 to 1_000L, 120, 1_000L))
        // ProxyEntity.recordLatency stores only whole seconds. A later manual result
        // in the same second must not lose to the extra digits in a display timestamp.
        assertEquals(95 to 9_000L, FlroneUiPush.selectedLatency(85 to 9_482L, 95, 9_000L))
        assertEquals(85 to 9_482L, FlroneUiPush.selectedLatency(85 to 9_482L, 95, 8_000L))
        // No overlay: the catalog alone.
        assertEquals(120 to 1_000L, FlroneUiPush.selectedLatency(null, 120, 1_000L))
        // An untested node (testedAt 0) never outranks a fresh display measurement.
        assertEquals(85 to 1_000L, FlroneUiPush.selectedLatency(85 to 1_000L, 0, 0L))
        // Nothing measured at all.
        assertEquals(null to null, FlroneUiPush.selectedLatency(null, null, null))
    }
}
