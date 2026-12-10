package io.nekohasekai.sagernet.bg

import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED
import android.os.Build
import android.text.format.Formatter
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.nekohasekai.sagernet.Action
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.aidl.SpeedDisplayData
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.ProfileOrder
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.getColorAttr
import io.nekohasekai.sagernet.ktx.runOnIoDispatcher
import io.nekohasekai.sagernet.ui.SwitchActivity
import io.nekohasekai.sagernet.utils.Theme
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.util.concurrent.atomic.AtomicBoolean

/**
 * User can customize visibility of notification since Android 8.
 * The default visibility:
 *
 * Android 8.x: always visible due to system limitations
 * VPN:         always invisible because of VPN notification/icon
 * Other:       always visible
 *
 * See also: https://github.com/aosp-mirror/platform_frameworks_base/commit/070d142993403cc2c42eca808ff3fafcee220ac4
 */
class ServiceNotification(
    private val service: BaseService.Interface, title: String,
    private val baseChannel: String, private val visible: Boolean = false,
) : BroadcastReceiver() {
    companion object {
        const val notificationId = 1
        val flags =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0

        // notificationActions entries; the template shows at most three buttons, in this order.
        const val ACTION_STOP = "stop"
        const val ACTION_PREVIOUS = "previous"
        const val ACTION_NEXT = "next"
        const val ACTION_SWITCH = "switch"
        const val ACTION_RESET = "reset"
        val DEFAULT_ACTIONS = listOf(ACTION_STOP, ACTION_NEXT, ACTION_SWITCH)
        private val ACTION_ORDER = listOf(ACTION_STOP, ACTION_PREVIOUS, ACTION_NEXT, ACTION_SWITCH, ACTION_RESET)

        fun notificationActions(): List<String> {
            // null = never configured (defaults); an empty list is "every button deselected" and is honoured.
            val stored = DataStore.configurationStore.getStringList(Key.NOTIFICATION_ACTIONS) ?: return DEFAULT_ACTIONS
            return ACTION_ORDER.filter { it in stored }.take(3)
        }

        // Template rendering lives in NotificationTemplate: no Android types, so
        // it is unit-testable, and a bad pattern cannot fail this class's <clinit>.
        fun genTitle(ent: ProxyEntity): String {
            val gn = if (DataStore.showGroupInNotification)
                io.nekohasekai.sagernet.database.GroupRepo.get(ent.groupId)?.displayName() else null
            return if (gn == null) ent.displayName() else "[$gn] ${ent.displayName()}"
        }
    }

    /** Written on the main thread by [onReceive]; read from the stats hop in publishKernelStats. */
    @Volatile
    var listenPostSpeed = SagerNet.power.isInteractive

    /** Suppresses speed re-posts whose rendered content is identical to the last one. */
    private val speedGate = RenderedContentGate()

    suspend fun postNotificationSpeedUpdate(stats: SpeedDisplayData) {
        // A content template owns the body outright: the speed toggles below only shape the
        // built-in line, so a user who wrote their own text is never second-guessed.
        val customBody = if (contentTemplate.isEmpty()) null else render(contentTemplate, contentValues(stats))
        val subText = if (customBody == null && showTrafficTotal) ctx.getString(
            R.string.traffic,
            Formatter.formatFileSize(ctx, stats.txTotal),
            Formatter.formatFileSize(ctx, stats.rxTotal)
        ) else null
        val content: String? = customBody ?: when {
            !showProxySpeed -> null
            showDirectSpeed -> ctx.getString(
                R.string.speed_detail, speed(stats.txRateProxy), speed(stats.rxRateProxy),
                speed(stats.txRateDirect), speed(stats.rxRateDirect)
            )
            else -> ctx.getString(
                R.string.traffic, speed(stats.txRateProxy), speed(stats.rxRateProxy)
            )
        }
        var posted = false
        useBuilder {
            // The formatter quantizes the rates, so an idle or lightly loaded tunnel renders
            // the same text for many ticks in a row; re-notifying identical content is pure
            // wake cost. Every field this update can write (title, body, sub text) is in the
            // signature, so a real change always gets through; the title/refresh paths
            // invalidate instead and stay immediate.
            if (!speedGate.shouldPost(listOf(displayTitle(currentTitle), content, subText).joinToString("\u0000"))) {
                return@useBuilder
            }
            it.setContentTitle(displayTitle(currentTitle))
            if (customBody != null) {
                it.setContentText(customBody)
                it.setStyle(if ('\n' in customBody) NotificationCompat.BigTextStyle().bigText(customBody) else null)
                it.setSubText(null)
            } else {
                when {
                    !showProxySpeed -> {
                        it.setContentText(null)
                        it.setStyle(null)
                    }
                    showDirectSpeed -> {
                        it.setStyle(NotificationCompat.BigTextStyle().bigText(content!!))
                        it.setContentText(content)
                    }
                    else -> {
                        it.setContentText(content)
                        it.setStyle(null)
                    }
                }
                // The cumulative total under the rate line is optional: a minimal notification
                // (rate only) reads cleaner on a lock screen that already shows a clock.
                it.setSubText(subText)
            }
            posted = true
        }
        if (posted) update()
    }

    suspend fun postNotificationTitle(newTitle: String) {
        currentTitle = newTitle
        // The title is part of the speed signature; invalidating keeps a later identical-looking
        // speed render from being withheld on top of content this write replaced.
        speedGate.invalidate()
        useBuilder {
            it.setContentTitle(displayTitle(newTitle))
        }
        update()
    }

    /** A restart in place: the new profile's title and buttons, and no speed of the old one. */
    suspend fun refresh(newTitle: String) {
        currentTitle = newTitle
        speedGate.invalidate()
        updateActions()
        useBuilder {
            it.setContentTitle(displayTitle(newTitle))
            it.setContentText(null)
            it.setSubText(null)
            it.setStyle(null)
        }
        update()
    }

    suspend fun postConnected() {
        updateActions()
        useBuilder { it.priority = NotificationCompat.PRIORITY_LOW }
        update()
    }

    // Read through on every update rather than captured at construction: the General page
    // promises these apply on the service's next notification update, with no restart.
    private val showProxySpeed get() = DataStore.showProxySpeed
    private val showDirectSpeed get() = DataStore.showDirectSpeed

    /** Whether the cumulative up/down total shows as the notification's sub text. */
    private val showTrafficTotal get() = DataStore.showTrafficTotal

    /**
     * The title template. `{title}` is the profile name (or "Switching…"); everything else is
     * literal, so "🚀 {title}" reads "🚀 Tokyo 01". Empty falls back to `{title}`, and an older
     * build's `notificationTitlePrefix` is folded in as "<prefix> {title}" so an upgrade keeps it.
     */
    private val titleTemplate: String
        get() = DataStore.notificationTitleTemplate.trim().ifEmpty {
            val legacy = DataStore.notificationTitlePrefix.trim()
            if (legacy.isEmpty()) "{title}" else "$legacy {title}"
        }

    /** A full body template; empty keeps the built-in rate/detail lines and the speed toggles. */
    private val contentTemplate get() = DataStore.notificationContentTemplate.trim()

    /** The latest title, so a content template can echo it while the rates update. */
    private var currentTitle: String = title

    /** [title] through [titleTemplate]. */
    private fun displayTitle(title: String): String = render(titleTemplate, mapOf("title" to title))

    /** Replaces every `{key}` in [template]; unknown placeholders stay as written. */
    private fun render(template: String, values: Map<String, String>): String {
        // One pass, and no second scan of substituted values; see NotificationTemplate.
        return NotificationTemplate.render(template, values)
    }

    /** The service as a Context; `Interface` is not one, so every formatter call goes through here. */
    private val ctx: Context get() = service as Context

    private fun speed(rate: Long): String =
        ctx.getString(R.string.speed, Formatter.formatFileSize(ctx, rate))

    private fun contentValues(stats: SpeedDisplayData) = mapOf(
        "title" to currentTitle,
        "up" to speed(stats.txRateProxy),
        "down" to speed(stats.rxRateProxy),
        "directUp" to speed(stats.txRateDirect),
        "directDown" to speed(stats.rxRateDirect),
        "totalUp" to Formatter.formatFileSize(ctx, stats.txTotal),
        "totalDown" to Formatter.formatFileSize(ctx, stats.rxTotal),
    )

    /**
     * The channel the notification is currently posted on. A posted notification's
     * channel is fixed, so switching the high-priority setting rebuilds the builder
     * on the wanted channel and re-promotes (see [applyChannelIfNeeded]).
     */
    @Volatile
    private var builderChannel = NotificationChannelPolicy.channelFor(
        baseChannel,
        DataStore.notificationHighPriority,
    )

    private var builder = newBuilder(builderChannel, displayTitle(title))

    /** A builder on [channelName], with the priority the channel choice implies on API < 26. */
    private fun newBuilder(channelName: String, initialTitle: String) =
        NotificationCompat.Builder(service as Context, channelName)
            .setWhen(0)
            .setTicker(service.getString(R.string.forward_success))
            .setContentTitle(initialTitle)
            .setOnlyAlertOnce(true)
            // Bettbox keeps the service notification ongoing. A foreground
            // notification is already mostly non-dismissable; the explicit flag
            // stops the ROMs that allow swiping it from taking the service with it.
            .setOngoing(true)
            .setContentIntent(SagerNet.configureIntent(service))
            .setSmallIcon(R.drawable.ic_throne_tile)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setPriority(
                when {
                    channelName == NotificationChannelPolicy.channelFor(baseChannel, true) ->
                        NotificationCompat.PRIORITY_HIGH
                    visible -> NotificationCompat.PRIORITY_LOW
                    else -> NotificationCompat.PRIORITY_MIN
                }
            )

    /**
     * Bettbox's high-priority switch: moves the live notification onto the channel
     * `notificationHighPriority` selects. A notification's channel cannot change
     * after it is posted, so this rebuilds the builder on the wanted channel,
     * re-promotes the service (which also updates the channel) and lets the next
     * stats tick repopulate the body. No-op while the channel already matches.
     */
    internal suspend fun applyChannelIfNeeded() {
        val wanted = NotificationChannelPolicy.channelFor(
            baseChannel,
            DataStore.notificationHighPriority,
        )
        if (wanted == builderChannel) return
        builderChannel = wanted
        // The title is re-applied here; the body arrives on the next speed update,
        // so its identical-content gate must not withhold that render.
        speedGate.invalidate()
        val fresh = newBuilder(wanted, displayTitle(currentTitle))
        buildLock.withLock { builder = fresh }
        updateActions()
        show()
    }

    private val buildLock = Mutex()
    private val destroyed = AtomicBoolean(false)

    private suspend fun useBuilder(f: (NotificationCompat.Builder) -> Unit) {
        if (destroyed.get()) return
        buildLock.withLock {
            if (destroyed.get()) return
            f(builder)
        }
    }

    init {
        service as Context

        Theme.apply(app)
        Theme.apply(service)
        builder.color = service.getColorAttr(R.attr.colorPrimary)

        service.registerReceiver(this, IntentFilter().apply {
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
            // Bettbox watches the unlock too: the re-promotion in onReceive is what
            // some vendor ROMs need before they treat the service as foreground again.
            addAction(Intent.ACTION_USER_PRESENT)
        })

        // T7-04: this hop used to be the main looper. Resolving the button set reads
        // settings.json, and `ProfileOrder.canCycle` below reads the profile document — two disk
        // reads the init blocked the main thread on, on the very path (a tile, a boot or a
        // notification start) where the user is waiting for the service. Both halves are safe off
        // main: the builder is serialized by [buildLock], `NotificationManager.notify` and
        // `Service.startForeground` may be called from any thread, and `show()` posts its own
        // failure report to the main looper.
        runOnIoDispatcher {
            updateActions()
            show()
        }
    }

    // internal, not private: BaseService.applyNotificationSettings re-applies the
    // button set when the setting changes under a running service.
    /**
     * T7-04: what the button set depends on, resolved before the builder is touched.
     * `notificationActions()` reads settings.json and [ProfileOrder.canCycle] reads the profile
     * document, so both used to run on whichever thread called this — including the main looper
     * from the init block and `refresh()`.
     */
    private data class ActionPlan(val actions: List<String>, val canCycle: Boolean)

    /** Resolves [ActionPlan] off the main thread; safe from any caller. */
    private suspend fun resolveActions(): ActionPlan = withContext(Dispatchers.IO) {
        val actions = notificationActions()
        val profileId = service.data.runningProfileId.takeIf { it > 0L } ?: DataStore.selectedProxy
        val canCycle = (ACTION_NEXT in actions || ACTION_PREVIOUS in actions) &&
            ProfileOrder.canCycle(profileId)
        ActionPlan(actions, canCycle)
    }

    internal suspend fun updateActions() {
        val plan = resolveActions()
        service as Context
        useBuilder {
            it.clearActions()
            for (action in plan.actions) when (action) {
                ACTION_STOP -> it.addAction(
                    broadcastAction(R.drawable.ic_notification_stop, service.getText(R.string.stop), Action.CLOSE, 1)
                )

                ACTION_PREVIOUS -> if (plan.canCycle) it.addAction(
                    broadcastAction(
                        R.drawable.ic_notification_previous, service.getText(R.string.notification_previous),
                        Action.SWITCH_PREVIOUS, 2,
                    )
                )

                ACTION_NEXT -> if (plan.canCycle) it.addAction(
                    broadcastAction(
                        R.drawable.ic_notification_next, service.getText(R.string.notification_next),
                        Action.SWITCH_NEXT, 3,
                    )
                )

                ACTION_SWITCH -> it.addAction(
                    NotificationCompat.Action.Builder(
                        R.drawable.ic_notification_switch, service.getText(R.string.notification_switch),
                        PendingIntent.getActivity(
                            service, 4,
                            Intent(service, SwitchActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
                            flags,
                        )
                    ).setShowsUserInterface(true).build()
                )

                ACTION_RESET -> it.addAction(
                    broadcastAction(
                        R.drawable.ic_notification_reset, service.getText(R.string.reset_connections),
                        Action.RESET_UPSTREAM_CONNECTIONS, 5,
                    )
                )
            }
        }
    }

    private fun broadcastAction(icon: Int, title: CharSequence, action: String, requestCode: Int) =
        NotificationCompat.Action.Builder(
            icon, title, PendingIntent.getBroadcast(
                service as Context, requestCode, Intent(action).setPackage(service.packageName), flags
            )
        ).setShowsUserInterface(false).build()

    override fun onReceive(context: Context, intent: Intent) {
        // Only the notification's speed line gates on the screen; the separate screenOn flow
        // this receiver used to write had no readers and is gone.
        listenPostSpeed = intent.action != Intent.ACTION_SCREEN_OFF
        // Bettbox re-asserts the foreground promotion on wake and unlock: some vendor
        // ROMs freeze a background service during doze and only recognise it as
        // foreground again after another startForeground. The repost is silent (the
        // builder is ongoing and only-alert-once) and never fails the runner.
        if (intent.action == Intent.ACTION_SCREEN_ON ||
            intent.action == Intent.ACTION_USER_PRESENT
        ) {
            runOnIoDispatcher { show(strict = false) }
        }
    }


    /**
     * Posts the foreground notification (T7-05).
     *
     * A `startForegroundService` start that never reaches `Service.startForeground` is killed by
     * the platform when the ~5 s window runs out, so a swallowed failure here is not a cosmetic
     * miss: it is a service that dies with no explanation. The post is retried inside the window
     * ([ForegroundPost]); when every attempt fails the service is failed with the reason, which is
     * the only outcome the user can act on.
     *
     * [strict] is false for the wake re-promotion: a stale unlock must never tear down a
     * tunnel that is still running, so that failure is logged only.
     */
    private suspend fun show(strict: Boolean = true) {
        val posted = ForegroundPost.attempt(
            post = {
                useBuilder { builder ->
                    // A suspended box is not doing the exempted work the type
                    // claims, so it stops asserting it — Bettbox drops its special
                    // type the same way while suspended. The manifest still declares
                    // systemExempted, so the untyped call keeps the service legal.
                    val assertType = Build.VERSION.SDK_INT >= 34 &&
                        !io.flrone.bridge.KernelActions.isDozeSuspended
                    if (assertType) {
                        try {
                            (service as Service).startForeground(
                                notificationId,
                                builder.build(),
                                FOREGROUND_SERVICE_TYPE_SYSTEM_EXEMPTED,
                            )
                        } catch (e: Exception) {
                            // The typed call can be refused for a type the platform
                            // will not grant right now. Falling back untyped keeps the
                            // service alive inside the start window instead of failing
                            // it; Bettbox does the same after a typed failure.
                            Logs.w("notification: typed startForeground refused, retrying untyped", e)
                            (service as Service).startForeground(notificationId, builder.build())
                        }
                    } else {
                        (service as Service).startForeground(notificationId, builder.build())
                    }
                }
            },
        )
        posted.exceptionOrNull()?.let { error ->
            Logs.w(
                "notification: startForeground failed after ${ForegroundPost.MAX_ATTEMPTS} attempts: " +
                    "${error.javaClass.simpleName} ${error.message}"
            )
            if (strict) {
                service.failRunner(
                    ctx.getString(R.string.service_failed) + " startForeground: " +
                        (error.message ?: error.javaClass.simpleName)
                )
            }
        }
    }

    private suspend fun update() = useBuilder {
        val context = service as Service
        // POST_NOTIFICATIONS (33+) is revocable and not granted at install time; lint cannot
        // infer the runtime prompt in FirstStartPrompts. Skipping the repost when it was denied
        // avoids the SecurityException; the notification itself is unchanged.
        if (Build.VERSION.SDK_INT >= 33 && ContextCompat.checkSelfPermission(
                context, android.Manifest.permission.POST_NOTIFICATIONS
            ) != PackageManager.PERMISSION_GRANTED
        ) return@useBuilder
        runCatching { NotificationManagerCompat.from(context).notify(notificationId, it.build()) }
            .onFailure { error -> Logs.w(error) }
    }

    fun destroy() {
        if (!destroyed.compareAndSet(false, true)) return
        listenPostSpeed = false
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                (service as Service).stopForeground(Service.STOP_FOREGROUND_REMOVE)
            } else {
                (service as Service).stopForeground(true)
            }
        } finally {
            // The receiver is the leak this teardown exists to prevent: attempt
            // it even when stopForeground reports a stale service, and let the
            // caller record a genuine unregister failure.
            (service as Service).unregisterReceiver(this)
        }
    }
}
