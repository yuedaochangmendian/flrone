package io.flrone.bridge

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertThrows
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
    fun `content and file schemes are openable, in any case`() {
        for (scheme in listOf("content", "file", "CONTENT", "File")) {
            FlroneImports.requireOpenableScheme(scheme)
        }
    }

    @Test
    fun `other schemes and a missing scheme are refused`() {
        for (scheme in listOf("http", "https", "jar", "javascript", "clash", "")) {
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
}
