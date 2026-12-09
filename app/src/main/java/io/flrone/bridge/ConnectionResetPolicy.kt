package io.flrone.bridge

/**
 * Pure policy for the two connection-reset settings. Kept free of Android APIs so
 * the transition rules can be pinned by a JVM test.
 *
 * The wake reset fires on every wake the setting is on for. It used to happen only
 * as a side effect of resuming from doze, and doze needs the screen off AND the
 * device idle — so a plain screen-off/on cycle never reset anything.
 *
 * The network reset fires only on a real transition: not for the first answer (there
 * is no previous network to have left) and not for a capabilities refresh of the same
 * network, which the listener reports repeatedly.
 */
object ConnectionResetPolicy {

    @JvmStatic
    fun shouldResetOnWake(enabled: Boolean): Boolean = enabled

    @JvmStatic
    fun shouldResetOnNetworkChange(
        enabled: Boolean,
        previous: Any?,
        next: Any?,
    ): Boolean = enabled && previous != null && previous != next

    /**
     * The transition rule plus Bettbox's timing guard (VpnPlugin.handleQuickResponse:
     * `defaultNetworkChangedAt <= maxOf(tunStartedAt, quickResponseAt)` returns).
     *
     * Two things it refuses that the transition rule alone accepts: a change older
     * than the running tunnel — the listener can report one that predates the start,
     * and resetting for it would tear down connections the new tunnel just made —
     * and a second reset for a change already answered.
     *
     * [tunnelStartedAt] must be positive: with no tunnel there is nothing to reset.
     * All three stamps are on the same monotonic clock (SystemClock.elapsedRealtime).
     */
    @JvmStatic
    fun shouldResetOnNetworkChange(
        enabled: Boolean,
        previous: Any?,
        next: Any?,
        changedAt: Long,
        tunnelStartedAt: Long,
        lastResetAt: Long,
    ): Boolean =
        shouldResetOnNetworkChange(enabled, previous, next) &&
            tunnelStartedAt > 0L &&
            changedAt > maxOf(tunnelStartedAt, lastResetAt)
}
