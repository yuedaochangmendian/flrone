package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.io.IOException

class FlroneStartSnapshotTest {

    private lateinit var dir: File
    private lateinit var store: FlroneStartSnapshotStore
    private lateinit var originalMove: DocumentAtomicWrite.Move
    private val coreConfig = """{"inbounds":[],"secret":"do-not-log"}"""

    @Before
    fun setUp() {
        dir = File.createTempFile("start-snapshot", "").let {
            it.delete(); it.mkdirs(); it
        }
        store = FlroneStartSnapshotStore(dir)
        originalMove = DocumentAtomicWrite.move
    }

    @After
    fun tearDown() {
        DocumentAtomicWrite.move = originalMove
        dir.deleteRecursively()
    }

    private fun snapshot(
        config: String = coreConfig,
        identity: String = "profile=7|route=default",
        createdAt: Long = 1_700_000_000_000L,
        version: Int = FlroneStartSnapshot.SCHEMA_VERSION,
    ) = FlroneStartSnapshot(config, identity, createdAt, version)

    @Test
    fun `serialize and parse round-trip the exact config and identity`() {
        val record = snapshot()
        val raw = FlroneStartSnapshot.serialize(
            record.coreConfig, record.identity, record.createdAt, record.schemaVersion,
        )!!
        assertEquals(record, FlroneStartSnapshot.parse(raw))
        assertFalse(raw.contains("do-not-log-not-in-the-record"))
    }

    @Test
    fun `serialize rejects an empty config or identity`() {
        assertNull(FlroneStartSnapshot.serialize("", "identity", 1L))
        assertNull(FlroneStartSnapshot.serialize(coreConfig, "", 1L))
    }

    @Test
    fun `parse tolerates null, blank, broken JSON and unknown schema`() {
        assertNull(FlroneStartSnapshot.parse(null))
        assertNull(FlroneStartSnapshot.parse(""))
        assertNull(FlroneStartSnapshot.parse("{not json"))
        assertNull(FlroneStartSnapshot.parse("""{"schemaVersion":99,"coreConfig":"{}","identity":"x"}"""))
        assertNull(FlroneStartSnapshot.parse("""{"schemaVersion":1,"coreConfig":"","identity":"x"}"""))
        assertNull(FlroneStartSnapshot.parse("""{"schemaVersion":1,"coreConfig":"{}","identity":""}"""))
    }

    @Test
    fun `read is null for a missing or corrupt file`() {
        assertNull(store.read())
        store.target.writeText("{broken")
        assertNull(store.read())
        store.target.writeText("""{"schemaVersion":1,"coreConfig":"{}","identity":"x"}""")
        assertNotNull(store.read())
    }

    @Test
    fun `write replaces the target atomically and leaves no temp files`() {
        assertTrue(store.write(snapshot()))
        assertEquals(coreConfig, store.read()!!.coreConfig)
        assertTrue(store.write(snapshot(identity = "profile=8")))
        assertEquals("profile=8", store.read()!!.identity)
        assertFalse(dir.listFiles()!!.any { it.name.endsWith(".tmp") })
    }

    @Test
    fun `a failed atomic write keeps the previous record intact`() {
        assertTrue(store.write(snapshot()))
        val before = store.target.readText()
        DocumentAtomicWrite.move = DocumentAtomicWrite.Move { _, _ -> throw IOException("simulated") }
        assertFalse(store.write(snapshot(identity = "profile=9")))
        assertEquals(before, store.target.readText())
        assertFalse(dir.listFiles()!!.any { it.name.endsWith(".tmp") })
    }

    @Test
    fun `staleness is decided by identity, not by age`() {
        assertTrue(store.write(snapshot(createdAt = 1L)))
        assertTrue(store.isCurrent("profile=7|route=default"))
        assertFalse(store.isCurrent("profile=8|route=default"))
        // An old timestamp is not stale on its own.
        assertTrue(store.isCurrent("profile=7|route=default"))
    }

    @Test
    fun `clear removes a record and is idempotent`() {
        assertTrue(store.write(snapshot()))
        store.clear()
        assertNull(store.read())
        store.clear()
        assertNull(store.read())
    }

    @Test
    fun `file name is pinned for the integration seam`() {
        assertEquals("flrone_start_snapshot.json", FlroneStartSnapshot.FILE_NAME)
    }
}
