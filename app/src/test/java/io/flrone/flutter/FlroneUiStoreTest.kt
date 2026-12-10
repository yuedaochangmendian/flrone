package io.flrone.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * KB-09: the UI documents' read-modify-write is serialised inside one process.
 *
 * The store is driven through the [UiDocumentStore] seam with a slow fake document
 * (10 ms per read and per write): without the store's lock eight concurrent
 * writers all read the old document and the last write drops the other seven
 * updates. The fake records the highest number of overlapping storage
 * operations, so "reads and writes never interleave" is an explicit assertion,
 * not a timing accident.
 */
class FlroneUiStoreTest {

    private class SlowDocumentStore : UiDocumentStore {
        private val values = ConcurrentHashMap<String, String>()
        private val inFlight = AtomicInteger()
        private val peak = AtomicInteger()

        /** The highest number of concurrent get/apply calls observed. */
        val maxInFlight: Int get() = peak.get()

        private fun <T> measuring(block: () -> T): T {
            val concurrent = inFlight.incrementAndGet()
            peak.accumulateAndGet(concurrent) { current, next -> maxOf(current, next) }
            try {
                Thread.sleep(10)
                return block()
            } finally {
                inFlight.decrementAndGet()
            }
        }

        override fun get(key: String): String? = measuring { values[key] }

        override fun apply(edits: Map<String, String?>, synchronous: Boolean): Boolean = measuring {
            edits.forEach { (key, value) ->
                if (value == null) values.remove(key) else values[key] = value
            }
            true
        }
    }

    private fun concurrently(
        writers: Int,
        block: (index: Int) -> Unit,
    ): List<Throwable> {
        val start = CountDownLatch(1)
        val done = CountDownLatch(writers)
        val failures = CopyOnWriteArrayList<Throwable>()
        repeat(writers) { index ->
            Thread({
                start.await()
                try {
                    block(index)
                } catch (failure: Throwable) {
                    failures.add(failure)
                } finally {
                    done.countDown()
                }
            }, "ui-store-writer-$index").start()
        }
        start.countDown()
        assertTrue("the writers did not finish", done.await(20, TimeUnit.SECONDS))
        return failures
    }

    @Test
    fun `concurrent preference merges keep every update`() {
        val documents = SlowDocumentStore()
        val store = FlroneUiStore(documents)

        val writers = 8
        val failures = concurrently(writers) { index ->
            store.writePreferences(mapOf("k$index" to index))
        }

        assertTrue("writers threw: $failures", failures.isEmpty())
        val merged = store.readPreferences()
        for (index in 0 until writers) {
            assertEquals(
                "writer $index's key was dropped by a concurrent merge",
                index,
                (merged["k$index"] as? Number)?.toInt(),
            )
        }
        assertEquals(
            "two storage operations ran at once; the read-modify-write lock is missing",
            1,
            documents.maxInFlight,
        )
    }

    @Test
    fun `updateMap serialises concurrent merges of one document`() {
        val documents = SlowDocumentStore()
        val store = FlroneUiStore(documents)
        store.writeMap(FlroneUiStore.QUALITY_KEY, mapOf("n" to 0))

        val threads = 6
        val perThread = 5
        val failures = concurrently(threads) {
            repeat(perThread) {
                store.updateMap(FlroneUiStore.QUALITY_KEY) { merged ->
                    merged["n"] = ((merged["n"] as? Number)?.toInt() ?: 0) + 1
                }
            }
        }

        assertTrue("writers threw: $failures", failures.isEmpty())
        assertEquals(
            "a concurrent read-modify-write lost an increment",
            threads * perThread,
            (store.readMap(FlroneUiStore.QUALITY_KEY)["n"] as? Number)?.toInt(),
        )
        assertEquals(1, documents.maxInFlight)
    }

    @Test
    fun `writePreferences merges with what is already stored and removes null keys`() {
        val store = FlroneUiStore(SlowDocumentStore())
        store.writePreferences(mapOf("a" to 1, "b" to "two"))
        val answer = store.writePreferences(mapOf("b" to null, "c" to true))

        assertEquals(mapOf("a" to 1, "c" to true), answer)
        assertEquals(mapOf("a" to 1, "c" to true), store.readPreferences())
    }

    @Test
    fun `the restore rollback writes the three documents in one transaction`() {
        val documents = object : UiDocumentStore {
            val stored = ConcurrentHashMap<String, String>()
            var transactions = 0

            override fun get(key: String): String? = stored[key]

            override fun apply(edits: Map<String, String?>, synchronous: Boolean): Boolean {
                transactions++
                assertTrue("the rollback must be synchronous", synchronous)
                assertEquals("all three documents belong to one transaction", 3, edits.size)
                edits.forEach { (key, value) -> if (value == null) stored.remove(key) else stored[key] = value }
                return true
            }
        }
        val store = FlroneUiStore(documents)
        val result = store.restoreUiDocSet(
            mapOf(
                "uiPreferences" to """{"theme":"dark"}""",
                "uiSettings" to """{"a":1}""",
                "uiQuality" to null,
            ),
        )

        assertEquals(1, documents.transactions)
        assertEquals("The previous UI documents were restored.", result.note)
        assertEquals(mapOf("theme" to "dark"), result.restored)
        // The null argument removes the quality document; the other two carry
        // their restored text.
        assertEquals(
            setOf(FlroneUiStore.PREFERENCES_KEY, FlroneUiStore.SETTINGS_KEY),
            documents.stored.keys,
        )
    }

    @Test
    fun `every preference write mirrors the merged capture verdict`() {
        val seen = mutableListOf<Any?>()
        val store = FlroneUiStore(
            SlowDocumentStore(),
            applyLogCapture = { seen.add(it) },
        )
        store.writePreferences(mapOf("openLogs" to true))
        store.writePreferences(mapOf("theme" to "dark"))
        // A write that removes the key mirrors the merged absence (off), not the
        // previous on: a restore must not leave capture running.
        store.writePreferences(mapOf("openLogs" to null))

        assertEquals(listOf<Any?>(true, true, null), seen)
    }
}
