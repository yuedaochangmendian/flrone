package io.nekohasekai.sagernet

import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.nekohasekai.sagernet.appwidget.Widgets
import io.flrone.bridge.DartProfileStore
import io.flrone.bridge.ProfileSelectionStore
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.app

class BootReceiver : BroadcastReceiver() {
    companion object {
        private val componentName by lazy { ComponentName(app, BootReceiver::class.java) }
        var enabled: Boolean
            get() = app.packageManager.getComponentEnabledSetting(componentName) == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
            set(value) = app.packageManager.setComponentEnabledSetting(
                componentName, if (value) PackageManager.COMPONENT_ENABLED_STATE_ENABLED
                else PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP
            )
    }

    override fun onReceive(context: Context, intent: Intent) {
        // S-04: only the two system boot actions may reach the start path.
        // Unknown actions (e.g. an explicit broadcast from another app) are
        // ignored before any DataStore read or service start.
        if (!BootIntentPolicy.isBootAction(intent.action)) return
        if (!DataStore.rememberEnable) {   // sanity check
            enabled = false
            return
        }

        val doStart = when (intent.action) {
            Intent.ACTION_LOCKED_BOOT_COMPLETED -> false // DataStore.directBootAware
            Intent.ACTION_BOOT_COMPLETED -> Build.VERSION.SDK_INT < 24 || SagerNet.user.isUserUnlocked
            else -> false
        } && ProfileSelectionStore.hasSelection(DartProfileStore.directory)

        if (doStart) SagerNet.startServiceQuick(boot = true)
    }
}

/**
 * Always enabled, unlike [BootReceiver]: MY_PACKAGE_REPLACED restarts the connection an in-app update interrupted
 * (resumeAfterUpdate, set before the install), or auto-connects when remember_enable is on.
 */
class PackageReplacedReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_MY_PACKAGE_REPLACED) return
        // An update killed the process: the launcher keeps showing the last drawn RemoteViews,
        // which may claim Connected for a tunnel the update interrupted — and some launchers
        // do not redeliver APPWIDGET_UPDATE on their own. Redraw from the fresh (stopped)
        // state now; the auto-start below pushes again on every state change.
        Widgets.requestUpdate(context)
        val resume = DataStore.resumeAfterUpdate
        if (resume != 0L) DataStore.resumeAfterUpdate = 0
        val wanted = resume > 0 || DataStore.rememberEnable
        if (wanted && ProfileSelectionStore.hasSelection(DartProfileStore.directory) &&
            (Build.VERSION.SDK_INT < 24 || SagerNet.user.isUserUnlocked)
        ) {
            SagerNet.startServiceQuick(boot = true)
        }
    }
}
