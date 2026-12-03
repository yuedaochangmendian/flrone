package io.flrone.bridge

/**
 * The adaptive background cadences.
 *
 * Bettbox 1.20.3/1.19.10 rule this aligns with: a visible UI is sampled once a second, a
 * hidden/backgrounded one drops to a slow heartbeat (no frame draws the numbers), and
 * `ActivityManager.isLowRamDevice` steps every cadence down one more notch. State and
 * connection changes never wait for a heartbeat — they publish through their own callbacks
 * (`FlroneBridge.onServiceState` / `scheduleRefresh`), so the slower hidden rate costs the
 * notification, the tile and the widget nothing.
 *
 * Pure (no Android types): the truth table is pinned by a JVM test.
 */
object BackgroundCadence {

    /** Runtime publisher cadence while a window is drawing. */
    const val RUNTIME_VISIBLE_MS: Long = 1_000L

    /** Runtime publisher cadence while the UI is hidden: the numbers are only for the next resume. */
    const val RUNTIME_HIDDEN_MS: Long = 5_000L

    /** Low-RAM step for [RUNTIME_VISIBLE_MS]. */
    const val RUNTIME_LOW_RAM_VISIBLE_MS: Long = 2_000L

    /** Low-RAM step for [RUNTIME_HIDDEN_MS]. */
    const val RUNTIME_LOW_RAM_HIDDEN_MS: Long = 10_000L

    /** Widget speed line while the screen is interactive. */
    const val WIDGET_SPEED_INTERACTIVE_MS: Long = 1_000L

    /** Widget speed line while the screen is off: nothing is rendering, but a wake still shows the latest rates. */
    const val WIDGET_SPEED_SCREEN_OFF_MS: Long = 5_000L

    /** Low-RAM step for [WIDGET_SPEED_INTERACTIVE_MS]. */
    const val WIDGET_SPEED_LOW_RAM_INTERACTIVE_MS: Long = 2_000L

    /** Low-RAM step for [WIDGET_SPEED_SCREEN_OFF_MS]. */
    const val WIDGET_SPEED_LOW_RAM_SCREEN_OFF_MS: Long = 10_000L

    /**
     * A sample that lands a few milliseconds early still counts as due: the status feed is
     * nominally 1 Hz, and a strict boundary would alternate between one and two intervals.
     */
    const val SCHEDULER_TOLERANCE_MS: Long = 100L

    /** The runtime publisher's period for the current visibility and device class. */
    @JvmStatic
    fun runtimeIntervalMs(visible: Boolean, lowRam: Boolean): Long = when {
        lowRam && visible -> RUNTIME_LOW_RAM_VISIBLE_MS
        lowRam -> RUNTIME_LOW_RAM_HIDDEN_MS
        visible -> RUNTIME_VISIBLE_MS
        else -> RUNTIME_HIDDEN_MS
    }

    /** The widget speed line's period for the current screen state and device class. */
    @JvmStatic
    fun widgetSpeedIntervalMs(interactive: Boolean, lowRam: Boolean): Long = when {
        lowRam && interactive -> WIDGET_SPEED_LOW_RAM_INTERACTIVE_MS
        lowRam -> WIDGET_SPEED_LOW_RAM_SCREEN_OFF_MS
        interactive -> WIDGET_SPEED_INTERACTIVE_MS
        else -> WIDGET_SPEED_SCREEN_OFF_MS
    }

    /**
     * Whether the widget speed line is due at [nowMs], given the last push at [lastPushMs]
     * (`<= 0` = nothing pushed this process yet). The tolerance keeps a jittery 1 Hz feed on
     * its intended cadence instead of dropping every other sample at a strict boundary.
     */
    @JvmStatic
    fun shouldPushWidgetSpeed(
        nowMs: Long,
        lastPushMs: Long,
        interactive: Boolean,
        lowRam: Boolean,
    ): Boolean {
        if (lastPushMs <= 0L) return true
        val elapsed = nowMs - lastPushMs
        // Defensive: a clock that moved backwards must not suppress the line for a whole period.
        if (elapsed < 0L) return true
        return elapsed + SCHEDULER_TOLERANCE_MS >= widgetSpeedIntervalMs(interactive, lowRam)
    }
}

/**
 * Visibility/cadence state of the runtime ticker.
 *
 * The loop publishes, then waits [intervalMs] (or until woken). A hidden→visible resume is
 * the one transition that must publish before waiting: the UI redraws immediately and would
 * otherwise show the frame sampled before it was backgrounded, up to the hidden interval old.
 * [onVisibilityChanged] returns true for exactly that transition, and the caller wakes the
 * loop; a hide only changes the next interval, because the loop's current wait is bounded by
 * the visible cadence anyway.
 *
 * Pure (no coroutines, no Android), so a JVM test pins the cadence switches and the resume
 * frame without a looper.
 */
class RuntimeCadence(initialVisible: Boolean = false) {

    @Volatile
    private var visible: Boolean = initialVisible

    fun isVisible(): Boolean = visible

    /**
     * Records a visibility report. Returns true when the caller must wake the runtime loop so
     * its next turn publishes an immediate frame (a hidden→visible resume). A repeated report
     * of the same value is a no-op, and a hide needs no wake: the loop's next wait uses the
     * slower interval.
     */
    fun onVisibilityChanged(visible: Boolean): Boolean {
        if (this.visible == visible) return false
        this.visible = visible
        return visible
    }

    /** The wait after a published frame, for the current visibility and device class. */
    fun intervalMs(lowRam: Boolean): Long = BackgroundCadence.runtimeIntervalMs(visible, lowRam)
}
