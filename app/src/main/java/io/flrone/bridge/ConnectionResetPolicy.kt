package io.flrone.bridge

/**
 * Pure policy for the two connection-reset settings. Kept free of Android APIs so
 * the transition rules can be pinned by a JVM test.
 *
 * The wake reset fires on every wake the setting is on for. It used to happen only
 * as a side effect of resuming from doze, and doze needs the screen off AND the
 * device idle — so a plain screen-off/on cycle never reset anything.
 *
 * The network reset fires only on a moment there is a network to rebuild on: not
 * for the first answer (there is no previous network to have left), not for a
 * capabilities refresh of the same network, which the listener reports repeatedly,
 * and not for the loss that opens a handoff.
 */
object ConnectionResetPolicy {

    @JvmStatic
    fun shouldResetOnWake(enabled: Boolean): Boolean = enabled

    /**
     * Whether a callback from the default-network listener warrants a reset.
     *
     * A handoff arrives as two callbacks: the old network is lost (`next` null),
     * then the new one arrives (`previous` null). The reset belongs to the arrival,
     * because that is the first moment there is a network to rebuild on — answering
     * the loss closes connections against nothing and spends the timing guard's one
     * answer on it, so the arrival that follows is refused as already answered and
     * the whole handoff ends with no reset at all. [afterLoss] says the previous
     * callback was such a loss, which is what separates an arrival worth resetting
     * from the listener's first answer.
     */
    @JvmStatic
    @JvmOverloads
    fun shouldResetOnNetworkChange(
        enabled: Boolean,
        previous: Any?,
        next: Any?,
        afterLoss: Boolean = false,
    ): Boolean =
        enabled &&
            next != null &&
            (
                (previous != null && previous != next) ||
                    (previous == null && afterLoss)
            )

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
    @JvmOverloads
    fun shouldResetOnNetworkChange(
        enabled: Boolean,
        previous: Any?,
        next: Any?,
        changedAt: Long,
        tunnelStartedAt: Long,
        lastResetAt: Long,
        afterLoss: Boolean = false,
    ): Boolean =
        shouldResetOnNetworkChange(enabled, previous, next, afterLoss) &&
            tunnelStartedAt > 0L &&
            changedAt > maxOf(tunnelStartedAt, lastResetAt)
}
