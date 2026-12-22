package io.nekohasekai.sagernet

import android.annotation.SuppressLint
import android.app.*
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.res.Configuration
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.os.StrictMode
import android.os.UserManager
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import androidx.core.content.getSystemService
import io.nekohasekai.sagernet.appwidget.Widgets
import io.nekohasekai.sagernet.bg.CoreRuntime
import io.nekohasekai.sagernet.bg.ServiceClasses
import io.nekohasekai.sagernet.bg.SingBoxDashboard
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsJsonStore
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.isOss
import io.nekohasekai.sagernet.ktx.runOnDefaultDispatcher
import io.nekohasekai.sagernet.ui.MainActivity
import io.nekohasekai.sagernet.update.UpdateManager
import io.nekohasekai.sagernet.utils.*
import io.flrone.bridge.DozeModule
import io.flrone.bridge.EngineStartArgs
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneMemory
import io.flrone.bridge.FlroneRuntime
import io.flutter.FlutterInjector
import kotlinx.coroutines.DEBUG_PROPERTY_NAME
import kotlinx.coroutines.DEBUG_PROPERTY_VALUE_ON
import java.io.File
import moe.matsuri.nb4a.utils.JavaUtil
import moe.matsuri.nb4a.utils.cleanWebview
import androidx.work.Configuration as WorkConfiguration

class SagerNet : Application(),
    WorkConfiguration.Provider {

    override fun attachBaseContext(base: Context) {
        super.attachBaseContext(base)

        application = this
    }

    val process: String = JavaUtil.getProcessName()
    private val isMainProcess = process == BuildConfig.APPLICATION_ID
    // Legacy guard: no component is pinned to `:bg` any more (everything shares the main
    // process), but the checks that read this remain harmless and keep the door open for a
    // future dedicated process. Do not infer from it that a `:bg` process currently exists.
    val isBgProcess = process.endsWith(":bg")

    // CrashHandler deliberately owns termination (CrashStore/logging, then restartInto, or
    // halt(1) on a crash loop). Delegating to the platform handler first would kill the process
    // before any record or restart request; see CrashHandler.uncaughtException.
    @SuppressLint("DefaultUncaughtExceptionDelegation")
    override fun onCreate() {
        super.onCreate()

        // ADR 0006 stage C2: the settings documents are the store in every process, from the
        // first read — not from the moment the UI's Dart engine calls `data.path`/`data.documents`.
        // A service started from a tile, at boot or by the VpnService consent (no Flutter engine,
        // no Dart attach) would otherwise read and write a different copy than the UI: what the
        // service saved never reached the UI, and what the UI saved never reached the service.
        // Mounting here, before this method's first DataStore read
        // (apiDashboardEnabled below) and before any service can start, removes the window.
        // Every process that runs this method mounts (today just the shared main process),
        // so SettingsJsonStore's file lock keeps their writes from overwriting each other.
        SettingsJsonStore.directory = File(filesDir, "documents")
        // The selection document and the profiles document live beside them.
        // Mounting here (not only when the UI attaches) is what lets the boot
        // receiver and the tile read the same authority the next build uses.
        io.flrone.bridge.DartProfileStore.directory = File(filesDir, "documents")
        // ADR 0006 stages C2b/C2c2b2: the retired settings/markers tables and their reader
        // are gone; upgrades from pre-document installs are no longer supported. A first
        // install just seeds two empty documents. Idempotent: a healthy document pair costs
        // two file stats, so seeding happens on the default dispatcher below — every read
        // path calls ensure() itself, so nothing can observe an unseeded document.

        Thread.setDefaultUncaughtExceptionHandler(CrashHandler)

        if (isMainProcess || isBgProcess) {
            // P6 stage 1: start the Flutter loader before any engine is created (a standalone
            // engine, and any group, needs it). Process-global and on the main process.
            FlutterInjector.instance().flutterLoader().startInitialization(this)
            // Single-engine: no service engine is installed or prewarmed.
            // Document writes come from the UI engine's owner, and the UI engine
            // owns the native core; an automatic start builds its config in
            // BaseService.
            // Device doze detection lives for the app process lifetime, not the
            // engine's: screen-off/idle broadcasts must be observed even before
            // the Flutter engine attaches. Idempotent across processes/re-entry.
            DozeModule.install(this)
            // The log-capture verdict is process-wide and must hold before any
            // core line is written — a tile/boot start has no Flutter engine to
            // ask, so it reads the stored preference here (off by default).
            io.flrone.bridge.LogCapture.set(
                io.flrone.bridge.LogCapture.fromStoredDocument(
                    runCatching {
                        io.flrone.bridge.FlronePreferences.open(this@SagerNet)
                            .getString(io.flrone.bridge.FlronePreferences.DOCUMENT_KEY, null)
                    }.getOrNull()
                )
            )
            // CORE-07/T7-12: register the platform duties and run the Go setup on a
            // worker. That first native crossing dlopens libcore.so (and the Go
            // runtime in libthrone.so) and then makes several blocking host calls —
            // it used to sit below on the platform thread, inside the cold start.
            // Native callers pass CoreRuntime.awaitReady(), so "platform
            // registered, base paths known" still holds without the main-thread
            // cost.
            CoreRuntime.start(this)


            // The B-box bridge lives in the UI process: one service connection and one state snapshot for every screen.
            if (isMainProcess) {
                FlroneRuntime.install(this)
                // W3a: the UI-visible fact for the headless memory cleanup. Resumed/paused
                // is the app's own visibility (any activity), independent of the Dart
                // lifecycle observer, and is registered process-wide so a core started
                // before the first frame is still accounted for. Default is "visible":
                // a core started while the UI is open (the common path) schedules nothing
                // until the app is actually paused.
                registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
                    override fun onActivityResumed(activity: Activity) {
                        io.flrone.bridge.HeadlessMemoryRuntime.setUiVisible(true)
                        // The runtime publisher's cadence: 1 Hz while a window draws, the
                        // hidden heartbeat otherwise (BackgroundCadence). A resume wakes it
                        // for an immediate frame.
                        FlroneBridge.setUiVisible(true)
                    }

                    override fun onActivityPaused(activity: Activity) {
                        io.flrone.bridge.HeadlessMemoryRuntime.setUiVisible(false)
                        FlroneBridge.setUiVisible(false)
                    }

                    // The other lifecycle arms carry no visibility fact.
                    override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit
                    override fun onActivityStarted(activity: Activity) = Unit
                    override fun onActivityStopped(activity: Activity) = Unit
                    override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit
                    override fun onActivityDestroyed(activity: Activity) = Unit
                })
            }
            // Zero cross-process: the core, the widgets and the tile all live beside the UI now
            // (the manifest no longer pins anything to :bg), so the old :bg-only setup runs here.
            if (isMainProcess || isBgProcess) {
                updateNotificationChannels()
                // Heal widgets left "Connected" by a killed service.
                Widgets.push(this)
                // CORE-07/T7-12: the platform registration (Core.setPlatform) and the
                // Go setup (CoreRuntime.setup) moved to CoreRuntime.start() above; they
                // run on its worker, before the log sink is installed, so early core
                // lines still arrive through platform_request.
                //
                // The single global rule table has no profile-default repair: the build always starts
                // from the built-in Default (`route.final = proxy`) and attaches the table. The old
                // route-document repair belonged to the retired multi-profile model.
            }

            // fix multi process issue in Android 9+
            JavaUtil.handleWebviewDir(this)

            runOnDefaultDispatcher {
                // Cold-start disk work: the settings/markers documents' two
                // stats (and first-install seed) do not block the first frame.
                SettingsJsonStore.ensure()
                // The Clash API's switch and secret are one state (ControllerSecret): an install that
                // saved "on with no secret" gets one generated and persisted, and a secret kept for
                // an API that is off is dropped. Idempotent and done off the main thread so the cold
                // start does not pay a settings read/write before the first frame; the settings write
                // path repeats the repair, so a start from a tile/boot is covered too.
                runCatching { DataStore.ensureClashApiSecret() }
                    .onFailure { Logs.w("settings: clash api secret repair skipped: ${it.message}") }
                PackageCache.register()
                PackageCache.prewarm()
                cleanWebview()
            }
        }

        if (isMainProcess) {
            Theme.apply(this)
            Theme.applyNightTheme()
            AppLocale.apply()
            UpdateManager.onAppStart(this)
            runOnDefaultDispatcher {
                DefaultNetworkListener.start(this) {
                    // A real transition, not the first answer and not a
                    // capabilities refresh of the same network. The kernel's own
                    // interface monitor already resets on an interface change; this
                    // covers the rest (a new Wi-Fi, a new cell) and is the behaviour
                    // the setting names.
                    val previous = underlyingNetwork
                    underlyingNetwork = it
                    // Keep the running VPN's underlying-network list in step with
                    // the system default. setUnderlyingNetworks was only called
                    // while building the tun, so after a handoff the VPN still
                    // named the lost network and ConnectivityService dropped its
                    // INTERNET capability — apps that wait for a usable network
                    // stayed on "waiting for network connection". Null (a loss)
                    // returns the VPN to following the system default.
                    runCatching { DataStore.vpnService?.updateUnderlyingNetwork() }
                        .onFailure { error ->
                            Logs.w("network: update underlying network failed: ${error.message}")
                        }
                    // The timing guard lives with the stamps it reads: a change
                    // older than the running tunnel, or one already answered, is
                    // not reset for.
                    io.flrone.bridge.KernelActions.resetConnectionsForNetworkChange(
                        DataStore.networkChangeResetConnections,
                        previous,
                        it,
                        io.flrone.bridge.KernelActions.resetClock(),
                    )
                }
            }
            // The icon pack of the removed custom icon feature; a no-op once it is gone.
            runOnDefaultDispatcher { File(filesDir, "custom_icon").deleteRecursively() }
            // The sing-box dashboard is unpacked out of the APK once per install (46 files, a few
            // megabytes). Doing it here instead of at the first connect keeps those copies off the
            // one path the user is waiting on: `config.build` runs it, and only the stamp check
            // remains by the time the tunnel is asked for.
            if (DataStore.apiDashboardEnabled) {
                runOnDefaultDispatcher { SingBoxDashboard.install() }
            }
            Widgets.watchSelection(this)
        }

        if (BuildConfig.DEBUG) {
            System.setProperty(DEBUG_PROPERTY_NAME, DEBUG_PROPERTY_VALUE_ON)
            // Scope the thread policy to the UI process. A future dedicated :bg process (the
            // manifest currently declares none) legitimately does disk/network on its own thread;
            // flagging it would only produce noise that hides real UI regressions.
            if (isMainProcess) {
                StrictMode.setThreadPolicy(
                    StrictMode.ThreadPolicy.Builder()
                        .detectDiskReads()
                        .detectDiskWrites()
                        .detectNetwork()
                        .penaltyLog()
                        .build()
                )
            }
            StrictMode.setVmPolicy(
                StrictMode.VmPolicy.Builder()
                    .detectLeakedSqlLiteObjects()
                    .detectLeakedClosableObjects()
                    .detectLeakedRegistrationObjects()
                    .penaltyLog()
                    .build()
            )
        }
    }

    /**
     * Bettbox's background-GC strategy on Android: the system's own memory-pressure signal is the
     * trigger, and the response is proportional to how urgent the signal is. Runs in both the UI and
     * the :bg process; ART's trim only touches the Java heap, so the Go core's own allocator is left
     * alone.
     */
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        // The UI hears about it first (it can drop decoded images), then ART gets the hint; the
        // policy itself lives in FlroneMemory so the bridge and the application cannot drift apart.
        FlroneMemory.onTrim(level)
    }

    override fun onLowMemory() {
        super.onLowMemory()
        FlroneMemory.onLowMemory()
    }

    override fun onConfigurationChanged(newConfig: Configuration) {
        super.onConfigurationChanged(newConfig)
        updateNotificationChannels()
    }

    // Enqueueing (RemoteWorkManagerService) and SystemJobService live in the main process, so the reschedule after a
    // reboot, force-stop or update (ForceStopRunnable, default process only) must run there too; workers hop to :bg.
    override fun getWorkManagerConfiguration(): WorkConfiguration {
        return WorkConfiguration.Builder()
            .setDefaultProcessName(BuildConfig.APPLICATION_ID)
            .build()
    }

    @SuppressLint("InlinedApi")
    companion object {

        lateinit var application: SagerNet

        val isTv by lazy {
            uiMode.currentModeType == Configuration.UI_MODE_TYPE_TELEVISION ||
                application.packageManager.hasSystemFeature(PackageManager.FEATURE_LEANBACK)
        }

        val configureIntent: (Context) -> PendingIntent by lazy {
            {
                PendingIntent.getActivity(
                    it,
                    0,
                    // The ported interface is the app's only screen (batch L0).
                    Intent(
                        application, io.flrone.flutter.FlroneActivity::class.java
                    ).setFlags(Intent.FLAG_ACTIVITY_REORDER_TO_FRONT),
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
                )
            }
        }
        val activity by lazy { application.getSystemService<ActivityManager>()!! }
        val clipboard by lazy { application.getSystemService<ClipboardManager>()!! }
        val connectivity by lazy { application.getSystemService<ConnectivityManager>()!! }
        val notification by lazy { application.getSystemService<NotificationManager>()!! }
        val user by lazy { application.getSystemService<UserManager>()!! }
        val uiMode by lazy { application.getSystemService<UiModeManager>()!! }
        val power by lazy { application.getSystemService<PowerManager>()!! }

        /** The clip travels as UTF-16 in one binder transaction, whose buffer (about 1 MB) the process shares. */
        const val MAX_CLIP_CHARS = 400_000

        /** False when the text is over [MAX_CLIP_CHARS] or the clipboard refused it. */
        fun trySetPrimaryClip(clip: String): Boolean {
            if (clip.length > MAX_CLIP_CHARS) return false
            return try {
                clipboard.setPrimaryClip(ClipData.newPlainText(null, clip))
                true
            } catch (e: RuntimeException) {
                Logs.w(e)
                false
            }
        }

        fun updateNotificationChannels() {
            if (Build.VERSION.SDK_INT >= 26) @RequiresApi(26) {
                // Bettbox's opt-in keep-alive pair: the high-importance variants
                // of the two service channels. IMPORTANCE_HIGH keeps the service
                // prominent on ROMs that demote minimal foreground notifications;
                // the channel itself is silent (no sound, no vibration, no badge).
                fun highChannel(id: String, name: CharSequence) = NotificationChannel(
                    id, name, NotificationManager.IMPORTANCE_HIGH
                ).apply {
                    setShowBadge(false)
                    setSound(null, null)
                    enableVibration(false)
                }
                notification.createNotificationChannels(
                    listOf(
                        NotificationChannel(
                            "service-vpn",
                            application.getText(R.string.service_vpn),
                            if (Build.VERSION.SDK_INT >= 28) NotificationManager.IMPORTANCE_MIN
                            else NotificationManager.IMPORTANCE_LOW
                        ),   // #1355
                        NotificationChannel(
                            "service-proxy",
                            application.getText(R.string.service_proxy),
                            NotificationManager.IMPORTANCE_LOW
                        ),
                        highChannel("service-vpn-high", application.getText(R.string.service_vpn_high)),
                        highChannel("service-proxy-high", application.getText(R.string.service_proxy_high)),
                        NotificationChannel(
                            "service-subscription",
                            application.getText(R.string.service_subscription),
                            NotificationManager.IMPORTANCE_DEFAULT
                        ), NotificationChannel(
                            "connection-test",
                            application.getText(R.string.connection_test),
                            NotificationManager.IMPORTANCE_DEFAULT
                        ), NotificationChannel(
                            PlatformNotifications.CHANNEL_WARNINGS,
                            application.getText(R.string.channel_warnings),
                            NotificationManager.IMPORTANCE_DEFAULT
                        )
                    )
                )
            }
        }

        /**
         * The service-engine args for the next [startService] call. A tile / boot / always-on start
         * sets "quick" (and "boot" for boot) so the kernel engine launches silently; a UI start
         * passes nothing. Consumed by BaseService.startProxy via [takePendingEngineArgs].
         */
        @Volatile
        private var pendingEngineArgs: List<String> = emptyList()

        fun takePendingEngineArgs(): List<String> {
            val args = pendingEngineArgs
            pendingEngineArgs = emptyList()
            return args
        }

        /**
         * Stops the foreground service class the current mode does not name. One tunnel at a
         * time: that is why a mode switch cannot leave the previous class up.
         *
         * [startChosenService] is the start-path owner; `VpnService.onStartCommand` calls this
         * too because an always-on VPN is started by the platform, not by a start call.
         */
        fun stopOtherService() {
            // T7-03: the bare stopService destroy runs the target's own
            // `teardownAfterDestroy()` tail (receiver/job, and the shared
            // slots only while that instance still owns them), so a mode
            // switch cannot leave the old instance's state behind.
            application.stopService(Intent(application, ServiceClasses.other(DataStore.serviceMode)))
        }

        /**
         * The single owner of "start a service": every path funnels here — the UI bridge, the
         * tile/boot/widget quick start, the boot receiver and the VPN consent activity's fallback.
         * The class comes from the saved service mode, and the *other* class
         * is stopped first: FlClash's ServiceController does the same (ServiceController.kt:81-85,
         * 134-141) because a mode switch otherwise leaves the previous tunnel running while the
         * app, its notification and the kernel all report the new mode. Stopping a service that is
         * not running is a no-op.
         */
        private fun startChosenService(args: List<String>?) {
            stopOtherService()
            val intent = Intent(application, ServiceClasses.forMode(DataStore.serviceMode))
            if (args != null) {
                intent.putStringArrayListExtra(EXTRA_ENGINE_ARGS, ArrayList(args))
            }
            ContextCompat.startForegroundService(application, intent)
        }

        /** Silent background start (tile, quick tile, always-on VPN, widget). */
        fun startServiceQuick(boot: Boolean = false) {
            pendingEngineArgs = buildList {
                add(EngineStartArgs.QUICK)
                if (boot) add(EngineStartArgs.BOOT)
            }
            startService()
        }

        fun startService() = startChosenService(null)

        /** Starts the service carrying explicit engine args in the intent extras. */
        fun startService(args: List<String>) = startChosenService(args)

        const val EXTRA_ENGINE_ARGS = "io.flrone.service.engine_args"

        /** The silent-start flags of [intent], or null. ArrayList extras avoid the
         *  String[] / Serializable overload ambiguity of putExtra. */
        fun engineArgsFrom(intent: Intent?): Array<String>? =
            intent?.getStringArrayListExtra(EXTRA_ENGINE_ARGS)?.toTypedArray()

        fun reloadService() =
            application.sendBroadcast(Intent(Action.RELOAD).setPackage(application.packageName))

        fun stopService() =
            application.sendBroadcast(Intent(Action.CLOSE).setPackage(application.packageName))

        var underlyingNetwork: Network? = null

        var appVersionNameForDisplay = {
            var n = BuildConfig.VERSION_NAME
            if (!isOss) {
                n += " ${BuildConfig.FLAVOR}"
            }
            if (BuildConfig.DEBUG) {
                n += " DEBUG"
            }
            n
        }()
    }

}
