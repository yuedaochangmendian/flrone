package io.nekohasekai.sagernet.database.preference

import io.flrone.testing.TestSeams
import io.nekohasekai.sagernet.database.SettingsJsonStore
import java.io.File
import org.json.JSONArray
import org.json.JSONObject
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test

/**
 * [SettingsStore] over the settings documents (ADR 0006 stage C2b): the document is the
 * only store — Room's table is gone — and an unmounted store fails loudly instead of
 * answering defaults.
 */
class SettingsStoreTest {

    private lateinit var dir: File

    @get:Rule
    val seams = TestSeams()

    @Before
    fun setUp() {
        dir = File.createTempFile("settings-store", "").let { probe ->
            probe.delete()
            probe.mkdirs()
            probe
        }
        SettingsJsonStore.logger = { _, _ -> }
        SettingsJsonStore.directory = dir
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    private fun store() = SettingsStore { null }

    @Test
    fun `writes land in the document`() {
        val store = store()
        store.putBoolean("mounted", true)
        store.putInt("port", 1080)
        store.putStringList("list", listOf("a", "b"))

        assertEquals("true", SettingsJsonStore.get("mounted"))
        assertEquals("1080", SettingsJsonStore.get("port"))

        // The typed getters read the same document back.
        assertEquals(true, store.getBoolean("mounted"))
        assertEquals(1080, store.getInt("port"))
        assertEquals(listOf("a", "b"), store.getStringList("list"))
    }

    @Test
    fun `reads come from the document`() {
        SettingsJsonStore.put("port", "2")
        assertEquals(2, store().getInt("port"))
    }

    @Test
    fun `all, putAll, remove and reset route to the document`() {
        val store = store()
        store.putAll(mapOf("a" to "1", "b" to "2"))
        assertEquals(mapOf("a" to "1", "b" to "2"), store.all())

        store.remove("a")
        assertNull(store.getRaw("a"))

        store.reset()
        assertTrue(store.all().isEmpty())
    }

    @Test
    fun `an unmounted store fails loudly instead of answering defaults`() {
        SettingsJsonStore.directory = null
        val store = store()

        val read = runCatching { store.getString("a") }.exceptionOrNull()
        assertTrue("a read on an unmounted store must throw: $read", read is IllegalStateException)
        assertTrue(
            "the message must name the mount: ${read?.message}",
            read?.message?.contains("not mounted") == true,
        )

        listOf(
            { store.all() },
            { store.putString("b", "2") },
            { store.putAll(mapOf("c" to "3")) },
            { store.remove("a") },
            { store.reset() },
        ).forEach { write ->
            val failure = runCatching { write() }.exceptionOrNull()
            assertTrue("a write on an unmounted store must throw: $failure", failure is IllegalStateException)
        }
    }

    @Test
    fun `a second store instance sees an external write`() {
        val first = store()
        first.putString("shared", "one")
        assertEquals("one", first.getString("shared"))

        // Another process rewrites the document in the same envelope (a restore does exactly
        // this); the second instance must answer the file, not a snapshot of the first read.
        val array = JSONArray().put(JSONObject().put("key", "shared").put("value", "two-two-two"))
        File(dir, "settings.json").writeText(
            JSONObject().apply {
                put("version", 1)
                put("name", "settings")
                put("written", true)
                put("rows", array)
            }.toString(),
        )
        assertEquals("two-two-two", store().getString("shared"))
    }

    // KB-07/T7-07: a fact stored as several keys is one document write, and every key's listeners
    // still fire. Writing key by key rewrote and fsynced settings.json once per key on the thread
    // that triggered the change (the notification/tile broadcast's main looper).

    @Test
    fun `withBatch commits every write as one document write and notifies changed rows`() {
        val store = store()
        store.putString("seed", "1")
        val seen = mutableListOf<String>()
        store.registerChangeListener(object : OnPreferenceDataStoreChangeListener {
            override fun onPreferenceDataStoreChanged(store: androidx.preference.PreferenceDataStore, key: String) {
                seen += key
            }
        })
        SettingsJsonStore.resetWriteCount()

        val result = store.withBatch {
            store.putString("a", "1")
            store.putString("b", "2")
            store.remove("seed")
            // Reads inside the batch see its own pending edits.
            assertEquals("1", store.getString("a"))
            assertNull(store.getString("seed"))
            "done"
        }

        assertEquals("done", result)
        assertEquals(1L, SettingsJsonStore.writes)
        assertEquals(listOf("a", "b", "seed"), seen)
        assertEquals("1", store.getString("a"))
        assertEquals("2", store.getString("b"))
        assertNull(store.getString("seed"))
    }

    @Test
    fun `withBatch onlyIfAbsent keeps a value the document already stores`() {
        val store = store()
        store.putString("a", "native")
        SettingsJsonStore.resetWriteCount()

        store.withBatch(onlyIfAbsent = true) {
            store.putString("a", "overlay")
            store.putString("b", "new")
        }

        assertEquals("native", store.getString("a"))
        assertEquals("new", store.getString("b"))
        assertEquals(1L, SettingsJsonStore.writes)
    }

    @Test
    fun `a nested batch joins the outer transaction`() {
        val store = store()
        store.putString("seed", "1")
        SettingsJsonStore.resetWriteCount()

        store.withBatch {
            store.putString("a", "1")
            store.withBatch {
                store.putString("b", "2")
            }
            // The inner call must not have committed yet.
            assertEquals(0L, SettingsJsonStore.writes)
        }

        assertEquals(1L, SettingsJsonStore.writes)
        assertEquals("1", store.getString("a"))
        assertEquals("2", store.getString("b"))
    }

    @Test
    fun `putAllAndNotify writes the document once and notifies every key`() {
        val store = store()
        // Seed the documents first so the first-access write is not part of the count.
        store.putString("seed", "1")
        val seen = mutableListOf<String>()
        store.registerChangeListener(object : OnPreferenceDataStoreChangeListener {
            override fun onPreferenceDataStoreChanged(store: androidx.preference.PreferenceDataStore, key: String) {
                seen += key
            }
        })
        SettingsJsonStore.resetWriteCount()

        store.putAllAndNotify(mapOf("profile_id" to "7", "profile_current" to "7"))

        assertEquals(1L, SettingsJsonStore.writes)
        assertEquals(listOf("profile_id", "profile_current"), seen)
        assertEquals("7", store.getString("profile_id"))
        assertEquals("7", store.getString("profile_current"))
    }

    @Test
    fun `putAll stays silent and putAllAndNotify is the batching middle ground`() {
        val store = store()
        store.putString("seed", "1")
        val seen = mutableListOf<String>()
        store.registerChangeListener(object : OnPreferenceDataStoreChangeListener {
            override fun onPreferenceDataStoreChanged(store: androidx.preference.PreferenceDataStore, key: String) {
                seen += key
            }
        })

        // The bulk path is for restores: one write, no listeners.
        SettingsJsonStore.resetWriteCount()
        store.putAll(mapOf("a" to "1", "b" to "2"))
        assertEquals(1L, SettingsJsonStore.writes)
        assertTrue("putAll must not notify: $seen", seen.isEmpty())

        // Two separate puts are two writes — the cost the batching caller avoids.
        SettingsJsonStore.resetWriteCount()
        store.putString("c", "3")
        store.putString("d", "4")
        assertEquals(2L, SettingsJsonStore.writes)

        // An empty batch is not a write and not a notification.
        SettingsJsonStore.resetWriteCount()
        seen.clear()
        store.putAllAndNotify(emptyMap())
        assertEquals(0L, SettingsJsonStore.writes)
        assertTrue(seen.isEmpty())
    }
}
