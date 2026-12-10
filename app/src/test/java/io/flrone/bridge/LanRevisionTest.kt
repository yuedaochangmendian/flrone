package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The LAN form's optimistic lock: a save carries the revision it was opened on,
 * and the host refuses a save whose revision no longer matches. An empty or
 * absent revision is the pre-guard UI and stays last-write-wins.
 */
class LanRevisionTest {

    @Test
    fun `the current revision is the port and the address`() {
        assertEquals("2080-127.0.0.1", LanRevision.current(2080, "127.0.0.1"))
        assertEquals("2080-::", LanRevision.current(2080, "::"))
    }

    @Test
    fun `a matching revision saves`() {
        assertTrue(LanRevision.matches("2080-::", LanRevision.current(2080, "::")))
    }

    @Test
    fun `a stale revision is refused`() {
        assertFalse(LanRevision.matches("2080-::", LanRevision.current(2081, "::")))
        assertFalse(LanRevision.matches("2080-::", LanRevision.current(2080, "127.0.0.1")))
    }

    @Test
    fun `an absent or empty revision keeps last-write-wins`() {
        val current = LanRevision.current(2080, "::")
        assertTrue(LanRevision.matches(null, current))
        assertTrue(LanRevision.matches("", current))
    }
}
