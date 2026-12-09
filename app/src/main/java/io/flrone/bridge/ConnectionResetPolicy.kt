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
}
