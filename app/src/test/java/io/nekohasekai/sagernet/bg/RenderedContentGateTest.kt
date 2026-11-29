package io.nekohasekai.sagernet.bg

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Truth table for the identical-render skip both speed sinks share (notification speed line,
 * status widget subtitle). The failure modes to guard: a changed render suppressed (a stuck
 * speed line), and a render skipped on top of outside content (a full widget render rewrote
 * the subtitle, the next identical speed push was withheld, the widget shows the state text
 * for the rest of the session).
 */
class RenderedContentGateTest {

    @Test
    fun `the first render goes out`() {
        assertTrue(RenderedContentGate().shouldPost("1 KB/s · 2 KB/s"))
    }

    @Test
    fun `an identical render is skipped`() {
        val gate = RenderedContentGate()
        assertTrue(gate.shouldPost("Tokyo · 1 KB/s · 2 KB/s"))
        assertFalse(gate.shouldPost("Tokyo · 1 KB/s · 2 KB/s"))
    }

    @Test
    fun `a changed render goes out`() {
        val gate = RenderedContentGate()
        assertTrue(gate.shouldPost("1 KB/s · 2 KB/s"))
        assertTrue(gate.shouldPost("1 KB/s · 3 KB/s"))
    }

    @Test
    fun `a quantization plateau re-posts once the value moves again`() {
        val gate = RenderedContentGate()
        assertTrue(gate.shouldPost("4 KB/s"))
        assertFalse(gate.shouldPost("4 KB/s"))
        assertTrue(gate.shouldPost("5 KB/s"))
    }

    @Test
    fun `invalidation forces the next render out`() {
        // The full render rewrites the subtitle from service state; the next speed push must
        // not be withheld for matching what the gate last saw.
        val gate = RenderedContentGate()
        assertTrue(gate.shouldPost("Tokyo · 1 KB/s"))
        gate.invalidate()
        assertTrue(gate.shouldPost("Tokyo · 1 KB/s"))
    }

    @Test
    fun `different fields do not collide in the signature`() {
        val gate = RenderedContentGate()
        assertTrue(gate.shouldPost("a\u0000b\u0000"))
        assertTrue(gate.shouldPost("a\u0000\u0000b"))
    }
}
