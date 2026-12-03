package io.nekohasekai.sagernet.utils

import android.content.Context
import android.content.Intent
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ui.VpnRequestActivity

/**
 * T7-08: where a *platform-started* VpnService asks for the VPN consent.
 *
 * `VpnService.prepare()` answers non-null when the app has no consent yet. That is normally a
 * pre-transition gate on the UI's start path ([VpnPermission] awaits the dialog before the
 * service is asked to start), so the branch left for the service itself is the start the app did
 * **not** issue: the always-on VPN, a boot start, or a sticky restart after the permission was
 * revoked. None of those has a visible window — and `startActivity` from a service is a
 * *background* activity start, which Android 10+ drops silently (`Background activity start ...
 * blocked` in logcat, no exception, no dialog). The old code launched
 * [VpnRequestActivity] anyway and stopped the service, so the user's always-on VPN simply never
 * came up and nothing said why.
 *
 * The notification is the platform-sanctioned way in: its tap is the user gesture that allows the
 * activity start. A visible UI keeps the direct hop — same dialog, one step less.
 *
 * [route] is pure so the decision is JVM-testable; [request] performs it and never throws (a
 * prompt is not a start: the caller stops the service regardless).
 */
internal object VpnConsentPrompt {

    enum class Route {
        /** The app has a window, so the platform allows the activity start directly. */
        ACTIVITY,

        /** No window: ask through a notification whose tap opens the consent activity. */
        NOTIFICATION,
    }

    /** A background activity start is only allowed while the app has a visible window. */
    fun route(uiVisible: Boolean): Route =
        if (uiVisible) Route.ACTIVITY else Route.NOTIFICATION

    /** Delivers the request and answers which route it took. Never throws. */
    fun request(context: Context, uiVisible: Boolean): Route {
        if (route(uiVisible) == Route.ACTIVITY) {
            try {
                context.startActivity(
                    Intent(context, VpnRequestActivity::class.java)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
                return Route.ACTIVITY
            } catch (error: Exception) {
                // The window was gone by the time the start was issued (the task finished, the
                // activity stack was emptied): fall through to the notification, which still
                // reaches the user.
                Logs.w("vpn: consent activity could not open: ${error.message}")
            }
        }
        PlatformNotifications.vpnConsentRequired(context)
        return Route.NOTIFICATION
    }
}
