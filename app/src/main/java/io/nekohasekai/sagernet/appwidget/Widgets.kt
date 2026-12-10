package io.nekohasekai.sagernet.appwidget

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.PowerManager
import android.os.SystemClock
import android.text.format.Formatter
import android.view.View
import android.widget.RemoteViews
import io.flrone.bridge.BackgroundCadence
import io.flrone.bridge.LowRamDevice
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.QuickToggleShortcut
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.bg.BaseService
import io.nekohasekai.sagernet.bg.RenderedContentGate
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.ProfileOrder
import io.nekohasekai.sagernet.database.preference.OnPreferenceDataStoreChangeListener
import io.nekohasekai.sagernet.database.preference.SettingsDataStore
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.runOnDefaultDispatcher
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/**
 * Home-screen widgets. The service and the UI share one process now (no more `:bg`), so any
 * caller can render the current state directly via [push]; [requestUpdate] just asks the
 * AppWidget providers to re-render.
 */
object Widgets {

    const val ACTION_NEXT = "io.nekohasekai.sagernet.appwidget.NEXT"
    const val ACTION_PREVIOUS = "io.nekohasekai.sagernet.appwidget.PREVIOUS"

    private const val SMALL_WIDTH_DP = 100

    private val lock = Mutex()

    /** Suppresses speed pushes whose rendered subtitle is identical to the last one. */
    private val speedGate = RenderedContentGate()

    @Volatile
    private var statusIds: IntArray? = null

    @Volatile
    private var lastSpeedPush = 0L
    private var lastGroupName: String? = null

    private class Snapshot(
        val state: BaseService.State,
        val profileName: String?,
        val groupName: String?,
        val canCycle: Boolean,
    )

    /** Ask the AppWidget providers to re-render; nothing happens without widgets. */
    fun requestUpdate(context: Context) {
        try {
            val manager = AppWidgetManager.getInstance(context) ?: return
            for (provider in listOf(ToggleWidgetProvider::class.java, StatusWidgetProvider::class.java)) {
                val ids = manager.getAppWidgetIds(ComponentName(context, provider))
                if (ids.isEmpty()) continue
                // One provider is enough: a render covers every widget.
                context.sendBroadcast(
                    Intent(AppWidgetManager.ACTION_APPWIDGET_UPDATE)
                        .setClass(context, provider)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_IDS, ids)
                )
                return
            }
        } catch (e: Throwable) {
            Logs.w(e)
        }
    }

    /** Main process: a new selection shows on the widgets while the service is stopped. */
    fun watchSelection(context: Context) {
        val app = context.applicationContext
        DataStore.configurationStore.registerChangeListener(object : OnPreferenceDataStoreChangeListener {
            override fun onPreferenceDataStoreChanged(store: SettingsDataStore, key: String) {
                if (key == Key.PROFILE_ID) runOnDefaultDispatcher { requestUpdate(app) }
            }
        })
    }

    /** Render every widget from the current (shared-process) service state. */
    fun push(context: Context) {
        val app = context.applicationContext
        runOnDefaultDispatcher { render(app) }
    }

    /** Widget receiver: renders from the current state before finishing the broadcast. */
    fun push(context: Context, pending: BroadcastReceiver.PendingResult) {
        val app = context.applicationContext
        runOnDefaultDispatcher {
            try {
                render(app)
            } finally {
                pending.finish()
            }
        }
    }

    fun forgetIds() {
        statusIds = null
    }

    /**
     * At most one speed line per cadence step and only onto existing status widgets: once a
     * second while the screen is interactive, every five seconds on a sleeping screen, and one
     * notch slower on a low-RAM device ([BackgroundCadence]). The kernel's status feed is 1 Hz,
     * so the screen-off gate is what stops a sleeping device from re-rendering the widget every
     * second for a frame nobody reads.
     */
    suspend fun pushSpeed(context: Context, txRate: Long, rxRate: Long) {
        val ids = statusIds ?: return
        if (ids.isEmpty()) return
        val now = SystemClock.elapsedRealtime()
        val interactive = runCatching {
            (context.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive
        }.getOrDefault(true)
        if (!BackgroundCadence.shouldPushWidgetSpeed(now, lastSpeedPush, interactive, LowRamDevice.of(context))) {
            return
        }
        lastSpeedPush = now
        lock.withLock {
            if (DataStore.serviceState != BaseService.State.Connected) return
            try {
                val speed = context.getString(
                    R.string.traffic,
                    context.getString(R.string.speed, Formatter.formatFileSize(context, txRate)),
                    context.getString(R.string.speed, Formatter.formatFileSize(context, rxRate)),
                )
                val text = subtitle(lastGroupName, speed)
                // The formatter quantizes, so an idle tunnel renders the same subtitle for many
                // ticks in a row; skip the binder call when nothing would change. [render]
                // rewrites the subtitle itself, so it resets the gate.
                if (!speedGate.shouldPost(text)) return
                val views = RemoteViews(context.packageName, R.layout.widget_status)
                views.setTextViewText(R.id.widget_subtitle, text)
                AppWidgetManager.getInstance(context)?.partiallyUpdateAppWidget(ids, views)
            } catch (e: Throwable) {
                Logs.w(e)
            }
        }
    }

    suspend fun render(context: Context) = lock.withLock {
        try {
            val manager = AppWidgetManager.getInstance(context) ?: return@withLock
            val toggle = manager.getAppWidgetIds(ComponentName(context, ToggleWidgetProvider::class.java))
            val status = manager.getAppWidgetIds(ComponentName(context, StatusWidgetProvider::class.java))
            statusIds = status
            if (toggle.isEmpty() && status.isEmpty()) return@withLock
            val snapshot = snapshot()
            for (id in toggle) {
                val width = manager.getAppWidgetOptions(id).getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)
                manager.updateAppWidget(id, toggleViews(context, snapshot, width < SMALL_WIDTH_DP))
            }
            if (status.isNotEmpty()) {
                lastGroupName = snapshot.groupName
                // The full render writes the state text over the speed line: the next speed
                // push must go out even if it renders identically to the last one.
                speedGate.invalidate()
                manager.updateAppWidget(status, statusViews(context, snapshot))
            }
        } catch (e: Throwable) {
            Logs.w(e)
        }
    }

    private fun snapshot(): Snapshot {
        val state = DataStore.serviceState.takeIf { it != BaseService.State.Idle } ?: BaseService.State.Stopped
        val runningId = DataStore.baseService?.data?.runningProfileId ?: 0L
        val profile = io.nekohasekai.sagernet.database.ProfileManager.getProfile(
            runningId.takeIf { it > 0L } ?: DataStore.selectedProxy
        )
        return Snapshot(
            state = state,
            profileName = profile?.displayName(),
            groupName = profile?.let { GroupRepo.get(it.groupId)?.displayName() },
            canCycle = profile != null && ProfileOrder.canCycle(profile.id),
        )
    }

    private fun toggleViews(context: Context, s: Snapshot, small: Boolean): RemoteViews {
        val views = RemoteViews(
            context.packageName, if (small) R.layout.widget_toggle_small else R.layout.widget_toggle
        )
        views.setImageViewResource(R.id.widget_icon, icon(s.state))
        views.setTextViewText(R.id.widget_state, stateText(context, s.state))
        if (!small) views.setTextViewText(R.id.widget_title, s.profileName ?: context.getString(R.string.widget_no_profile))
        views.setOnClickPendingIntent(android.R.id.background, togglePendingIntent(context))
        return views
    }

    private fun statusViews(context: Context, s: Snapshot): RemoteViews {
        val views = RemoteViews(context.packageName, R.layout.widget_status)
        views.setImageViewResource(R.id.widget_icon, icon(s.state))
        views.setTextViewText(R.id.widget_title, s.profileName ?: context.getString(R.string.widget_no_profile))
        views.setTextViewText(R.id.widget_subtitle, subtitle(s.groupName, stateText(context, s.state)))
        val cycle = if (s.canCycle) View.VISIBLE else View.INVISIBLE
        views.setViewVisibility(R.id.widget_previous, cycle)
        views.setViewVisibility(R.id.widget_next, cycle)
        views.setOnClickPendingIntent(R.id.widget_toggle, togglePendingIntent(context))
        views.setOnClickPendingIntent(R.id.widget_previous, actionPendingIntent(context, ACTION_PREVIOUS, 1))
        views.setOnClickPendingIntent(R.id.widget_next, actionPendingIntent(context, ACTION_NEXT, 2))
        return views
    }

    private fun subtitle(group: String?, text: String) = if (group.isNullOrBlank()) text else "$group · $text"

    private fun icon(state: BaseService.State) = when (state) {
        BaseService.State.Connected -> R.drawable.ic_widget_on
        BaseService.State.Connecting, BaseService.State.Stopping -> R.drawable.ic_widget_busy
        else -> R.drawable.ic_widget_off
    }

    private fun stateText(context: Context, state: BaseService.State) = context.getString(
        when (state) {
            BaseService.State.Connected -> R.string.widget_connected
            BaseService.State.Connecting -> R.string.connecting
            BaseService.State.Stopping -> R.string.stopping
            else -> R.string.widget_stopped
        }
    )

    // An activity start is allowed from a widget tap and binds, starts (asking for VPN consent) or stops.
    private fun togglePendingIntent(context: Context) = PendingIntent.getActivity(
        context, 0,
        Intent(context, QuickToggleShortcut::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )

    private fun actionPendingIntent(context: Context, action: String, requestCode: Int) = PendingIntent.getBroadcast(
        context, requestCode,
        Intent(context, WidgetActionReceiver::class.java).setAction(action),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
    )
}
