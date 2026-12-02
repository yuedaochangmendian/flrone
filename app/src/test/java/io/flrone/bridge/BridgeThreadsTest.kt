package io.flrone.bridge

import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withContext
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * WS-P2-05: the two bounded workers that keep disk-backed dashboard snapshots
 * and bulk codec work off the platform thread. Both are single-threaded, so a
 * burst of samples/feeds reaches the pump in submission order.
 */
class BridgeThreadsTest {

    @Test
    fun `ui and bulk workers are off the calling thread and ordered`() = runBlocking {
        val caller = Thread.currentThread().name
        for (worker in listOf(BridgeThreads.uiWire, BridgeThreads.bulkWire)) {
            val seen = ArrayList<Pair<Int, String>>()
            repeat(24) { index ->
                withContext(worker) { seen.add(index to Thread.currentThread().name) }
            }
            assertEquals((0 until 24).toList(), seen.map { it.first })
            assertFalse("worker ran on the caller: $caller", seen.all { it.second == caller })
            assertTrue(
                "a worker looks like a platform main thread: ${seen.first().second}",
                seen.all { (_, name) ->
                    val lower = name.lowercase()
                    lower != "main" && !lower.contains("main-looper") &&
                        name.contains("DefaultDispatcher-worker")
                },
            )
            // limitedParallelism(1) promises serialization, not a pinned OS
            // thread name: the pool may replace the thread between dispatches.
        }
    }
}
