package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The adaptive background cadences (Bettbox 1.20.3/1.19.10 alignment).
 *
 * The runtime publisher drops from 1 Hz to a 5 s heartbeat while the UI is hidden and one
 * more notch on a low-RAM device (2 s visible / 10 s hidden); the widget speed line is
 * gated per screen state (1 s interactive, 5 s screen-off, 2 s / 10 s on low RAM), so a
 * sleeping phone stops re-rendering a home-screen widget every second for a frame nobody
 * reads. A hidden→visible resume wakes the loop for an immediate frame.
 *
 * Pure JVM: no looper, no PowerManager, no ActivityManager.
 */
class BackgroundCadenceTest {

    // --- runtime publisher ----------------------------------------------------

    @Test
    fun `a visible UI is sampled once a second`() {
        assertEquals(1_000L, BackgroundCadence.runtimeIntervalMs(visible = true, lowRam = false))
    }

    @Test
    fun `a hidden UI drops to the five second heartbeat`() {
        assertEquals(5_000L, BackgroundCadence.runtimeIntervalMs(visible = false, lowRam = false))
    }

    @Test
    fun `a low-RAM device steps the visible cadence down to two seconds`() {
        assertEquals(2_000L, BackgroundCadence.runtimeIntervalMs(visible = true, lowRam = true))
    }

    @Test
    fun `a low-RAM device steps the hidden heartbeat down to ten seconds`() {
        assertEquals(10_000L, BackgroundCadence.runtimeIntervalMs(visible = false, lowRam = true))
    }

    // --- runtime ticker visibility state -------------------------------------

    @Test
    fun `a hidden to visible resume requests an immediate frame`() {
        val cadence = RuntimeCadence(initialVisible = false)

        assertTrue("a resume must wake the loop before it waits", cadence.onVisibilityChanged(true))
        assertTrue(cadence.isVisible())
        assertEquals(1_000L, cadence.intervalMs(lowRam = false))
    }

    @Test
    fun `a repeated visibility report does not wake the loop`() {
        val cadence = RuntimeCadence(initialVisible = false)
        cadence.onVisibilityChanged(true)

        assertFalse("a second resumed callback is not a transition", cadence.onVisibilityChanged(true))
    }

    @Test
    fun `a hide only changes the next interval`() {
        val cadence = RuntimeCadence(initialVisible = true)

        assertFalse("a hide needs no immediate frame", cadence.onVisibilityChanged(false))
        assertEquals(5_000L, cadence.intervalMs(lowRam = false))
    }

    @Test
    fun `the low-RAM branch follows the resume too`() {
        val cadence = RuntimeCadence(initialVisible = false)
        assertTrue(cadence.onVisibilityChanged(true))
        assertEquals(2_000L, cadence.intervalMs(lowRam = true))

        cadence.onVisibilityChanged(false)
        assertEquals(10_000L, cadence.intervalMs(lowRam = true))
    }

    @Test
    fun `a process that starts headless waits out the hidden heartbeat first`() {
        // No window has reported itself yet (a tile/boot/always-on start): 5 s, or 10 s low-RAM.
        assertEquals(5_000L, RuntimeCadence().intervalMs(lowRam = false))
        assertEquals(10_000L, RuntimeCadence().intervalMs(lowRam = true))
    }

    // --- widget speed gate ----------------------------------------------------

    @Test
    fun `the first widget speed push of a process goes through`() {
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(1_000L, 0L, interactive = false, lowRam = false))
    }

    @Test
    fun `the interactive widget cadence is one second`() {
        // 900 ms is early; the 100 ms scheduler tolerance still counts it as due.
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(1_900L, 1_000L, interactive = true, lowRam = false))
        assertFalse(BackgroundCadence.shouldPushWidgetSpeed(1_899L, 1_000L, interactive = true, lowRam = false))
        assertEquals(1_000L, BackgroundCadence.widgetSpeedIntervalMs(interactive = true, lowRam = false))
    }

    @Test
    fun `a sleeping screen only gets the speed line every five seconds`() {
        assertEquals(5_000L, BackgroundCadence.widgetSpeedIntervalMs(interactive = false, lowRam = false))
        // One second after the last push (the old 1 s idle loop) must be suppressed.
        assertFalse(BackgroundCadence.shouldPushWidgetSpeed(2_000L, 1_000L, interactive = false, lowRam = false))
        // Four seconds later is still early by the tolerance; five is due.
        assertFalse(BackgroundCadence.shouldPushWidgetSpeed(5_899L, 1_000L, interactive = false, lowRam = false))
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(5_900L, 1_000L, interactive = false, lowRam = false))
    }

    @Test
    fun `low RAM doubles both widget intervals`() {
        assertEquals(2_000L, BackgroundCadence.widgetSpeedIntervalMs(interactive = true, lowRam = true))
        assertEquals(10_000L, BackgroundCadence.widgetSpeedIntervalMs(interactive = false, lowRam = true))
        assertFalse(BackgroundCadence.shouldPushWidgetSpeed(2_899L, 1_000L, interactive = true, lowRam = true))
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(2_900L, 1_000L, interactive = true, lowRam = true))
        assertFalse(BackgroundCadence.shouldPushWidgetSpeed(10_000L, 1_000L, interactive = false, lowRam = true))
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(10_900L, 1_000L, interactive = false, lowRam = true))
    }

    @Test
    fun `a backwards clock never suppresses the widget line`() {
        assertTrue(BackgroundCadence.shouldPushWidgetSpeed(500L, 1_000L, interactive = false, lowRam = false))
    }
}
