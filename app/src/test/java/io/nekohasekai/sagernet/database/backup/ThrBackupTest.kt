package io.nekohasekai.sagernet.database.backup

import io.nekohasekai.sagernet.document.json.JsonInput
import io.nekohasekai.sagernet.document.json.JsonObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream

/**
 * The `.thrbackup` decoder as dialog_basic_settings.cpp writes it (QDataStream, LE, Qt_6_0).
 * Writing the container is Dart's job now (`backup_store.dart`); these tests pin the SAF read path only.
 */
class ThrBackupTest {

    @get:Rule
    val temp = TemporaryFolder()

    private val sqliteHeader = "SQLite format 3\u0000".toByteArray(Charsets.ISO_8859_1)

    private fun u32(v: Long) = byteArrayOf(v.toByte(), (v shr 8).toByte(), (v shr 16).toByte(), (v shr 24).toByte())

    private fun qstring(s: String): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(u32(s.length * 2L))
        for (c in s) {
            out.write(c.code and 0xFF)
            out.write(c.code shr 8)
        }
        return out.toByteArray()
    }

    private fun container(version: Long, meta: String?, vararg entries: Pair<String?, ByteArray?>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("THRN".toByteArray())
        out.write(u32(version))
        out.write(if (meta == null) u32(0xFFFFFFFFL) else qstring(meta))
        out.write(u32(entries.size.toLong()))
        for ((key, value) in entries) {
            out.write(if (key == null) u32(0xFFFFFFFFL) else qstring(key))
            if (value == null) out.write(u32(0xFFFFFFFFL)) else {
                out.write(u32(value.size.toLong()))
                out.write(value)
            }
        }
        return out.toByteArray()
    }

    private fun read(bytes: ByteArray): Pair<ThrBackup.Contents, ByteArray?> {
        val db = temp.newFile()
        db.delete()
        val contents = ThrBackup.read(ByteArrayInputStream(bytes), db)
        return contents to (if (db.exists()) db.readBytes() else null)
    }

    private fun expectError(kind: ThrBackup.Kind, bytes: ByteArray) {
        try {
            read(bytes)
            fail("expected $kind")
        } catch (e: ThrBackup.FormatException) {
            assertEquals(kind, e.kind)
        }
    }

    @Test
    fun readsEntriesInQMapOrder() {
        // UTF-16 order puts the surrogate pair (0xD83D) before U+FFFD, code point order would not.
        // A hand-built container keeps this test pinned to the decoder, not to the (now Dart-side) writer.
        val db = sqliteHeader + ByteArray(70_000) { it.toByte() }
        val meta = JsonObject().apply { this["platform"] = "android" }
        val entries = arrayOf<Pair<String?, ByteArray?>>(
            "icons/😀.png" to byteArrayOf(0),
            "icons/�.png" to byteArrayOf(1),
            "about.txt" to byteArrayOf(2),
            ThrBackup.DATABASE to db,
        )
        // QMap writes entries sorted by UTF-16 code unit; the decoder must preserve
        // that order, not the insertion order above.
        val sorted = entries.sortedWith(compareBy<Pair<String?, ByteArray?>> { it.first ?: "" })
        val bytes = container(2, meta.toCompact(), *sorted.toTypedArray())

        val (contents, database) = read(bytes)
        assertEquals(2, contents.formatVersion)
        assertArrayEquals(db, database)
        assertEquals(meta.toCompact(), contents.meta.toCompact())
        assertTrue(contents.isAndroid)
        assertEquals(setOf(ThrBackup.DATABASE) + entries.map { it.first }, contents.keys)
        // v2 with no "parts": all three DB parts (database present) plus icons.
        assertEquals(ThrBackup.Parts(profiles = true, routes = true, settings = true, icons = true), contents.parts)

        val order = listOf("about.txt", ThrBackup.DATABASE, "icons/😀.png", "icons/�.png")
        val positions = order.map { key -> indexOf(bytes, qstring(key)) }
        assertEquals(positions.sorted(), positions)
    }

    private fun indexOf(haystack: ByteArray, needle: ByteArray): Int {
        outer@ for (i in 0..haystack.size - needle.size) {
            for (j in needle.indices) if (haystack[i + j] != needle[j]) continue@outer
            return i
        }
        return -1
    }

    @Test
    fun partsFromMeta() {
        val all = "{\"parts\":{\"icons\":true,\"otp\":true,\"profiles\":true,\"routes\":true,\"settings\":true}}"
        val db = ThrBackup.DATABASE to sqliteHeader
        val icon = "icons/Tun.png" to byteArrayOf(1)
        assertEquals(ThrBackup.Parts(true, true, true, true, true), read(container(2, all, db, icon)).first.parts)
        // v1, or v2 without "parts": the three DB parts when there is a database, never OTP
        assertEquals(ThrBackup.Parts(true, true, true, false, true), read(container(1, all, db, icon)).first.parts)
        assertEquals(ThrBackup.Parts(true, true, true, false, false), read(container(2, "{}", db)).first.parts)
        assertEquals(ThrBackup.Parts(true, true, true, false, false), read(container(2, "not json", db)).first.parts)
        assertEquals(ThrBackup.Parts(true, true, true, false, false), read(container(2, null, db)).first.parts)
        // QJsonValue::toBool: only JSON true
        val loose = "{\"parts\":{\"profiles\":1,\"routes\":\"true\",\"settings\":true}}"
        assertEquals(ThrBackup.Parts(settings = true), read(container(2, loose, db)).first.parts)
        assertEquals(ThrBackup.Parts(), read(container(2, "{\"parts\":[1]}", db)).first.parts)
        // flags need their files
        assertEquals(ThrBackup.Parts(icons = true), read(container(2, all, icon)).first.parts)
        assertFalse(read(container(2, all, db)).first.parts.icons)
    }

    @Test
    fun readsLikeQt() {
        val meta = "{\"created_at\":\"Wed Sep 24 03:43:00 2026\",\"platform\":\"winnt\"}"
        // a null value is an empty entry; the last of two equal keys wins; trailing bytes are ignored
        val bytes = container(
            2, meta,
            ThrBackup.DATABASE to byteArrayOf(1, 2, 3),
            "icons/a.png" to null,
            ThrBackup.DATABASE to sqliteHeader,
        ) + "trailing".toByteArray()
        val (contents, database) = read(bytes)
        assertEquals("Wed Sep 24 03:43:00 2026", contents.createdAt)
        assertEquals("winnt", contents.platform)
        assertEquals(setOf(ThrBackup.DATABASE, "icons/a.png"), contents.keys)
        assertArrayEquals(sqliteHeader, database)
        assertEquals(JsonInput.parseObject(meta), contents.meta)
    }

    @Test
    fun iconEntriesAreSkipped() {
        // older Android builds added their icon pack, the desktop adds its tray icons: only the database parts restore
        val png = byteArrayOf(0x89.toByte(), 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A)
        val oldAndroid = container(
            2,
            "{\"android\":{\"app_version\":\"1.7.0\",\"icons\":true},\"backup_version\":2,\"parts\":{\"icons\":false," +
                "\"otp\":false,\"profiles\":true,\"routes\":true,\"settings\":true},\"platform\":\"android\"}",
            "android/custom_icon/icon.png" to png,
            "android/custom_icon/tile.png" to png,
            ThrBackup.DATABASE to sqliteHeader,
        )
        val desktop = container(
            2,
            "{\"parts\":{\"icons\":true,\"otp\":false,\"profiles\":true,\"routes\":true,\"settings\":true},\"platform\":\"winnt\"}",
            ThrBackup.DATABASE to sqliteHeader,
            "icons/Proxy.png" to png,
            "icons/Tun.png" to png,
        )
        val desktopV1 = container(1, null, ThrBackup.DATABASE to sqliteHeader, "icons/Tun.png" to png)
        for ((bytes, icons) in listOf(
            oldAndroid to setOf("android/custom_icon/icon.png", "android/custom_icon/tile.png"),
            desktop to setOf("icons/Proxy.png", "icons/Tun.png"),
            desktopV1 to setOf("icons/Tun.png"),
        )) {
            val (contents, database) = read(bytes)
            assertEquals(icons + ThrBackup.DATABASE, contents.keys)
            assertArrayEquals(sqliteHeader, database)
            // every container has a database, so the three DB parts are available
            assertTrue(contents.parts.profiles && contents.parts.routes && contents.parts.settings)
        }
        // an old icons-only backup has no database to decode
        val iconsOnly = container(
            2,
            "{\"android\":{\"icons\":true},\"parts\":{\"icons\":false,\"otp\":false,\"profiles\":false,\"routes\":false," +
                "\"settings\":false},\"platform\":\"android\"}",
            "android/custom_icon/icon.png" to png,
            "android/custom_icon/tile.png" to png,
        )
        val (contents, database) = read(iconsOnly)
        assertNull(database)
    }

    @Test
    fun refusesRunawayEntryCountsBeforeAllocating() {
        // S-06: a 16 MiB input could declare ~2^32 zero-length entries and blow
        // up the key set / Dart map long after the byte cap was satisfied.
        val huge = "THRN".toByteArray() + u32(2) + qstring("{}") + u32(0xFFFFFFFDL)
        expectError(ThrBackup.Kind.CORRUPT, huge)
        val tooMany = container(2, "{}", *Array(ThrBackup.MAX_ENTRIES.toInt() + 1) { "k$it" to byteArrayOf() })
        expectError(ThrBackup.Kind.CORRUPT, tooMany)
        // At the boundary a container still parses (cheap: zero-length entries).
        val atLimit = container(2, "{}", *Array(ThrBackup.MAX_ENTRIES.toInt()) { "k$it" to byteArrayOf() })
        assertEquals(ThrBackup.MAX_ENTRIES.toInt(), read(atLimit).first.keys.size)
    }

    @Test
    fun refusesWhatQtRefuses() {
        val db = ThrBackup.DATABASE to sqliteHeader
        expectError(ThrBackup.Kind.NOT_BACKUP, "THRX".toByteArray() + u32(2))
        expectError(ThrBackup.Kind.NOT_BACKUP, "TH".toByteArray())
        expectError(ThrBackup.Kind.UNSUPPORTED_VERSION, container(3, "{}", db))
        expectError(ThrBackup.Kind.UNSUPPORTED_VERSION, container(0, "{}", db))
        expectError(ThrBackup.Kind.CORRUPT, "THRN".toByteArray() + u32(2) + u32(3) + "abc".toByteArray() + u32(0))
        expectError(ThrBackup.Kind.CORRUPT, container(2, "{}", null to byteArrayOf(1)))
        expectError(ThrBackup.Kind.CORRUPT, container(2, "{}", db).let { it.copyOf(it.size - 3) })
        expectError(ThrBackup.Kind.CORRUPT, "THRN".toByteArray() + u32(2) + qstring("{}") + u32(1) + u32(0xFFFFFFFEL))
        assertTrue(ThrBackup.hasMagic(ByteArrayInputStream(container(2, "{}"))))
        assertFalse(ThrBackup.hasMagic(ByteArrayInputStream("{\"version\":3}".toByteArray())))
    }
}
