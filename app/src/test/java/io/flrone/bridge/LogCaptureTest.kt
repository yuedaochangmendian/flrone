package io.flrone.bridge

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The capture verdict is opt-in: only a stored `openLogs: true` turns it on.
 * A missing, blank or unparsable document — and any non-boolean value — reads
 * as off, so a corrupt preference can never start recording on its own.
 */
class LogCaptureTest {

    @Test
    fun `a stored true enables capture`() {
        assertTrue(LogCapture.fromStoredDocument("""{"openLogs":true}"""))
    }

    @Test
    fun `a stored false keeps capture off`() {
        assertFalse(LogCapture.fromStoredDocument("""{"openLogs":false}"""))
    }

    @Test
    fun `an absent key means off`() {
        assertFalse(LogCapture.fromStoredDocument("""{"theme":"dark"}"""))
    }

    @Test
    fun `a missing or blank document means off`() {
        assertFalse(LogCapture.fromStoredDocument(null))
        assertFalse(LogCapture.fromStoredDocument(""))
        assertFalse(LogCapture.fromStoredDocument("   "))
    }

    @Test
    fun `an unparsable document means off`() {
        assertFalse(LogCapture.fromStoredDocument("{not json"))
    }

    @Test
    fun `a non-boolean value means off`() {
        assertFalse(LogCapture.fromStoredDocument("""{"openLogs":"yes"}"""))
        assertFalse(LogCapture.fromStoredDocument("""{"openLogs":1}"""))
    }

    @Test
    fun `set applies only a boolean true`() {
        LogCapture.set(true)
        assertTrue(LogCapture.enabled)
        LogCapture.set(false)
        assertFalse(LogCapture.enabled)
        LogCapture.set(null)
        assertFalse(LogCapture.enabled)
        LogCapture.set("true")
        assertFalse(LogCapture.enabled)
    }
}
