package io.nekohasekai.sagernet.bg

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The shared running-state helper is the single place that turns a kernel
 * fact into a service state transition. These pin the three cases both bridges
 * and the native tile path rely on: a start waiting for the kernel is promoted,
 * a start that never held is stopped, and every other state is left alone.
 * No real Service, notification or Android looper is involved.
 */
class KernelRunningStateTest {

    private class Fixture(initial: BaseService.State) {
        var state = initial
        var kernelRunning = false
        var stops = 0
        val changes = mutableListOf<BaseService.State>()

        fun apply(running: Boolean) = KernelRunningState.apply(
            running,
            writeKernelRunning = { kernelRunning = it },
            readState = { state },
            changeState = { state = it; changes.add(it) },
            stop = { stops++ },
        )
    }

    @Test
    fun `a connecting service is promoted to connected`() {
        val f = Fixture(BaseService.State.Connecting)
        assertTrue(f.apply(true))
        assertTrue(f.kernelRunning)
        assertEquals(BaseService.State.Connected, f.state)
        assertEquals(listOf(BaseService.State.Connected), f.changes)
        assertEquals(0, f.stops)
    }

    @Test
    fun `a connecting service with no kernel is stopped`() {
        val f = Fixture(BaseService.State.Connecting)
        assertTrue(f.apply(false))
        assertFalse(f.kernelRunning)
        assertEquals(1, f.stops)
        assertTrue("stop is a transition, not a direct state write", f.changes.isEmpty())
        assertEquals(BaseService.State.Connecting, f.state)
    }

    @Test
    fun `an already connected service is not promoted again`() {
        val f = Fixture(BaseService.State.Connected)
        assertFalse(f.apply(true))
        assertTrue(f.kernelRunning)
        assertTrue(f.changes.isEmpty())
        assertEquals(0, f.stops)
    }

    @Test
    fun `a live tunnel's clear does not stop the service`() {
        val f = Fixture(BaseService.State.Connected)
        assertFalse(f.apply(false))
        assertFalse(f.kernelRunning)
        assertEquals(0, f.stops)
        assertTrue(f.changes.isEmpty())
    }

    @Test
    fun `stopping or stopped services are left alone`() {
        for (initial in listOf(BaseService.State.Stopping, BaseService.State.Stopped, BaseService.State.Idle)) {
            val f = Fixture(initial)
            assertFalse(f.apply(true))
            assertFalse(f.apply(false))
            assertEquals(initial, f.state)
            assertEquals(0, f.stops)
            assertTrue(f.changes.isEmpty())
        }
    }

    @Test
    fun `the bridge's markRunning reply waits for the posted promote`() {
        // P0-1: the driver emits Started right after state.markRunning returns, so the
        // reply must not outrun the main-looper promote. The wiring is pinned on the
        // production text (the suspend path needs FlroneKernel/DataStore, which a JVM
        // test does not have); the seam it waits on is the same postState the fire path uses.
        val state = io.flrone.testing.TestSource.text(
            "src/main/java/io/nekohasekai/sagernet/bg/KernelRunningState.kt",
        )
        val await = state.substringAfter("suspend fun markRunningAwait").substringBefore("/** The bounded wait")
        io.flrone.testing.TestSource.bounded(await, state, "KernelRunningState.markRunningAwait")
        assertTrue(
            "markRunningAwait must post the same apply(true) and resume only after it ran",
            await.contains("postState {") &&
                await.contains("apply(true)") &&
                await.indexOf("apply(true)") < await.indexOf("continuation.resume"),
        )
        assertTrue(
            "the wait must be bounded so a wedged looper cannot hold the start forever",
            await.contains("withTimeoutOrNull(STATE_LAND_TIMEOUT_MS)"),
        )
        val bridge = io.flrone.testing.TestSource.text(
            "src/main/java/io/flrone/flutter/FlronePlatformBridge.kt",
        )
        assertTrue(
            "state.markRunning must answer through the awaiting variant",
            bridge.contains("KernelRunningState.markRunningAwait(ids)"),
        )
    }
}
