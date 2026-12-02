package io.nekohasekai.sagernet

/**
 * S-04: BootReceiver must only act on the two system boot broadcasts. An
 * explicit broadcast with any other action used to fall through the `else`
 * branch and start the VPN when `rememberEnable` was on. Kept free of Android
 * classes so a JVM test can pin the accepted action set.
 */
internal object BootIntentPolicy {

    const val BOOT_COMPLETED = "android.intent.action.BOOT_COMPLETED"
    const val LOCKED_BOOT_COMPLETED = "android.intent.action.LOCKED_BOOT_COMPLETED"

    fun isBootAction(action: String?): Boolean =
        action == BOOT_COMPLETED || action == LOCKED_BOOT_COMPLETED
}
