package io.flrone.bridge

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream

/**
 * The import edges that can be triggered from outside the app (`files.open` from a VIEW/SEND
 * intent, `backup.open` and `files.pickProfile` from the SAF picker) read untrusted payloads
 * whole. These pin the two guards that keep a hostile payload bounded: the scheme gate and
 * the streaming size cap (FlroneImports).
 */
class FlroneImportsTest {

    @Test
    fun `only content is openable, in any case`() {
        for (scheme in listOf("content", "CONTENT", "Content")) {
            FlroneImports.requireOpenableScheme(scheme)
        }
    }

    @Test
    fun `file scheme and other schemes are refused`() {
        for (scheme in listOf("file", "FILE", "http", "https", "jar", "javascript", "clash", "")) {
            val error = assertThrows(FlroneImports.UnsupportedScheme::class.java) {
                FlroneImports.requireOpenableScheme(scheme)
            }
            assertEquals(scheme, error.scheme)
        }
        val unnamed = assertThrows(FlroneImports.UnsupportedScheme::class.java) {
            FlroneImports.requireOpenableScheme(null)
        }
        assertEquals("", unnamed.scheme)
    }

    @Test
    fun `a payload within the cap is read whole`() {
        val payload = ByteArray(200 * 1024) { (it % 251).toByte() } // two full windows plus a remainder
        val read = FlroneImports.readCapped(
            ByteArrayInputStream(payload),
            FlroneImports.MAX_IMPORT_BYTES,
            "too large",
        )
        assertArrayEquals(payload, read)
    }

    @Test
    fun `a payload exactly at the cap is accepted`() {
        val payload = "x".repeat(16)
        val read = FlroneImports.readCapped(ByteArrayInputStream(payload.toByteArray()), 16, "too large")
        assertEquals(16, read.size)
    }

    @Test
    fun `a payload one byte past the cap is refused before it is buffered`() {
        // The stream explodes if anything past the refusal point is read: a refusal must
        // stop reading, not drain the rest into a buffer (or a test-sized OOM).
        class ExplodesAfter(var remaining: Int) : InputStream() {
            override fun read(): Int = throw IOException("must not be called")
            override fun read(b: ByteArray, off: Int, len: Int): Int {
                check(remaining > 0) { "read past the refusal point" }
                val n = minOf(len, remaining)
                remaining -= n
                return n
            }
        }
        val stream = ExplodesAfter(remaining = 1 shl 20) // far more than the cap would still hold
        assertThrows(FlroneImports.TooLarge::class.java) {
            FlroneImports.readCapped(stream, 16, "The file is too large to import")
        }
    }

    @Test
    fun `an empty stream reads to an empty payload`() {
        assertEquals(0, FlroneImports.readCapped(ByteArrayInputStream(ByteArray(0)), 16, "too large").size)
    }

    // S-10: the external `.thrbackup` edge (files.open from a VIEW/SEND) reads with the container
    // cap so a backup the SAF picker restores is not refused when it is shared instead; a payload
    // that turns out to be text then falls back to the importer's own, smaller cap.

    @Test
    fun `a container may be four times the text importer's cap`() {
        assertEquals(16L * 1024 * 1024, FlroneImports.MAX_IMPORT_BYTES)
        assertEquals(64L * 1024 * 1024, FlroneImports.MAX_BACKUP_BYTES)
        assertTrue(FlroneImports.MAX_BACKUP_BYTES > FlroneImports.MAX_IMPORT_BYTES)
    }

    @Test
    fun `the text cap accepts its own limit and refuses one byte past it`() {
        FlroneImports.requireTextCap(FlroneImports.MAX_IMPORT_BYTES.toInt(), "too large")
        val error = assertThrows(FlroneImports.TooLarge::class.java) {
            FlroneImports.requireTextCap(FlroneImports.MAX_IMPORT_BYTES.toInt() + 1, "The file is too large to import")
        }
        assertEquals("The file is too large to import", error.message)
    }

    @Test
    fun `the text cap is not the container cap`() {
        // A payload inside the container cap but past the text cap is exactly the case that used
        // to be decoded into a String (twice its size in UTF-16) before any refusal.
        val betweenTheCaps = FlroneImports.MAX_IMPORT_BYTES.toInt() + 1
        assertTrue(betweenTheCaps.toLong() < FlroneImports.MAX_BACKUP_BYTES)
        assertThrows(FlroneImports.TooLarge::class.java) {
            FlroneImports.requireTextCap(betweenTheCaps, "too large")
        }
    }
}
