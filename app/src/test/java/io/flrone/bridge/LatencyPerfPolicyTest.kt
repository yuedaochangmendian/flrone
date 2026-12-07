package io.flrone.bridge

import io.nekohasekai.sagernet.bg.test.MAX_PARALLEL_PROBES
import io.nekohasekai.sagernet.bg.test.MAX_PARALLEL_PROBES_LOW_RAM
import io.nekohasekai.sagernet.bg.test.maxParallelProbes
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The pure performance policies behind the latency-test chain.
 *
 * These are JVM tests on purpose: Android's device-memory flag and the live catalog are unavailable here, but the
 * timeout floor, probe-concurrency choice and refresh-batch boundary are decisions that must not drift back to the
 * slower values.
 */
class LatencyPerfPolicyTest {

    @Test
    fun `timeout floor lifts the default without overriding a larger user setting`() {
        assertEquals(8_000, effectiveUrlTestTimeoutMs(0))
        assertEquals(8_000, effectiveUrlTestTimeoutMs(3_000))
        assertEquals(8_000, effectiveUrlTestTimeoutMs(4_999))
        assertEquals(8_000, effectiveUrlTestTimeoutMs(URL_TEST_TIMEOUT_FLOOR_MS))
        assertEquals(12_000, effectiveUrlTestTimeoutMs(12_000))
    }

    @Test
    fun `probe concurrency follows the device memory class`() {
        assertEquals(MAX_PARALLEL_PROBES, maxParallelProbes(lowRamDevice = false))
        assertEquals(MAX_PARALLEL_PROBES_LOW_RAM, maxParallelProbes(lowRamDevice = true))
        assertEquals(4, maxParallelProbes(lowRamDevice = false))
        assertEquals(3, maxParallelProbes(lowRamDevice = true))
    }

    @Test
    fun `catalog refreshes merge on result batch boundaries`() {
        // The first observation of fewer than one batch does not repaint the catalog.
        assertFalse(shouldRefreshTestResults(previousDone = -1, currentDone = 5, running = true))
        assertFalse(shouldRefreshTestResults(previousDone = 0, currentDone = 9, running = true))

        // Each completed batch gets one refresh; later changes inside a batch stay dirty under the debouncer.
        assertTrue(shouldRefreshTestResults(previousDone = -1, currentDone = 10, running = true))
        assertTrue(shouldRefreshTestResults(previousDone = 0, currentDone = 10, running = true))
        assertFalse(shouldRefreshTestResults(previousDone = 10, currentDone = 11, running = true))
        assertTrue(shouldRefreshTestResults(previousDone = 10, currentDone = 20, running = true))
        assertTrue(shouldRefreshTestResults(previousDone = 20, currentDone = 30, running = true))

        // A custom batch size is honored, and a finished session always asks for the final refresh.
        assertTrue(
            shouldRefreshTestResults(previousDone = 0, currentDone = 2, running = true, batchSize = 2)
        )
        assertFalse(
            shouldRefreshTestResults(previousDone = 2, currentDone = 3, running = true, batchSize = 2)
        )
        assertTrue(shouldRefreshTestResults(previousDone = 0, currentDone = 0, running = false))
        assertTrue(shouldRefreshTestResults(previousDone = 7, currentDone = 7, running = false))
    }
}
