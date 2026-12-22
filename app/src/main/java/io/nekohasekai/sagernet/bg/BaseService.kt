package io.nekohasekai.sagernet.bg

import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.os.*
import android.widget.Toast
import io.flrone.bridge.FlroneBridge
import io.nekohasekai.sagernet.Action
import io.nekohasekai.sagernet.BootReceiver
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.appwidget.Widgets
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.ProfileOrder
import io.nekohasekai.sagernet.ktx.*
import io.nekohasekai.sagernet.utils.DefaultNetworkListener
import io.nekohasekai.sagernet.utils.PlatformNotifications
import io.nekohasekai.sagernet.utils.WifiStateAccess
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import moe.matsuri.nb4a.utils.Util

class BaseService {

    /**
     * Pure decision for [Data.onStartCommand]'s two remembered start attributes. A sticky
     * restart arrives with a null intent: nothing in that command says "user" or "always-on",
     * so the previous engine args / always-on bit must carry over or the boot gate mistakes
     * the restart for a deliberate start. Every other command (a fresh explicit start, a
     * tile/boot/widget start, and VpnService's platform always-on start) supplies its own
     * truth: an empty [newArgs] means "this start carries no silent flags", and [newAlwaysOn]
     * comes from the intent action.
     */
    internal object StartAttributes {
        @JvmStatic
        fun engineArgs(
            newArgs: List<String>?,
            previousArgs: List<String>,
        ): List<String> = if (newArgs == null) previousArgs else newArgs

        @JvmStatic
        fun alwaysOnStart(
            newAlwaysOn: Boolean,
            previousAlwaysOn: Boolean,
            hasIntent: Boolean,
        ): Boolean = if (hasIntent) newAlwaysOn else previousAlwaysOn

        /**
         * Whether this command is the system's START_STICKY restart (a null intent): the run was
         * live when the last process died, so *the service itself* has to rebuild the core (T7-02).
         * A non-null intent — the user's start, a tile/boot/widget start, the platform's always-on
         * start — always carries its own answer, even when it carries no engine args at all.
         */
        @JvmStatic
        fun stickyRestart(hasIntent: Boolean): Boolean = !hasIntent
    }

    enum class State(
        val canStop: Boolean = false,
        val started: Boolean = false,
        val connected: Boolean = false,
    ) {
        /**
         * Idle state is only used by UI and will never be returned by BaseService.
         */
        Idle, Connecting(true, true, false), Connected(true, true, true), Stopping, Stopped,
    }

    interface ExpectedException

    class Data internal constructor(private val service: Interface) {
        var state = State.Stopped

        /**
         * Whether the Dart kernel has reported this run's core as started (`state.markRunning`).
         *
         * The kernel's own start runs in parallel with [startProxyBody]'s notification work, so the
         * report can land *before* the tail announces `Connecting`. This latch carries it across that
         * window instead of dropping it and leaving the service stuck at `Connecting`. Cleared when a
         * start begins, and when the kernel reports nothing running any more. Written on the main
         * thread (from the service bridge); `@Volatile` for the body's read off it.
         */
        @Volatile
        var kernelRunning = false

        /**
         * The running profile's id and display name. The Dart kernel (in the UI engine, or the native owner when
         * no UI is attached) owns the core, so there is no host-side ProxyInstance any more: notifications, widgets
         * and the bridge read these instead.
         */
        var runningProfileId: Long = 0L
        var runningProfileName: String = ""

        var notification: ServiceNotification? = null
        var wifiMonitor: WifiStateAccess.Monitor? = null

        /** The engine args of the last start intent ("quick"/"boot"), kept for in-place restarts. */
        var engineArgs: List<String> = emptyList()

        /**
         * Whether the last start command was the platform's always-on VPN start rather than one the
         * app issued (`BootGate.isPlatformAlwaysOnStart`: the platform passes the
         * `android.net.VpnService` action, every app start passes none). Such a start carries no
         * engine args, so the boot gate needs this bit to tell it apart from a user start. Kept
         * beside [engineArgs] for the same reason: an in-place restart calls `startProxy()` later
         * without an intent.
         */
        var alwaysOnStart = false

        /**
         * Whether the command that brought this service up was the system's START_STICKY restart
         * (a null intent, see [StartAttributes.stickyRestart]).
         *
         * A sticky restart is nobody's request — the system just resumed a run that was live — so
         * it must be treated like the automatic starts ([io.flrone.bridge.BootGate.isAutomaticStart]):
         * the service rebuilds the core itself. Before T7-02 it was classified as a user start,
         * took no start branch, and stayed `Connecting` with no core while the system believed the
         * service was restored.
         */
        var stickyRestart = false

        val receiver = broadcastReceiver { ctx, intent ->
            when (intent.action) {
                Action.RELOAD -> service.reload()
                Action.CLOSE -> service.stopRunner()
                Action.SWITCH_NEXT -> service.switchRelative(1)
                Action.SWITCH_PREVIOUS -> service.switchRelative(-1)
                Action.SWITCH_PROFILE -> service.switchProfile(intent.getLongExtra(Action.EXTRA_PROFILE_ID, 0L))
                Action.REFRESH_WIFI_STATE -> afterStart { io.flrone.bridge.FlroneKernel.onWifiChanged?.invoke() }

                // The running core belongs to Dart, so the reset goes through the
                // process-wide action bus. This used to only collapse the shade and
                // toast "done" without resetting anything, so the button reported a
                // success it never performed. The dispatch is fire-and-forget, so the
                // text says the reset was asked for, not that it finished.
                Action.RESET_UPSTREAM_CONNECTIONS -> runOnMainDispatcher {
                    Util.collapseStatusBar(ctx)
                    io.flrone.bridge.KernelActions.resetConnections()
                    Toast.makeText(ctx, R.string.reset_connections, Toast.LENGTH_SHORT).show()
                }
            }
        }

        /** Runs [block] once a start in progress is over. */
        private fun afterStart(block: () -> Unit) {
            val job = connectingJob?.takeIf { it.isActive } ?: return block()
            runOnMainDispatcher {
                job.join()
                block()
            }
        }

        var closeReceiverRegistered = false
        var connectingJob: Job? = null

        /** The headless in-place reload; cancelled by [stopRunner]/[teardownAfterDestroy] like [connectingJob]. */
        var reloadJob: Job? = null

        /** A plain stop asked for while a restart was stopping the old core: the restart ends stopped instead. */
        var stopRequested = false

        /**
         * A start asked for while the core was still stopping.
         *
         * `onStartCommand` used to answer `START_STICKY` and do nothing whenever the state was not
         * Stopped — including Stopping. A start inside that window therefore never built a proxy
         * and never re-registered the VpnService, so Dart's `startServiceAndAwaitTun` polled a null
         * `vpnService` for its full 8 s budget and failed with "VpnService did not start within 8s"
         * on a simple stop-then-start. Recording the request lets the stop's tail start the proxy.
         */
        var startRequested = false

        fun changeState(s: State, msg: String? = null) {
            if (state == s && msg == null) return
            state = s
            DataStore.serviceState = s
            // Service + UI share one process: publish straight into the bridge instead of
            // dispatching a stateChanged callback over the (now removed) ISagerNetService binder.
            FlroneBridge.onServiceState(s, msg)
            Widgets.push(service as Context)
            // No AIDL callback to the tile: a listening-state request is enough for the tile to
            // re-read DataStore directly.
            TileUpdater.refresh(service as Context)
        }
    }

    interface Interface {
        val data: Data
        val tag: String
        fun createNotification(profileName: String): ServiceNotification

        /** No bound service any more: the UI, widget and tile all read DataStore in this process. */
        fun onBind(intent: Intent): IBinder? = null

        fun reload() {
            // A UI kernel binds the callback; with no UI engine the platform
            // reload must rebuild natively instead of being silently dropped.
            val callback = io.flrone.bridge.FlroneKernel.onReloadWanted
            if (callback != null) callback() else reloadNative()
        }

        /**
         * Runs [id] instead of the current profile, staying in the foreground; the running profile is left alone.
         *
         * T7-07/KB-07: the notification button, the widget and the tile all reach here through a
         * broadcast receiver, i.e. on the main looper, and every settings key is a whole-document
         * read-modify-write plus fsync. The selection used to rewrite `settings.json` three times
         * on that thread in the middle of a node switch (once below, twice in
         * [io.flrone.bridge.FlroneBridge.onSelectedProfile]), which is jank the user feels as the
         * notification hesitating. The write is one batched document write now, and the whole
         * hop — group walk included, it reads the profile document — runs on IO.
         */
        fun switchProfile(id: Long) {
            if (id <= 0L) return
            runOnIoDispatcher { applySwitch(id) }
        }

        /** The IO half of [switchProfile]; [switchRelative] uses it after its group walk. */
        private fun applySwitch(id: Long) {
            // A UI that already mirrored the selection into the store (its own path writes both
            // keys before broadcasting) must not pay for a second whole-document write here.
            if (DataStore.selectedProxy != id || DataStore.currentProfile != id) {
                FlroneBridge.onSelectedProfile(id)
            }
            val s = data.state
            if (s.canStop && data.runningProfileId == id) return
            // Same-process replacement for cbSelectorUpdate: update the shared store and let the
            // bridge republish, so the tile/notification and the UI all see the new selection.
            // The UI kernel owns the core: a profile change is a rebuild, not a selector
            // flip. Asking it here is what makes this platform path reach the same
            // `config.prepare` + Dart selection projection as a UI choice (ADR 0008 S4).
            val callback = io.flrone.bridge.FlroneKernel.onReloadWanted
            if (callback != null) callback() else reloadNative()
            TileUpdater.refresh(this as Context)
            Widgets.push(this as Context)
        }

        /** The neighbour [step] away in the group of the selected profile, wrapping around. */
        fun switchRelative(step: Int) {
            // The group walk reads the profile document ([ProfileOrder.neighbour]): off the main
            // thread for the same reason the write is (T7-07/KB-07).
            runOnIoDispatcher {
                val current = DataStore.selectedProxy.takeIf { it > 0L }
                    ?: data.runningProfileId.takeIf { it > 0L } ?: return@runOnIoDispatcher
                val target = ProfileOrder.neighbour(current, step) ?: return@runOnIoDispatcher
                applySwitch(target.id)
            }
        }

        /**
         * Headless reload: no UI engine exists to bind the callback, so rebuild
         * the accepted config from the documents and restart the process core.
         * Runs off main; a failure takes the service down instead of leaving a
         * stale core that looks alive.
         */
        private fun reloadNative() {
            val ctx = this as Context
            val owner = io.flrone.bridge.NativeCoreOwner.process()
            if (!owner.hasNativeCore) return
            // Tracked like the start job: a stop/destroy must be able to cancel a reload that
            // is still before its native start, or it revives a core after the tun is gone.
            data.reloadJob?.cancel()
            val job = CoroutineScope(Dispatchers.Default).launch {
                try {
                    // The JNI close may block; a stop that began meanwhile owns the outcome.
                    owner.close()
                    ensureActive()
                    if (!data.state.canStop) return@launch
                    val accepted = io.flrone.bridge.NativeConfigBuild.build()
                    if (accepted == null) {
                        failRunner("${ctx.getString(R.string.service_failed)}: reload has no usable config")
                        return@launch
                    }
                    when (owner.start(accepted.coreConfig, accepted.identity)) {
                        is io.flrone.bridge.NativeCoreOwner.StartResult.Started,
                        is io.flrone.bridge.NativeCoreOwner.StartResult.AlreadyRunning,
                        -> KernelRunningState.markRunning(accepted.involvedProfileIds)

                        is io.flrone.bridge.NativeCoreOwner.StartResult.Failed -> {
                            failRunner("${ctx.getString(R.string.service_failed)}: native reload failed")
                        }
                    }
                } catch (_: CancellationException) {
                    // A stop cancelled this reload; its teardown owns the service.
                } catch (error: Throwable) {
                    Logs.w("service: native reload failed: ${error.message}")
                    failRunner("${ctx.getString(R.string.service_failed)} ${error.readableMessage}")
                } finally {
                    if (data.reloadJob === coroutineContext[Job]) data.reloadJob = null
                }
            }
            data.reloadJob = job
        }

        fun startRunner() {
            this as Context
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(Intent(this, javaClass))
            else startService(Intent(this, javaClass))
        }

        suspend fun killProcesses(): Throwable? {
            var cleanupError: Throwable? = null
            fun recordCleanupFailure(stage: String, error: Throwable) {
                if (cleanupError == null) {
                    cleanupError = error
                } else if (cleanupError !== error) {
                    cleanupError?.addSuppressed(error)
                }
                Logs.w("ServiceLifecycleTrace stage=$stage failed type=${error.javaClass.name} message=${error.message}")
            }
            // W5b2 stop ordering: close the process-owned native core before
            // the VpnService releases its tun fd (VpnService.killProcesses
            // runs its own close first, then releaseTun). The JNI close may
            // block, and this suspend function is invoked on the main looper
            // from stopRunner, so hop off main. No-op when no core is owned.
            try {
                withContext(Dispatchers.IO) {
                    // Capture before the crossing: a start that reserved a
                    // newer generation while this stop was scheduled must
                    // survive the stale close (CORE-02).
                    io.flrone.bridge.NativeCoreOwner.closeProcess(
                        io.flrone.bridge.NativeCoreOwner.currentGeneration(),
                    )
                }
            } catch (error: Throwable) {
                recordCleanupFailure("native-core-close", error)
            }
            try {
                data.wifiMonitor?.stop()
            } catch (error: Throwable) {
                recordCleanupFailure("wifi-monitor-stop", error)
            } finally {
                data.wifiMonitor = null
            }
            try {
                DefaultNetworkListener.stop(this)
            } catch (error: Throwable) {
                recordCleanupFailure("network-listener-stop", error)
            }
            // There is no host-owned box to close: the Dart kernel (or the native owner when no
            // UI is attached) owns and closes the core itself (onStopWanted in stopRunner).
            return cleanupError
        }

        /**
         * A restart keeps the service, its notification and the receiver: the new core starts in place, so a switch
         * from the notification or a widget never needs another foreground-service start from the background.
         */
        fun stopRunner(restart: Boolean = false, msg: String? = null) {
            // T7-03's ownership rule (see [teardownAfterDestroy]): the shared slots, the published
            // state and the process core belong to the instance that took the registration.
            // `VpnService.onStartCommand` brings a fresh instance up only to stop it again when
            // the app is not in VPN mode, and that stop used to null the live ProxyService's
            // registration, publish `Stopping` for a tunnel it does not own, and run
            // [killProcesses] — which closes the *process-wide* native core, i.e. the proxy tunnel
            // that was running. An instance that never started owns nothing here: stop it.
            if (!restart && data.state == State.Stopped && DataStore.baseService !== this) {
                (this as Service).stopSelf()
                return
            }
            DataStore.baseService = null
            DataStore.vpnService = null

            if (data.state == State.Stopping) {
                // the old core now closes off the main thread, so a Stop can arrive in the middle of a restart
                if (!restart) data.stopRequested = true
                return
            }
            this as Service

            data.stopRequested = false
            data.changeState(State.Stopping)
            val originalMessage = msg

            runOnMainDispatcher {
                // A platform stop reaches the UI kernel through the bound
                // callback. A restart keeps its core — it is an in-place
                // rebuild, not a stop.
                if (!restart) io.flrone.bridge.FlroneKernel.onStopWanted?.invoke(0L)
                var cleanupError: Throwable? = null
                fun recordCleanupFailure(stage: String, error: Throwable) {
                    if (cleanupError == null) {
                        cleanupError = error
                    } else if (cleanupError !== error) {
                        cleanupError?.addSuppressed(error)
                    }
                    Logs.w(
                        "ServiceStopTrace stage=$stage failed type=${error.javaClass.name} " +
                            "message=${error.message}"
                    )
                }

                try {
                    data.connectingJob?.cancelAndJoin() // ensure stop connecting first
                } catch (error: Throwable) {
                    recordCleanupFailure("connecting-job-cancel", error)
                } finally {
                    data.connectingJob = null
                }

                try {
                    // Same for a headless reload: it may still be before its native start.
                    data.reloadJob?.cancelAndJoin()
                } catch (error: Throwable) {
                    recordCleanupFailure("reload-job-cancel", error)
                } finally {
                    data.reloadJob = null
                }

                var keepNotification = restart && data.notification != null
                if (keepNotification) {
                    try {
                        data.notification?.postNotificationTitle(getString(R.string.notification_switching))
                    } catch (error: Throwable) {
                        recordCleanupFailure("notification-title", error)
                    }
                } else {
                    try {
                        data.notification?.destroy()
                    } catch (error: Throwable) {
                        recordCleanupFailure("notification-destroy", error)
                    } finally {
                        data.notification = null
                    }
                }

                try {
                    killProcesses()?.let { recordCleanupFailure("process-cleanup", it) }
                } catch (error: Throwable) {
                    recordCleanupFailure("process-cleanup-boundary", error)
                }

                val stopInstead = restart && data.stopRequested
                data.stopRequested = false
                if (stopInstead && keepNotification) {
                    keepNotification = false
                    try {
                        data.notification?.destroy()
                    } catch (error: Throwable) {
                        recordCleanupFailure("notification-destroy", error)
                    } finally {
                        data.notification = null
                    }
                }
                val finishRestart = restart && !stopInstead

                if (!keepNotification) {
                    try {
                        if (data.closeReceiverRegistered) {
                            unregisterReceiver(data.receiver)
                        }
                    } catch (error: Throwable) {
                        recordCleanupFailure("receiver-unregister", error)
                    } finally {
                        data.closeReceiverRegistered = false
                    }
                    PlatformNotifications.cancelWifiRulesInactive(this@Interface)
                }
                data.runningProfileId = 0L
                data.runningProfileName = ""

                if (cleanupError != null) {
                    Logs.w("ServiceStopTrace stage=cleanup failed suppressed=${cleanupError?.suppressed?.size} " +
                        "originalMessagePreserved=${originalMessage != null}")
                }

                try {
                    data.changeState(State.Stopped, originalMessage)
                } catch (error: Throwable) {
                    recordCleanupFailure("state-stopped", error)
                }

                try {
                    // A start that arrived while this stop was running was recorded by
                    // onStartCommand; honour it here instead of stopping the service the caller
                    // just asked to start (which used to surface as an 8 s "VpnService did not
                    // start" timeout). Cleared first so a failed start does not loop.
                    val resumeStart = data.startRequested
                    data.startRequested = false
                    when {
                        keepNotification -> startProxy()
                        finishRestart -> startRunner()
                        resumeStart -> startProxy()
                        else -> {
                            // The engine stays for the life of the process: it owns the kernel's
                            // Dart state (action completers, subscriptions) and destroying it here
                            // would race the `service.stop` reply the kernel is still awaiting.
                            stopSelf()
                        }
                    }
                } catch (error: Throwable) {
                    recordCleanupFailure("service-finish", error)
                    if (keepNotification) {
                        failRunner("${getString(R.string.service_failed)} ${error.readableMessage}")
                    }
                }
            }
        }

        /**
         * A start that failed: MainActivity keeps showing [message] until the next start, also on a later visit, and
         * offers the DNS settings with it when [dnsSettings], a start without the rule-sets when [ruleSets].
         */
        fun failRunner(message: String, dnsSettings: Boolean = false, ruleSets: Boolean = false) {
            if (data.state != State.Stopping) {
                DataStore.serviceError = message
                DataStore.serviceErrorDns = dnsSettings
                DataStore.serviceErrorGeo = false
                DataStore.serviceErrorRuleSets = ruleSets
            }
            stopRunner(false, message)
        }

        suspend fun lateInit() {
            data.notification?.postConnected()
        }

        /**
         * Dart pushes the kernel's status snapshot over `state.stats` once a second. This is the only
         * source of the notification's speed line and the widget now: the service owns no
         * traffic-meter producer since the kernel moved into the engine.
         */
        fun publishKernelStats(stats: io.nekohasekai.sagernet.aidl.SpeedDisplayData) {
            val context = this as Context
            // T7-04: neither sink needs the main thread — the builder is serialized by its own
            // lock, and NotificationManager/AppWidgetManager accept calls from any thread — while
            // the render reads settings (title/body templates, the speed toggles), which is a
            // settings.json stat pair per second if it runs where the status feed arrives. The
            // feed is a 1 Hz channel message, so the hop used to put that read on the main thread.
            runOnIoDispatcher {
                data.notification?.apply {
                    // Screen state owns this line (ServiceNotification's screen-on/off receiver):
                    // a sleeping screen does not re-render the notification.
                    if (listenPostSpeed) postNotificationSpeedUpdate(stats)
                }
                // The widget applies its own cadence gate on top of the 1 Hz feed
                // (BackgroundCadence: 1 s interactive, 5 s screen-off, slower on a low-RAM
                // device), so a sleeping device stops paying a widget render per second.
                Widgets.pushSpeed(context, stats.txRateProxy, stats.rxRateProxy)
            }
        }

        /**
         * A notification setting (buttons, show-group) changed while the service runs: the
         * General page promises these apply on the next notification update with no restart,
         * and the buttons plus the group name in the title are exactly the two things that
         * used to wait for a reconnect.
         */
        suspend fun applyNotificationSettings() {
            val notification = data.notification ?: return
            // The title bakes the group name in at connect time (genTitle); re-derive it so a
            // showGroupInNotification flip reaches the notification now.
            val profile = io.nekohasekai.sagernet.database.ProfileManager.getProfile(
                data.runningProfileId.takeIf { it > 0L } ?: DataStore.selectedProxy,
            )
            if (profile != null) {
                data.runningProfileName = ServiceNotification.genTitle(profile)
            }
            notification.updateActions()
            notification.postNotificationTitle(data.runningProfileName)
            // A high-priority flip needs a new channel, which only a re-promotion
            // can apply; the call is a no-op when the channel already matches.
            notification.applyChannelIfNeeded()
        }

        /**
         * T7-03: the tail that destroy paths bypassing [stopRunner] must still
         * run (`SagerNet.stopOtherService`, a system reclaim, `onDestroy`).
         * Idempotent, and split by ownership on purpose:
         *
         *  * this instance's own resources — the action receiver, the
         *    connecting job, the Wi-Fi monitor — are always released, so a
         *    destroyed instance can no longer answer broadcasts or mutate
         *    state through a stale job;
         *  * the shared slots ([DataStore.baseService], [DataStore.vpnService]
         *    and the published state) are cleared **only while this instance
         *    still owns them**: an old instance destroyed after a newer one
         *    took over must not null the new registration or stomp
         *    `serviceState` back to Stopped.
         */
        fun teardownAfterDestroy() {
            val service = this as Service
            val job = data.connectingJob
            data.connectingJob = null
            job?.cancel()
            val reload = data.reloadJob
            data.reloadJob = null
            reload?.cancel()
            if (data.closeReceiverRegistered) {
                try {
                    service.unregisterReceiver(data.receiver)
                } catch (_: Exception) {
                    // The system may have unregistered it already; idempotent.
                }
                data.closeReceiverRegistered = false
            }
            val monitor = data.wifiMonitor
            data.wifiMonitor = null
            runCatching { monitor?.stop() }
            if (DataStore.baseService === this) {
                DataStore.baseService = null
                data.changeState(State.Stopped)
            }
            if (this is VpnService && DataStore.vpnService === this) {
                DataStore.vpnService = null
            }
        }

        /**
         * Wi-Fi rules (route, DNS or rule-set ones) need location access and a fresh Wi-Fi state on roaming.
         * The core that re-reads the state is Dart's; only the Android callback lives here.
         */
        fun watchWifiRules(enabled: Boolean) {
            this as Context
            if (!enabled) {
                data.wifiMonitor?.stop()
                data.wifiMonitor = null
                PlatformNotifications.cancelWifiRulesInactive(this)
                return
            }
            // A reload asks again for a monitor that is already watching: rebuilding it would
            // drop a change that lands between unregister and register.
            if (data.wifiMonitor != null) return
            data.wifiMonitor = WifiStateAccess.Monitor(this) {
                io.flrone.bridge.FlroneKernel.onWifiChanged?.invoke()
                if (WifiStateAccess.status(this) == WifiStateAccess.Status.OK) {
                    PlatformNotifications.cancelWifiRulesInactive(this)
                }
            }.also { it.start() }
            if (WifiStateAccess.status(this) == WifiStateAccess.Status.OK) {
                PlatformNotifications.cancelWifiRulesInactive(this)
            } else {
                PlatformNotifications.wifiRulesInactive(this)
            }
        }

        /** Always-on VPN starts the service by itself; without a profile it can only explain why nothing connects. */
        fun onNoProfile() {}

        fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
            DataStore.baseService = this
            // The start gate needs the silent-start flags even when an in-place restart
            // calls startProxy() later without an intent; keep the last ones. A null intent is
            // START_STICKY — preserve, do not clear. A new explicit intent supplies its own
            // args (empty when the user started it), which clears any previous quick/boot args.
            val previousArgs = data.engineArgs
            val newArgs = if (intent != null) SagerNet.engineArgsFrom(intent).orEmpty().toList() else null
            data.engineArgs = StartAttributes.engineArgs(newArgs, previousArgs)
            // A platform always-on start carries no engine args — only its action says it was not
            // the user. A sticky restart (no intent) has no action to read, so it inherits the
            // previous bit; a fresh user start clears it.
            data.alwaysOnStart = StartAttributes.alwaysOnStart(
                io.flrone.bridge.BootGate.isPlatformAlwaysOnStart(intent?.action),
                data.alwaysOnStart,
                intent != null,
            )
            // T7-02: remember that this resume was the system's, not the user's. It decides the
            // start branch below: a sticky restart has to rebuild the core itself.
            data.stickyRestart = StartAttributes.stickyRestart(intent != null)

            // START_STICKY: when the system reclaims the service under memory pressure it is
            // restarted with a null intent, so the proxy reconnects instead of silently dropping.
            // A user-initiated stop still ends it for good, because stopRunner() calls stopSelf().
            if (data.state != State.Stopped) {
                if (data.state == State.Stopping) data.startRequested = true
                return Service.START_STICKY
            }
            startProxy()
            return Service.START_STICKY
        }

        /** Starts the selected profile; the notification and the receiver of a restart are reused. */
        fun startProxy() {
            DataStore.baseService = this
            // Args come from the intent (tile/boot/widget silent start) or the
            // pending slot.
            val engineArgs = data.engineArgs.ifEmpty { SagerNet.takePendingEngineArgs() }
            // Single-engine cutover: this service never creates a Flutter
            // service engine. The process-scoped native owner (or the UI
            // engine's native start) is the only kernel path; automatic starts
            // build/replay their config below.
            startProxyNative(engineArgs)
            return
        }

        /**
         * W5b2 native-ownership start path. No service engine is created or
         * touched: the UI engine owns the core. A user start (no silent args)
         * only brings the service up and leaves it `Connecting`; the UI then
         * builds the config, calls `core.nativeStart` and reports
         * `state.markRunning`, which promotes it through [KernelRunningState].
         *
         * An automatic start — tile / boot / always-on, and the START_STICKY restart the system
         * issues after a reclaim (T7-02) — has no user behind it, so it replays the last accepted
         * config from [AppliedConfigStore] or builds one natively. A record whose fingerprint no
         * longer matches is stale, and a build cannot write the selection document while a UI
         * engine owns it: that is the one case where the start is handed to the attached UI
         * (T7-06), over the dedicated start channel that makes the UI run its own start (t13),
         * instead of failing closed and killing a start that may already be in flight.
         */
        private fun Interface.startProxyNative(engineArgs: List<String>) {
            val ctx = this as Context
            val data = data
            // Claim native ownership before any start work: the delayed
            // prewarm (3 s) or a racing document write must not create a
            // service engine that would later come up beside this core.
            io.flrone.bridge.NativeCoreOwner.process().uiKernelActive = true
            // The boot guard is engine-agnostic: a native tile/boot start must
            // not replay a launch that died before the UI came up either. A
            // held automatic start is answered by stopping the service (same
            // contract as the service-engine path below).
            val bootBlocked = io.flrone.bridge.BootGate.shouldSkipAutoStart(
                io.flrone.bridge.BootGate.mirrorFile(ctx.filesDir),
                System.currentTimeMillis(),
            )
            if (io.flrone.bridge.BootGate.shouldHoldStart(
                    engineArgs, data.alwaysOnStart, bootBlocked, data.stickyRestart,
                )
            ) {
                Logs.i("service: boot gate held the native automatic start")
                data.startRequested = false
                data.changeState(State.Stopped)
                DataStore.baseService = null
                (this as Service).stopSelf()
                return
            }
            data.kernelRunning = false
            // The native config build below can outlast the 5 s
            // startForegroundService window. Create the foreground notification
            // first; startProxyBody refreshes its title once the profile is
            // resolved.
            if (data.notification == null) {
                runCatching {
                    data.notification = createNotification(data.runningProfileName)
                }.onFailure {
                    Logs.w("service: early foreground notification failed: ${it.message}")
                }
            }
            // Register the live VpnService before any native start: the kernel
            // asks for the tun from inside startInstance.
            if (this is VpnService) DataStore.vpnService = this
            data.startRequested = false
            data.connectingJob?.cancel()
            val job = CoroutineScope(Dispatchers.Default).launch(
                start = CoroutineStart.LAZY,
            ) {
                try {
                    // T7-02: a sticky restart is automatic too. Nobody asked the app to start,
                    // and with no UI engine in the (new) process the service is the only owner
                    // that can rebuild the core, so it must take this branch instead of waiting for
                    // a Dart start that will never come.
                    if (io.flrone.bridge.BootGate.isAutomaticStart(
                            engineArgs, data.alwaysOnStart, data.stickyRestart,
                        )
                    ) {
                        val fingerprint = io.flrone.bridge.AppliedConfigStore.fingerprint()
                        // The fast path: the last accepted config still describes
                        // the current documents. The first run (or a stale record)
                        // builds one natively — no service engine exists to do it.
                        val accepted = io.flrone.bridge.NativeTileStart.fromStore(fingerprint)
                            ?: io.flrone.bridge.NativeConfigBuild.build()
                        if (accepted == null) {
                            // T7-06/t13: a UI engine owns the selection document, so the headless
                            // build is refused by design — the core can only come from that
                            // engine's own start. Bring the service up first (Connecting,
                            // notification, receiver) and hand the start over: with the service
                            // already `Connecting`, the UI's own start finds it up and does not
                            // post a second one.
                            startProxyBody()
                            awaitUiHandoffOrFail()
                            return@launch
                        }
                        val owner = io.flrone.bridge.NativeCoreOwner.process()
                        when (val started = owner.start(accepted.coreConfig, accepted.identity)) {
                            is io.flrone.bridge.NativeCoreOwner.StartResult.Started,
                            is io.flrone.bridge.NativeCoreOwner.StartResult.AlreadyRunning,
                            -> {
                                // The core is up: publish the kernel fact and promote the
                                // service through the one shared running-state rule.
                                KernelRunningState.markRunning(accepted.involvedProfileIds)
                                if (accepted.deferRuleSets) {
                                    // A deferred start left the uncached rule-sets empty and
                                    // there is no Dart kernel worker on this path to retry.
                                    val handle = when (started) {
                                        is io.flrone.bridge.NativeCoreOwner.StartResult.Started -> started.handle
                                        is io.flrone.bridge.NativeCoreOwner.StartResult.AlreadyRunning -> started.handle
                                        else -> 0L
                                    }
                                    io.flrone.bridge.NativeRuleSetUpdate.schedule(handle)
                                }
                            }
                            is io.flrone.bridge.NativeCoreOwner.StartResult.Failed -> {
                                Logs.w("service: native automatic start failed; stopping")
                                failRunner("${ctx.getString(R.string.service_failed)}: native core start failed")
                                return@launch
                            }
                        }
                    }
                    startProxyBody()
                    // T7-02: the tail guard. A start that neither rebuilt a core nor handed the
                    // start to a UI engine has nobody left to produce one — a sticky restart
                    // before this fix, or the consent fallback's plain start filed before the UI
                    // comes up. Bounded, so the service reports the failure instead of sitting in
                    // `Connecting` (and showing a notification for a tunnel that is not there).
                    awaitCoreOrFail()
                } catch (_: CancellationException) { // canceller's responsibility to call stopRunner
                } catch (exc: Throwable) {
                    Logs.w(exc)
                    failRunner("${ctx.getString(R.string.service_failed)} ${exc.readableMessage}")
                } finally {
                    // A newer start may have replaced this job; only the job
                    // that still owns the slot may clear it.
                    if (data.connectingJob === coroutineContext[Job]) {
                        data.connectingJob = null
                    }
                }
            }
            data.connectingJob = job
            job.start()
        }

        /**
         * T7-06/t13: the hand-off half of an automatic start whose native config build was
         * refused because a UI engine owns the selection document.
         *
         * Runs after [startProxyBody], so the service is `Connecting` with its receiver and
         * notification live — the state a start is in while it waits for a core. The attached UI
         * engine is asked through its own start channel ([io.flrone.bridge.FlroneKernel.onStartWanted],
         * answered by `KernelService.startService`: build the config, start the native core, report
         * `state.markRunning`), and the bounded wait then either sees that report or fails the
         * start with a visible error. No UI engine means no owner for this config: fail closed,
         * exactly as before the hand-off existed.
         */
        private suspend fun Interface.awaitUiHandoffOrFail() {
            val data = data
            // The body may have stopped the service itself (no usable profile): that stop owns the
            // outcome and there is nothing left to hand over.
            if (data.state != State.Connecting) return
            if (!KernelStartWatchdog.handsOffToUi(io.flrone.bridge.DartProfileWriter.attached())) {
                Logs.w("service: no usable config and no UI engine to build one; stopping")
                failRunner("${(this as Context).getString(R.string.service_failed)}: no usable config")
                return
            }
            if (awaitUiHandoff()) return
            Logs.w("service: the UI engine was asked to start the core and did not report; stopping")
            failRunner("${(this as Context).getString(R.string.service_failed)}: the core did not start")
        }

        /**
         * T7-06/t13: asks the attached UI engine to start the core and waits for its report.
         *
         * [KernelStartWatchdog.HandoffChannel.START] is the dedicated channel (t13): the UI runs its
         * own `KernelService.startService`, which is the only path that can build a config while the
         * UI owns the selection document. [KernelStartWatchdog.HandoffChannel.RELOAD] is the older
         * UI build's only hook, kept as a best effort — a reload needs a running core, so that wait
         * normally expires (the pre-t13 answer). `NONE` means nothing is bound at all: waiting out
         * the window would only delay the failure.
         *
         * Answers true only when the kernel actually reported running inside the window — anything
         * else stays a failure, so the service does not pretend a core exists.
         */
        private suspend fun Interface.awaitUiHandoff(): Boolean {
            val data = data
            val channel = KernelStartWatchdog.handoffChannel(
                hasStartChannel = io.flrone.bridge.FlroneKernel.onStartWanted != null,
                hasReloadChannel = io.flrone.bridge.FlroneKernel.onReloadWanted != null,
            )
            if (channel == KernelStartWatchdog.HandoffChannel.NONE) {
                Logs.w("service: the attached UI engine bound no start channel; not waiting")
                return false
            }
            Logs.i("service: automatic start handed to the attached UI engine ($channel)")
            val ask = when (channel) {
                KernelStartWatchdog.HandoffChannel.START -> io.flrone.bridge.FlroneKernel.onStartWanted
                KernelStartWatchdog.HandoffChannel.RELOAD -> io.flrone.bridge.FlroneKernel.onReloadWanted
                KernelStartWatchdog.HandoffChannel.NONE -> null
            }
            runCatching { ask?.invoke() }
                .onFailure { Logs.w("service: the UI hand-off channel failed: ${it.message}") }
            val outcome = KernelStartWatchdog.await(
                isRunning = { data.kernelRunning },
                isStopped = { data.state == State.Stopping || data.state == State.Stopped },
                windowMs = KernelStartWatchdog.UI_HANDOFF_WINDOW_MS,
                // The engine that owns the config is gone: waiting longer cannot start a core.
                isSuperseded = { !io.flrone.bridge.DartProfileWriter.attached() },
            )
            if (outcome != KernelStartWatchdog.Outcome.RUNNING) {
                Logs.w("service: the UI hand-off ended without a core ($outcome)")
            }
            return outcome == KernelStartWatchdog.Outcome.RUNNING
        }

        /**
         * T7-02's watchdog: waits a bounded window for a core that somebody else may still start,
         * and fails the start when nobody does.
         *
         * A UI engine that attaches while this waits owns the start and bounds it itself (its own
         * host calls time out and it reports the failure), so the wait ends and the normal
         * `state.markRunning` promotion is left in place.
         */
        private suspend fun Interface.awaitCoreOrFail() {
            val data = data
            if (data.kernelRunning) return
            val outcome = KernelStartWatchdog.await(
                isRunning = { data.kernelRunning },
                isStopped = { data.state == State.Stopping || data.state == State.Stopped },
                windowMs = KernelStartWatchdog.NO_UI_WINDOW_MS,
                isSuperseded = { io.flrone.bridge.DartProfileWriter.attached() },
            )
            if (outcome == KernelStartWatchdog.Outcome.TIMED_OUT) {
                Logs.w("service: no core started and no UI engine owns the start; stopping")
                failRunner("${(this as Context).getString(R.string.service_failed)}: the core did not start")
            }
        }

        /** [startProxy]'s document, settings and notification half. Never on the main thread. */
        private suspend fun startProxyBody() {
            val data = data
            // ADR 0005: read the selected profile through the Dart-owned document.
            val profile = io.nekohasekai.sagernet.database.ProfileManager.getProfile(DataStore.selectedProxy)
            this as Context
            if (profile == null) { // gracefully shutdown: https://stackoverflow.com/q/47337857/2245107
                if (data.notification == null) data.notification = createNotification("")
                onNoProfile()
                stopRunner(false, getString(R.string.profile_empty))
                return
            }
            PlatformNotifications.cancelAlwaysOnNoProfile(this)

            data.runningProfileId = profile.id
            data.runningProfileName = ServiceNotification.genTitle(profile)
            BootReceiver.enabled = DataStore.rememberEnable
            if (!data.closeReceiverRegistered) {
                val filter = IntentFilter().apply {
                    addAction(Action.RELOAD)
                    addAction(Action.CLOSE)
                    addAction(Action.RESET_UPSTREAM_CONNECTIONS)
                    addAction(Action.SWITCH_NEXT)
                    addAction(Action.SWITCH_PREVIOUS)
                    addAction(Action.SWITCH_PROFILE)
                    addAction(Action.REFRESH_WIFI_STATE)
                }
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    registerReceiver(
                        data.receiver,
                        filter,
                        "$packageName.SERVICE",
                        null,
                        Context.RECEIVER_EXPORTED
                    )
                } else {
                    registerReceiver(
                        data.receiver,
                        filter,
                        "$packageName.SERVICE",
                        null
                    )
                }
                data.closeReceiverRegistered = true
            }

            if (DataStore.serviceError.isNotEmpty()) {
                DataStore.serviceError = ""
                DataStore.serviceErrorDns = false
                DataStore.serviceErrorGeo = false
                DataStore.serviceErrorRuleSets = false
            }
            // The kernel's own start runs in parallel with the notification work below, so its
            // `state.markRunning` may already have landed: announce the state this run is really
            // in instead of stepping back to Connecting over a connected core.
            data.changeState(if (data.kernelRunning) State.Connected else State.Connecting)
            // startForeground before anything can stop the service (see the link above).
            val title = data.runningProfileName
            val notification = data.notification
            if (notification == null) {
                data.notification = createNotification(title)
            } else {
                runOnMainDispatcher { notification.refresh(title) }
            }
            // The kernel is driven from Dart (zero AIDL): this service only keeps the
            // foreground notification and the Android duties alive. The engine reports
            // runningProfiles once the core is actually up.
            DataStore.currentProfile = profile.id
            // `Connected` is the kernel's report, not this body's guess: `state.markRunning`
            // announces it once worker.start() succeeded (the UI bridge or the native owner).
            // The service stays Connecting until then — an announcement here used to precede any
            // core and left the notification, tile and VPN icon claiming a tunnel that did not
            // exist. That report
            // can also land while the notification above is being built, so honour it here too.
            if (data.kernelRunning) data.changeState(State.Connected)
            lateInit()
        }
    }
}
