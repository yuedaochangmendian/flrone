package io.flrone.bridge

import io.nekohasekai.sagernet.database.backup.ThrBackup
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.io.File

/**
 * S-07 host side: a picked/shared container is staged from a FILE, so neither
 * the heap nor the method channel ever carries a base64 copy of the whole
 * backup. These tests pin the new reply contract (`thrPath`, no `thr`) and the
 * bounded stream-to-file guard with a hand-built THRN container — the writer
 * itself is Dart-side, so the bytes are assembled here exactly as in
 * `ThrBackupTest`.
 */
class FlroneBackupStageFileTest {

    @get:Rule
    val temp = TemporaryFolder()

    private fun u32(v: Long) =
        byteArrayOf(v.toByte(), (v shr 8).toByte(), (v shr 16).toByte(), (v shr 24).toByte())

    private fun qstring(s: String): ByteArray {
        val out = ByteArrayOutputStream()
        out.write(u32(s.length * 2L))
        for (c in s) {
            out.write(c.code and 0xFF)
            out.write(c.code shr 8)
        }
        return out.toByteArray()
    }

    private fun container(meta: String, vararg entries: Pair<String, ByteArray>): ByteArray {
        val out = ByteArrayOutputStream()
        out.write("THRN".toByteArray())
        out.write(u32(2))
        out.write(qstring(meta))
        out.write(u32(entries.size.toLong()))
        for ((key, value) in entries) {
            out.write(qstring(key))
            out.write(u32(value.size.toLong()))
            out.write(value)
        }
        return out.toByteArray()
    }

    private val meta =
        """{"created_at":"2026-12-03T10:00:00Z","platform":"android","parts":{"profiles":true,"routes":true,"settings":true},"flrone_ui":{"preferences":{"appTheme":"dark"}}}"""

    private fun containerFile(bytes: ByteArray): File =
        temp.newFile("picked-${bytes.size}.thrbackup").apply { writeBytes(bytes) }

    @Test
    fun `stageFile hands the container to Dart by path without a base64 copy`() {
        val db = "SQLite format 3\u0000".toByteArray(Charsets.ISO_8859_1) + ByteArray(4096)
        val file = containerFile(container(meta, ThrBackup.DATABASE to db))

        val staged = FlroneBackup.stageFileBlocking(file)
        assertNotNull("a valid container must stage", staged)
        @Suppress("UNCHECKED_CAST")
        val envelope = staged as Map<String, Any?>

        assertEquals(file.absolutePath, envelope[FlroneBackup.THR_PATH])
        assertFalse("the base64 copy must be gone from the container branch", envelope.containsKey("thr"))
        assertEquals(2, envelope["format"])
        assertEquals("2026-12-03T10:00:00Z", envelope["createdAt"])
        assertTrue("the preview is a list of groups", envelope["profiles"] is List<*>)
        @Suppress("UNCHECKED_CAST")
        val ui = envelope["ui"] as Map<String, Any?>
        @Suppress("UNCHECKED_CAST")
        val preferences = ui["preferences"] as Map<String, Any?>
        assertEquals("dark", preferences["appTheme"])
        // The host does not consume the container file; Dart deletes it after
        // the restore (or the TTL prune does, for an abandoned confirmation).
        assertTrue("the staged container must still exist", file.exists())
    }

    @Test
    fun `stageFile returns null for a plain document`() {
        val file = containerFile("not a backup".toByteArray())
        assertNull(FlroneBackup.stageFileBlocking(file))
    }

    @Test
    fun `hasMagic only accepts a THRN prefix`() {
        val container = containerFile(container(meta, ThrBackup.DATABASE to byteArrayOf(1, 2, 3)))
        val plain = containerFile("hello".toByteArray())
        assertTrue(FlroneBackup.hasMagic(container))
        assertFalse(FlroneBackup.hasMagic(plain))
    }

    @Test
    fun `copyCapped streams a multi-chunk file intact`() {
        val source = ByteArray(200_000) { (it % 251).toByte() }
        val target = temp.newFile("copied.bin")
        val written = FlroneImports.copyCapped(
            ByteArrayInputStream(source),
            target,
            FlroneImports.MAX_BACKUP_BYTES,
            "too large",
        )
        assertEquals(source.size.toLong(), written)
        assertTrue("the whole payload was written", source.contentEquals(target.readBytes()))
    }

    @Test
    fun `copyCapped refuses mid-copy and leaves no partial container`() {
        val target = temp.newFile("refused.bin")
        try {
            FlroneImports.copyCapped(
                ByteArrayInputStream(ByteArray(4096) { 7 }),
                target,
                1024,
                "The backup is too large to open",
            )
            fail("a payload above the cap must be refused")
        } catch (e: FlroneImports.TooLarge) {
            assertEquals("The backup is too large to open", e.message)
        }
        assertFalse("a half-written container must never reach a decoder", target.exists())
    }
}
