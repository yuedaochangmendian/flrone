package io.nekohasekai.sagernet.utils

import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import androidx.annotation.StringRes
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.ui.MainActivity

/** The warnings the service posts next to its own notification (channel [CHANNEL_WARNINGS]). */
object PlatformNotifications {

    const val CHANNEL_WARNINGS = "warnings"

    /** The Flutter activity runs the Wi-Fi permission flow when started or resumed with this extra. */
    const val EXTRA_WIFI_PERMISSION = "wifiPermissionFlow"

    private const val TAG = "platform"
    private const val ID_WIFI_RULES = 1
    private const val ID_ALWAYS_ON = 2
    private const val ID_VPN_CONSENT = 3

    fun wifiRulesInactive(context: Context) = post(
        context, ID_WIFI_RULES, R.string.wifi_rules_inactive_title, R.string.wifi_rules_inactive_text,
        mainIntent(context).putExtra(EXTRA_WIFI_PERMISSION, true),
    )

    fun cancelWifiRulesInactive(context: Context) = cancel(context, ID_WIFI_RULES)

    fun alwaysOnNoProfile(context: Context) = post(
        context, ID_ALWAYS_ON, R.string.always_on_vpn_no_profile, R.string.always_on_vpn_no_profile_text,
        mainIntent(context),
    )

    fun cancelAlwaysOnNoProfile(context: Context) = cancel(context, ID_ALWAYS_ON)

    /**
     * T7-08: the platform starts the VpnService (always-on VPN, boot) before any consent exists,
     * and a background `startActivity` cannot open the consent dialog. The tap on this
     * notification is the user gesture that makes the start legal; [VpnRequestActivity] owns the
     * rest of the hop. The service stops either way — it cannot run without the permission.
     */
    fun vpnConsentRequired(context: Context) = post(
        context, ID_VPN_CONSENT, R.string.vpn_consent_required_title, R.string.vpn_consent_required_text,
        Intent(context, io.nekohasekai.sagernet.ui.VpnRequestActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
    )

    fun cancelVpnConsentRequired(context: Context) = cancel(context, ID_VPN_CONSENT)

    private fun mainIntent(context: Context) = Intent(context, io.flrone.flutter.FlroneActivity::class.java)
        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)

    private fun post(context: Context, id: Int, @StringRes title: Int, @StringRes text: Int, intent: Intent) {
        val message = context.getString(text)
        val notification = NotificationCompat.Builder(context, CHANNEL_WARNINGS)
            .setSmallIcon(R.drawable.ic_notification_warning)
            .setContentTitle(context.getString(title))
            .setContentText(message)
            .setStyle(NotificationCompat.BigTextStyle().bigText(message))
            .setContentIntent(
                PendingIntent.getActivity(
                    context, id, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                )
            )
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .build()
        try {
            NotificationManagerCompat.from(context).notify(TAG, id, notification)
        } catch (_: SecurityException) {
        }
    }

    private fun cancel(context: Context, id: Int) {
        NotificationManagerCompat.from(context).cancel(TAG, id)
    }
}
