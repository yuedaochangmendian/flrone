package io.flrone.bridge

import io.flrone.testing.TestSeams
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import io.nekohasekai.sagernet.database.SettingsJsonStore
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread

/**
 * The staged-table wire parser for the host restore (P14) and the settings/
 * markers document ops (ADR 0006 stage C2c2a).
 *
 * `_tableToMaps`/`_hostMarkers` send `{columns, rows}`; the first version of
 * this object parsed only a column-keyed row list, so every table arrived empty
 * and a restore reset the user's profiles/groups/routes before inserting
 * nothing. These tests pin the shape both sides actually exchange, and that a
 * malformed row fails loudly instead of being silently dropped.
 *
 * The document ops run against a temp [SettingsJsonStore] directory (the
 * document store is pure Kotlin + org.json, both available to JVM tests).
 */
class FlroneRoomSnapshotTest {

    private lateinit var directory: File

    @get:Rule
    val seams = TestSeams()

    @Before
    fun setUp() {
        directory = Files.createTempDirectory("settings-doc-").toFile()
        SettingsJsonStore.directory = directory
        SettingsJsonStore.reset()
        SettingsJsonStore.resetMarkers()
    }

    @After
    fun tearDown() {
        directory.deleteRecursively()
    }

    @Test
    fun `columns and rows decode into column-keyed maps`() {
        val wire = mapOf(
            "columns" to listOf("id", "type", "name", "gid"),
            "rows" to listOf(
                listOf(1L, "ss", "node-a", 7L),
                listOf(2L, "vmess", null, 7L),
            ),
        )
        val rows = FlroneRoomSnapshot.tableRows(wire)
        assertEquals(2, rows.size)
        assertEquals(1L, rows[0]["id"])
        assertEquals("ss", rows[0]["type"])
        assertEquals("node-a", rows[0]["name"])
        assertEquals(7L, rows[0]["gid"])
        assertEquals(null, rows[1]["name"])
    }

    @Test
    fun `an empty table map is an empty table`() {
        assertTrue(FlroneRoomSnapshot.tableRows(emptyMap<String, Any?>()).isEmpty())
        assertTrue(
            FlroneRoomSnapshot.tableRows(
                mapOf("columns" to listOf("id"), "rows" to emptyList<Any?>()),
            ).isEmpty(),
        )
    }

    @Test
    fun `a row that does not match the column list fails instead of being skipped`() {
        val wire = mapOf(
            "columns" to listOf("id", "name"),
            "rows" to listOf(listOf(1L)),
        )
        val failure = runCatching { FlroneRoomSnapshot.tableRows(wire) }.exceptionOrNull()
        assertTrue("a short row must throw", failure is IllegalStateException)
    }

    @Test
    fun `a missing columns key fails loudly`() {
        val failure = runCatching {
            FlroneRoomSnapshot.tableRows(mapOf("rows" to listOf(listOf(1L))))
        }.exceptionOrNull()
        assertTrue("a table without columns must throw", failure is IllegalStateException)
    }

    @Test
    fun `the legacy column-keyed list is still accepted`() {
        val rows = FlroneRoomSnapshot.tableRows(
            listOf(mapOf("id" to 1L, "name" to "node-a")),
        )
        assertEquals(1, rows.size)
        assertEquals("node-a", rows[0]["name"])
    }

    // -- backup.container whitelist (pure function; no Android API) -----------

    private fun allowed(sql: String) = FlroneRoomSnapshot.isAllowedSql(sql)

    @Test
    fun `the container handle is a rebuild target, not a read-only view`() {
        // C2c1: the transport has one handle kind — the backup's own container
        // file. The statement types the export/restore rebuild needs are allowed;
        // nothing else reaches SQLite.
        val ok = listOf(
            "CREATE TABLE IF NOT EXISTS t (id INTEGER PRIMARY KEY)",
            "CREATE INDEX IF NOT EXISTS ix ON t(id)",
            "INSERT INTO t (id) VALUES (1)",
            "DELETE FROM t",
            "UPDATE t SET id = 2",
            "DROP TABLE t",
            "ALTER TABLE t ADD COLUMN name TEXT",
            "PRAGMA defer_foreign_keys = ON",
            "PRAGMA table_info(`profiles`)",
            "SELECT * FROM t",
            "BEGIN IMMEDIATE",
            "COMMIT",
            "ROLLBACK",
        )
        ok.forEach { assertTrue("expected allowed: $it", allowed(it)) }
    }

    @Test
    fun `the container handle rejects statements outside the whitelist`() {
        assertFalse(allowed("ATTACH DATABASE '/x' AS x"))
        assertFalse(allowed("VACUUM"))
        assertFalse(allowed("CREATE TRIGGER tr AFTER INSERT ON t BEGIN SELECT 1; END"))
        assertFalse(allowed("PRAGMA writable_schema = ON"))
        assertFalse(allowed("DROP VIEW v"))
    }

    @Test
    fun `multi statements are rejected and a trailing semicolon is tolerated`() {
        assertTrue(allowed("SELECT * FROM t;"))
        assertTrue(allowed("  SELECT * FROM t ;  "))
        assertFalse(allowed("SELECT 1; DROP TABLE t"))
        assertFalse(allowed("SELECT 1;SELECT 2"))
        assertFalse(allowed("SELECT 1; PRAGMA writable_schema = ON"))
    }

    @Test
    fun `leading whitespace and comments do not hide the keyword or the semicolon`() {
        assertTrue(allowed("  -- leading line comment\n SELECT * FROM t"))
        assertTrue(allowed("/* block */ SELECT * FROM t"))
        assertTrue(allowed("/* a */ /* b */ SELECT * FROM t;"))
        // Semicolons inside string literals and comments are not separators.
        assertTrue(allowed("SELECT ';' AS semi FROM t"))
        assertTrue(allowed("SELECT 1 -- note; not a separator\n"))
        // A trailing comment after the semicolon must not smuggle a second statement.
        assertFalse(allowed("SELECT 1; /* x */ DROP TABLE t"))
    }

    // -- settings / markers document ops (C2c2a) ------------------------------

    private fun restore(
        hasSettings: Boolean,
        settings: Map<String, String>,
        fromAndroid: Boolean = true,
        restoredProfiles: Boolean = false,
        groups: List<Long>? = null,
        profiles: List<Long>? = null,
        routes: List<Long>? = null,
    ): List<String> {
        val args = HashMap<String, Any?>()
        args["hasSettings"] = hasSettings
        args["settings"] = settings
        args["fromAndroid"] = fromAndroid
        args["restoredProfiles"] = restoredProfiles
        if (groups != null) args["restoredGroupIds"] = groups
        if (profiles != null) args["restoredProfileIds"] = profiles
        if (routes != null) args["restoredRouteIds"] = routes
        val reply = FlroneRoomSnapshot.restoreSettings(args)
        @Suppress("UNCHECKED_CAST")
        return reply["warnings"] as List<String>
    }

    @Test
    fun `settings restore replaces rows and never overwrites device-local keys`() {
        SettingsJsonStore.putAll(
            mapOf(
                "remote_dns" to "old",
                "deviceId" to "phone",
                "webdavServer" to "phone-webdav",
                "appTheme" to "light",
            ),
        )

        restore(
            true,
            mapOf(
                "remote_dns" to "https://8.8.8.8/dns-query",
                "deviceId" to "desktop",
                "webdavServer" to "desktop-webdav",
                "appTheme" to "dark",
            ),
            fromAndroid = false,
            groups = listOf(1L),
            profiles = listOf(2L),
            routes = listOf(1L),
        )

        val settings = SettingsJsonStore.all()
        assertEquals("https://8.8.8.8/dns-query", settings["remote_dns"])
        assertEquals("phone", settings["deviceId"])
        // Desktop backup on Android: Android-only keys keep this phone's value.
        assertEquals("phone-webdav", settings["webdavServer"])
        // appTheme is Android-only too: a desktop container cannot overwrite it.
        assertEquals("light", settings["appTheme"])
        assertEquals("1", settings["current_group"])
    }

    @Test
    fun `an android backup replaces android-only keys`() {
        SettingsJsonStore.putAll(mapOf("appTheme" to "light", "deviceId" to "phone"))
        restore(true, mapOf("appTheme" to "dark", "deviceId" to "other"), fromAndroid = true)
        val settings = SettingsJsonStore.all()
        assertEquals("dark", settings["appTheme"])
        // device-local wins even for an Android container.
        assertEquals("phone", settings["deviceId"])
    }

    @Test
    fun `S-02 a restore never overwrites or removes the security-sensitive settings`() {
        SettingsJsonStore.putAll(
            mapOf(
                "allowLan" to "false",
                "inboundAuth" to "false",
                "serviceMode" to "proxy",
                "core_box_api_secret" to "local",
                "remote_dns" to "local",
            ),
        )
        // allowLan/core_box_api_secret are present with hostile values;
        // inboundAuth/serviceMode are ABSENT — the old merge deleted every
        // absent key, which would have turned the inbound off entirely.
        val warnings = restore(
            true,
            mapOf(
                "allowLan" to "true",
                "core_box_api_secret" to "planted",
                "remote_dns" to "https://8.8.8.8/dns-query",
            ),
            fromAndroid = true,
        )
        val settings = SettingsJsonStore.all()
        assertEquals("false", settings["allowLan"])
        assertEquals("false", settings["inboundAuth"])
        assertEquals("proxy", settings["serviceMode"])
        assertEquals("local", settings["core_box_api_secret"])
        assertEquals("https://8.8.8.8/dns-query", settings["remote_dns"])
        assertTrue(warnings.any { it.contains("allowLan") })
        assertTrue(warnings.any { it.contains("core_box_api_secret") })
    }

    @Test
    fun `S-02 restore keeps the stored inbound auth row`() {
        // The document stores "inbound_auth" (SettingsRegistry.INBOUND_AUTH), not
        // the bridge alias "inboundAuth". A container must not flip it silently.
        SettingsJsonStore.putAll(
            mapOf(
                "inbound_auth" to "false",
                "inbound_address" to "127.0.0.1",
                "serviceMode" to "proxy",
                "remote_dns" to "local",
            ),
        )
        val warnings = restore(
            true,
            mapOf(
                "inbound_auth" to "true",
                "inbound_address" to "127.0.0.1",
                "serviceMode" to "proxy",
                "remote_dns" to "https://8.8.8.8/dns-query",
            ),
            fromAndroid = true,
        )
        val settings = SettingsJsonStore.all()
        assertEquals("false", settings["inbound_auth"])
        assertEquals("https://8.8.8.8/dns-query", settings["remote_dns"])
        assertTrue(warnings.any { it.contains("inbound_auth") })
    }

    @Test
    fun `restore without a settings block only repairs the selection`() {
        SettingsJsonStore.putAll(
            mapOf("remote_dns" to "kept", "current_group" to "9", "current_route_id" to "9",
                "profileId" to "9", "profileCurrent" to "9"),
        )
        restore(
            false,
            emptyMap(),
            groups = listOf(3L),
            profiles = listOf(1L, 2L),
        )
        val settings = SettingsJsonStore.all()
        assertEquals("kept", settings["remote_dns"])
        assertEquals("3", settings["current_group"])
        // `current_route_id` retired with the route profiles: one global rule table means there is no current profile to
        // repair, so the restore leaves the stored value untouched instead of rewriting it to a restored route id.
        assertEquals("9", settings["current_route_id"])
        assertNull(settings["profileId"])
        assertNull(settings["profileCurrent"])
    }

    @Test
    fun `a desktop profiles restore translates remember_id`() {
        SettingsJsonStore.putAll(mapOf("profileId" to "1", "profileCurrent" to "1"))
        restore(
            true,
            mapOf("remember_id" to "2"),
            fromAndroid = false,
            restoredProfiles = true,
            groups = listOf(1L),
            profiles = listOf(1L, 2L),
            routes = listOf(1L),
        )
        val settings = SettingsJsonStore.all()
        assertEquals("2", settings["profileId"])
        assertEquals("2", settings["profileCurrent"])
    }

    @Test
    fun `the LAN guard resets a non-loopback inbound address`() {
        SettingsJsonStore.putAll(mapOf("inbound_address" to "0.0.0.0"))
        val warnings = restore(true, mapOf("inbound_address" to "0.0.0.0"))
        assertEquals("127.0.0.1", SettingsJsonStore.get("inbound_address"))
        assertTrue(warnings.single().contains("lets other devices connect"))
    }

    @Test
    fun `markers restore replaces the whole set`() {
        SettingsJsonStore.replaceMarkers(mapOf("old" to 1L))
        FlroneRoomSnapshot.restoreMarkers(mapOf("rows" to listOf(
            mapOf("key" to "a", "marked_at" to 10L),
            mapOf("key" to "b", "marked_at" to 20L),
        )))
        assertEquals(mapOf("a" to 10L, "b" to 20L), SettingsJsonStore.markers())
    }

    @Test
    fun `the snapshots expose the live documents as column rows`() {
        SettingsJsonStore.putAll(mapOf("remote_dns" to "x"))
        val settings = (FlroneRoomSnapshot.settingsSnapshot()["rows"] as List<*>)
            .filterIsInstance<Map<String, Any?>>()
        assertEquals("x", settings.single { it["key"] == "remote_dns" }["value"])
        SettingsJsonStore.replaceMarkers(mapOf("seen" to 42L))
        val markers = (FlroneRoomSnapshot.markersSnapshot()["rows"] as List<*>)
            .filterIsInstance<Map<String, Any?>>()
        assertEquals(42L, markers.single()["marked_at"])
    }

    @Test
    fun `a rollback puts the exact settings and markers bytes back`() {
        SettingsJsonStore.putAll(mapOf("remote_dns" to "old"))
        SettingsJsonStore.replaceMarkers(mapOf("seen" to 1L))
        val before = FlroneRoomSnapshot.snapshotDocuments()
        val settingsBytes = before["settings"] as ByteArray
        val markersBytes = before["markers"] as ByteArray

        SettingsJsonStore.putAll(mapOf("remote_dns" to "new"))
        SettingsJsonStore.replaceMarkers(mapOf("seen" to 2L))

        val notes = FlroneRoomSnapshot.restoreDocuments(
            mapOf("settings" to settingsBytes, "markers" to markersBytes),
        )
        assertEquals(
            "The previous settings document was restored. " +
                "The previous markers document was restored.",
            notes,
        )
        assertEquals("old", SettingsJsonStore.get("remote_dns"))
        assertEquals(mapOf("seen" to 1L), SettingsJsonStore.markers())
    }

    @Test
    fun `a rollback deletes a document that was absent before`() {
        SettingsJsonStore.putAll(mapOf("remote_dns" to "old"))
        val markers = File(directory, "markers.json")
        assertTrue("precondition: markers exists", markers.isFile)
        assertTrue(markers.delete())
        val before = FlroneRoomSnapshot.snapshotDocuments()
        assertNull(before["markers"])

        SettingsJsonStore.replaceMarkers(mapOf("seen" to 2L))
        assertTrue(markers.isFile)

        val notes = FlroneRoomSnapshot.restoreDocuments(
            mapOf("settings" to (before["settings"] as ByteArray), "markers" to null),
        )
        assertTrue(notes.contains("The previous markers document was restored."))
        assertFalse("an absent document stays absent", markers.exists())
        assertEquals("old", SettingsJsonStore.get("remote_dns"))
    }

    @Test
    fun `a corrupt rollback payload is reported and never deletes the live document`() {
        SettingsJsonStore.putAll(mapOf("remote_dns" to "live"))
        val settings = File(directory, "settings.json")
        val live = settings.readBytes()

        // A payload that cannot decode must not take the "absent before" branch:
        // that branch deletes the live document, the worst outcome for a
        // rollback. (The JVM's android.util.Base64 stub throws, which is the
        // same failure path a corrupt payload takes on a device.)
        val notes = FlroneRoomSnapshot.restoreDocuments(
            mapOf("settings" to "not-base64!!", "markers" to null),
        )
        assertTrue(notes.contains("The previous settings document could not be restored"))
        assertTrue("the live document is untouched", settings.isFile)
        assertEquals(live.toList(), settings.readBytes().toList())
        assertEquals("live", SettingsJsonStore.get("remote_dns"))
    }

    @Test
    fun `a failed rollback write is reported and leaves the restored document in place`() {
        SettingsJsonStore.putAll(mapOf("remote_dns" to "live"))
        val before = FlroneRoomSnapshot.snapshotDocuments()
        SettingsJsonStore.putAll(mapOf("remote_dns" to "restored"))

        // The rename fails twice (the atomic writer's retry): the rollback must
        // report the document as not restored, and the file it could not
        // replace keeps the restore's value rather than a half-written one.
        val original = DocumentAtomicWrite.move
        DocumentAtomicWrite.move = DocumentAtomicWrite.Move { _, _ ->
            throw IOException("forced move failure")
        }
        try {
            val notes = FlroneRoomSnapshot.restoreDocuments(
                mapOf(
                    "settings" to (before["settings"] as ByteArray),
                    "markers" to null,
                ),
            )
            assertTrue(notes.contains("The previous settings document could not be restored"))
        } finally {
            // Restore before the read below: SettingsJsonStore.get may lazily flush
            // through the same seam, and the forced-failure move must not outlive it.
            DocumentAtomicWrite.move = original
        }
        assertEquals("restored", SettingsJsonStore.get("remote_dns"))
    }

    @Test
    fun `a security-sensitive write that races the restore is kept, not replaced away`() {
        // D-07: the merge used to read the live rows outside the store's write
        // lock and then replace the whole set inside it, so a write landing in
        // that window was silently reverted. Here another thread writes `allowLan`
        // while the restore waits for the lock: the merge must read after that
        // write and keep the device's value (S-02 already refuses the container's).
        val merging = CountDownLatch(1)
        val release = CountDownLatch(1)
        val failure = AtomicReference<Throwable?>(null)
        val writer = thread(name = "sensitive-write") {
            try {
                SettingsJsonStore.rewriteSettings { current ->
                    merging.countDown()
                    assertTrue("the test never released the writer", release.await(10, TimeUnit.SECONDS))
                    LinkedHashMap(current).apply { put("allowLan", "false") }
                }
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        assertTrue("the writer never entered its transform", merging.await(10, TimeUnit.SECONDS))

        // The restore queues behind that writer: it cannot read the rows until the
        // writer commits, and the merge has to see them.
        val restored = thread(name = "settings-restore") {
            try {
                restore(true, mapOf("allowLan" to "true", "remote_dns" to "container"))
            } catch (error: Throwable) {
                failure.set(error)
            }
        }
        release.countDown()
        writer.join()
        restored.join()
        failure.get()?.let { throw it }

        assertEquals(
            "the merge replaced the row the racing writer had just committed",
            "false",
            SettingsJsonStore.get("allowLan"),
        )
        assertEquals("container", SettingsJsonStore.get("remote_dns"))
    }
}
