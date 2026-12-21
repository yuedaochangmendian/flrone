package io.flrone.flutter

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.provider.Settings
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.core.CoreHost
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.SagerNet
import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Debug
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.utils.CrashStore
import io.nekohasekai.sagernet.database.DnsServerHistory
import io.nekohasekai.sagernet.database.RouteRepo
import io.nekohasekai.sagernet.database.SettingsRegistry
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.streamUri
import io.nekohasekai.sagernet.ktx.triggerFullRestart
import io.nekohasekai.sagernet.ui.json.engine.JsonTree
import io.nekohasekai.sagernet.ui.json.engine.JsonType
import io.nekohasekai.sagernet.update.UpdateChecker
import io.nekohasekai.sagernet.update.UpdateManager
import io.nekohasekai.sagernet.update.UpdateVerifier
import moe.matsuri.nb4a.utils.LogRedactor
import io.flrone.bridge.AppliedConfigStore
import io.flrone.bridge.BulkWire
import io.flrone.bridge.ChinaApps
import io.flrone.bridge.FlroneApps
import io.flrone.bridge.FlroneBackup
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneCommands
import io.flrone.bridge.HostFactsStore
import io.flrone.bridge.LowRamDevice
import io.flrone.bridge.FlroneImports
import io.flrone.bridge.FlroneEgress
import io.flrone.bridge.FlroneGroupsWire
import io.flrone.bridge.FlroneKernel
import io.flrone.bridge.FlroneLogcat
import io.flrone.bridge.FlroneLogs
import io.flrone.bridge.FlroneMemory
import io.flrone.bridge.FlroneMode
import io.flrone.bridge.FlroneProfileWire
import io.flrone.bridge.FlroneProfileDuty
import io.flrone.bridge.FlroneProfiles
import io.flrone.bridge.FlroneRoomSnapshot
import io.flrone.bridge.FlroneTestSessions
import io.flrone.bridge.FlroneUiPush
import io.flrone.bridge.DartProfileStore
import io.nekohasekai.sagernet.bg.CoreForeground
import io.nekohasekai.sagernet.bg.KernelRunningState
import io.flrone.bridge.DartProfileWriter
import io.flrone.bridge.Capabilities
import io.flrone.bridge.Apply
import io.flrone.bridge.EventPump
import io.flrone.bridge.NOTIFICATION_LIVE_KEYS
import io.flrone.bridge.UI_ONLY_KEYS
// Aliased: this file also uses android.provider.Settings for the battery-optimisation intents.
import io.flrone.bridge.Settings as ThroneSettings
import io.flrone.model.FlroneUiState
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import java.io.Closeable
import java.net.NetworkInterface

/**
 * The two halves of the dashboard push key (D2).
 *
 * [state] is everything a screen cannot reconstruct from a later traffic sample — the running
 * status, the profile, the mode, memory and the catalog revision. [traffic] is the byte counters
 * and the rates, which the next sample replaces anyway.
 *
 * Pure JVM (no Android, no box): the split is pinned by a unit test without an emulator.
 */
internal data class UiWireKey(val state: String, val traffic: String)

/**
 * Whether a wire-key change is worth a push.
 *
 * A visible UI wants every change: the chart and the totals both move, so any difference in
 * the key is allowed through (an identical key still ends as a no-op in [FlronePlatformBridge.pushState]'s
 * own baselines). A hidden UI has no frame to draw, so a traffic-only move is skipped — the
 * counters change every second, and building, encoding, pumping and decoding a dashboard and
 * a rates map nothing renders was pure cost. A state change still goes through: it is what
 * makes the first frame after resume correct, and it is rare enough that it never became the
 * noise the traffic half did.
 *
 * The caller records the key even when this answers false, so the comparison is always against
 * the newest values. The resume arm of `ui.visible` then pushes one fresh sample, and that push
 * carries whatever the traffic moved while hidden (its dashboard baseline was not advanced here).
 */
internal fun shouldPushUiWire(previous: UiWireKey?, next: UiWireKey, visible: Boolean): Boolean =
    previous == null || previous.state != next.state || (visible && previous.traffic != next.traffic)

/**
 * The restore-writes-then-publishes ordering: the event must carry the *post*-write wire,
 * and must still be published when the restore returned warnings (a reply is not an event).
 * All three steps are injected so a JVM test can observe them without an Android bridge.
 */
internal fun <T> restoreAndPublishSettings(
    restore: () -> T,
    wire: () -> Map<String, Any?>,
    publish: (Map<String, Any?>) -> Unit,
): T {
    val answer = restore()
    publish(wire())
    return answer
}

/**
 * The `crashes.read` name gate (KB-18: the dispatch arm's input contract, extracted so a
 * JVM test can pin it without an Activity or a running bridge).
 *
 * The crash-record name comes back from `crashes.list` and crosses the Flutter bridge, so it
 * may only ever be a plain file name inside the crash directory: separators and `..` are
 * refused before [CrashStore.read] (which re-checks the canonical path) sees them. A missing
 * name is refused too: an empty read is not "the newest record".
 */
internal fun crashRecordName(raw: String?): String {
    val name = raw.orEmpty()
    require(name.isNotBlank() && !name.contains('/') && !name.contains('\\') && !name.contains("..")) {
        "bad crash log name"
    }
    return name
}

/**
 * The host side of B-box's own interface.
 *
 * B-box's Flutter screens talk to Android through exactly two channels — `io.flrone/box` for calls and
 * `io.flrone/events` for pushes — and know nothing about the app behind them. This class implements that
 * contract over Throne: the state comes from [FlroneBridge], the writes go through [FlroneCommands], and the payloads
 * are shaped the way the Dart side reads them (`box.dart`, `dashboard.dart`, `proxies.dart`, `profiles.dart`).
 *
 * Methods are grouped by whether the answer can be produced synchronously: anything that has to touch the database,
 * the package manager, the network or a system dialog goes through [respond], which moves it off the channel thread
 * and turns a thrown exception into the platform error the UI shows.
 *
 * A handful of screens ask for things Throne has no equivalent of — a terminal, SSH sessions, Tailscale, Taildrop,
 * USB devices and HTTP request capture. Those answer with an error, which the UI reports as a snackbar rather than
 * rendering something invented.
 */
class FlronePlatformBridge(
    private val activity: FragmentActivity,
    private val messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler, Closeable {

    private val channel = MethodChannel(messenger, "io.flrone/box")
    private val events = EventChannel(messenger, "io.flrone/events")

    private val scope = activity.lifecycleScope

    /**
     * Single-threaded worker for building log payloads. FlroneLogs/Logcat can emit up to 1500
     * entries per batch; mapping those to wire maps on Main stalled frames. One worker keeps
     * the (reset/firstId-ordered) sequence of emitted batches intact while running off Main.
     */
    private val logWireDispatcher = Dispatchers.Default.limitedParallelism(1)

    /**
     * One worker for the `StandardMessageCodec` encoding of bulk feeds. The
     * producers (node rows, log clears) run on Main, so the codec work is
     * enqueued here instead; a single thread keeps the bulk lane's arrival
     * order stable when several producers fire in one frame (KB-03).
     */
    private val bulkWireDispatcher = io.flrone.bridge.BridgeThreads.bulkWire
    private var sink: EventChannel.EventSink? = null
    private var stateJob: Job? = null

    /**
     * The one outbound queue: every push below is enqueued there, batched, and delivered on
     * the main thread. Bulk payloads are encoded on a bounded worker off Main (see [emitBulk]).
     */
    private val eventPump = EventPump(
        scheduler = object : EventPump.Scheduler {
            private val handler = Handler(Looper.getMainLooper())

            override fun post(delayMillis: Long, task: Runnable): () -> Unit {
                handler.postDelayed(task, delayMillis)
                return { handler.removeCallbacks(task) }
            }
        },
        deliver = { event -> sink?.success(event) },
    )

    /** Bettbox's `tick1s`: one traffic sample per second, independent of whether a number changed. */
    private var ratesTick: Job? = null

    /** B-box keeps its interface preferences in a store of its own; so does the port. */
    private val uiStore = FlroneUiStore(activity)

    // Written by `ready` (on IO, see respondIo) and read by pushState on main, hence @Volatile.
    @Volatile private var lastDashboard: Map<String, Any?>? = null
    @Volatile private var lastRates: Map<String, Any?>? = null
    @Volatile private var lastProfiles: List<Map<String, Any?>>? = null
    @Volatile private var lastGroups: List<Map<String, Any?>>? = null

    /**
     * The [FlroneUiPush.dashboardStateKey] the last built dashboard wire was made from (P1-1).
     *
     * `pushState` rebuilds the dashboard only when this fingerprint moved, so the 1 s `rates` tick
     * — which changes no state — sends the rates alone instead of rebuilding the whole dashboard
     * (a settings point-query snapshot + a structural compare) every second. Any real state move
     * (status, profile, mode, memory, catalog, totals) changes the key and rebuilds. Written by
     * `ready` on IO and by pushState on the bounded UI worker, hence @Volatile.
     */
    @Volatile private var lastDashboardState: String? = null

    /** True once `ready` has answered, so pushState does not repeat that snapshot as an event. */
    @Volatile
    private var readyServed = false

    /** The catalog revision and node-delivery flag the last pushed rows were built from. */
    @Volatile
    private var sentCatalog: Pair<Long, Boolean>? = null

    /** Only the Proxies screen needs node rows; every other screen renders counts. */
    @Volatile
    private var groupsVisible = false

    /**
     * Whether the UI can be seen, from the Dart lifecycle observer (`ui.visible`). A hidden app
     * draws no frame, so the 1 s rates tick skips its sample rather than building and shipping a
     * dashboard snapshot nothing renders; the state collector below also skips a traffic-only
     * change (see [shouldPushUiWire]). The first tick after resume pushes a fresh point, and the
     * resume arm pushes one immediately so the totals that moved while hidden are not stale.
     */
    @Volatile
    private var uiVisible = true

    /** The memory panel and the log screen each hold one subscription while they are open. */
    private var memoryJob: Job? = null

    /** Detaches the trim listener `attach` installs; null while the bridge is closed. */
    private var stopTrimObserver: (() -> Unit)? = null

    /** The batch test panel's state feed, polled only while the panel shows it. */
    private var testSessionJob: Job? = null

    /**
     * One stable instance: `FlroneTestSessions` compares the hook by identity when the
     * bridge closes, and `::setTestSessionVisible` creates a new object every time.
     */
    private val testSessionVisibilitySink: (Boolean) -> Unit = ::setTestSessionVisible

    /**
     * Engine-scoped `FlroneKernel` hooks (KB-05). Stable instances let [close]
     * clear only what THIS bridge installed; a fast engine re-attach must not
     * lose the new bridge's callbacks to the old one's dispose path.
     */
    private val kernelClaim = Any()
    private val wifiChangedSink: () -> Unit = { emit("wifi.state", true) }
    private val reloadWantedSink: () -> Unit = { runCatching { emit("serviceReload", true) } }
    private val stopWantedSink: (Long) -> Unit = { revision ->
        runCatching { emit("serviceStop", mapOf("revision" to revision)) }
    }

    /**
     * t13/T7-06: the automatic-start hand-off. The service could not build a config because this
     * engine owns the selection document, so it asks the UI to run its own start; Dart answers by
     * calling `KernelControl.startService()` (build + native start + `state.markRunning`).
     */
    private val startWantedSink: () -> Unit = { runCatching { emit("serviceStartWanted", true) } }

    @Volatile
    private var lastTestSession: Map<String, Any?>? = null

    /**
     * The URI the app was opened with, handed to the UI once.
     *
     * KB-13: `ready` reads these on the bridge's IO thread while `intent.take`
     * runs on the platform (main) thread, so all three intent fields are
     * volatile — without it a take on one thread could indefinitely miss a
     * pending set by the other.
     */
    @Volatile
    private var pendingIntent: String? = null

    /** The intent instance whose payload was already offered to the UI; a repeat take must not re-deliver it. */
    @Volatile
    private var deliveredIntent: Intent? = null

    /** Set when an intent arrived while no event sink was attached; raised again in [onListen]. */
    @Volatile
    private var intentAvailablePending = false

    @Volatile
    private var lanBusy = false

    /** Set when a write only takes effect on a process restart, cleared once the UI was told. */
    @Volatile
    private var restartPending = false

    /**
     * Elects this UI engine as the profiles document owner. Idempotent: a
     * repeat attach (engine re-attach) keeps the same role. Runs inline — the
     * caller is on the platform thread (FlutterJNI requires it), which is
     * exactly where the election is safe.
     */
    private fun attachDocumentOwner() {
        val took = DartProfileWriter.attachUi()
        if (!took) {
            Logs.w("uiBridge: the profiles document owner election failed (no messenger?)")
            return
        }
        // FlroneProfileDuty's document-write ops are guarded by this gate. The
        // old service engine registered it; with that engine deleted, the UI
        // owner must register itself.
        io.flrone.bridge.DocumentOwnerGate.ensure = {
            DartProfileWriter.attached()
        }
    }

    /**
     * The bounded wait a racing write gives the startup election before it
     * fails closed. The Dart handler is installed by `installSingleEngine`
     * moments after the engine comes up, so a write in that window resolves
     * here rather than reporting an unavailable owner. Mutable so a JVM test
     * need not sleep.
     */
    @Volatile
    internal var ownerElectionTimeoutMs: Long = 2_000L

    private suspend fun ensureDocumentOwnerBounded(): Boolean {
        if (DartProfileWriter.attached()) return true
        val deadline = System.currentTimeMillis() + ownerElectionTimeoutMs
        while (System.currentTimeMillis() < deadline) {
            delay(25)
            if (DartProfileWriter.attached()) return true
        }
        return false
    }

    fun attach() {
        channel.setMethodCallHandler(this)
        events.setStreamHandler(this)
        // Single-engine phase 2: the UI engine hosts the profiles document
        // owner itself (`flutter/lib/ui_engine.dart` installs the real
        // `io.flrone/profiles_doc` handler), so this engine elects itself as
        // the PRIMARY owner at attach. `registerUiMessenger` hands the
        // messenger over first — the election needs it — and `attachUi` then
        // drains/replaces any dormant service fallback. A service engine
        // starting later is refused (DartProfileWriter.attachService), so
        // there is only ever one writer.
        DartProfileWriter.registerUiMessenger(messenger)
        attachDocumentOwner()
        // The subscription queue lives in THIS engine (single-writer): the
        // router delivers the poller's and the editor's commands here while the
        // UI is attached; with no UI there is no second engine to fall back to.
        // The UI engine's subscription queue channel: the router sends the
        // poller's and the editor's commands HERE (this messenger), where
        // `ui_engine.dart`'s Dart handler runs the local queue. Never the box
        // channel: its Dart side installs no handler (BoxController only
        // calls out), so a command sent there would answer notImplemented.
        SubscriptionRouter.uiChannel =
            MethodChannel(messenger, "io.flrone/ui_subscriptions")
        // The bus's `visible` control and the channel subscription arm both funnel through
        // FlroneTestSessions.setVisible; this bridge owns the EventChannel sink and the poll,
        // so it registers that one hook here (and drops it on close).
        FlroneTestSessions.registerVisibilitySink(testSessionVisibilitySink)
        // Memory pressure reaches the UI as an event: ART's own gc/trimHeap cannot collect Dart
        // objects, so the decoded-image cache and the UI's own lists only shrink if Dart is told.
        stopTrimObserver = FlroneMemory.observeTrim { level -> emit("memoryTrim", mapOf("level" to level)) }
        // Subscription change reports and queue state transitions are emitted by the
        // UI engine's Dart queue (`subscriptionReport` / `subscriptionState`
        // from `subscription_engine.dart`). This bridge no longer collects a Kotlin
        // queue: that queue is gone, and a second collector here would duplicate every
        // event the owner already delivers.
    }

    override fun close() {
        FlroneTestSessions.unregisterVisibilitySink(testSessionVisibilitySink)
        stopTrimObserver?.invoke()
        stopTrimObserver = null
        stateJob?.cancel()
        ratesTick?.cancel()
        memoryJob?.cancel()
        testSessionJob?.cancel()
        testSessionJob = null
        FlroneLogs.stop()
        FlroneLogcat.stop()
        channel.setMethodCallHandler(null)
        events.setStreamHandler(null)
        // The subscription queue left with this engine: clear the router's
        // channel FIRST so an in-flight or arriving command fails instead of
        // invoking into a dead handler.
        SubscriptionRouter.uiChannel = null
        // With this engine gone, a process that no longer owns a native core
        // releases native ownership; there is no service engine to fall back
        // to. A running native core keeps native ownership so nothing creates
        // a second one.
        io.flrone.bridge.NativeCoreOwner.onUiEngineDetached()
        // This engine's native callbacks die with it; the headless service
        // reload/stop paths take over when the callback is absent. Identity-
        // guarded so a re-attach that already rebound a hook keeps its own.
        io.flrone.bridge.FlroneKernel.releaseEngineHooks(
            kernelClaim, wifiChangedSink, reloadWantedSink, stopWantedSink, startWantedSink,
        )
        // Single-engine phase 2: this UI was the PRIMARY document owner.
        // Detaching here fails every in-flight write (fail closed — a
        // structural write is never silently lost) and leaves the ownership
        // at NONE; a returning UI re-elects itself in attach().
        DartProfileWriter.detach(DartProfileWriter.OwnerRole.UI)
        DartProfileWriter.clearUiMessenger()
        // Deliberate flush before the sink goes away: this is a dispose path, so an event
        // produced a frame ago is worth delivering; afterwards the pump discards.
        eventPump.flushNow()
        eventPump.detach()
        sink = null
        // The service bridge owns the host-stop callback; closing the UI must not
        // clear it (the kernel belongs to the process NativeCoreOwner, not to
        // this Activity).
    }

    // ------------------------------------------------------------------------------------------------ events

    override fun onListen(arguments: Any?, eventSink: EventChannel.EventSink?) {
        sink = eventSink
        eventPump.attach()
        if (intentAvailablePending) {
            intentAvailablePending = false
            // Ready-adjacent and lost if dropped: the pending intent would wait for the next
            // one, because nothing re-raises the ping after this subscribe.
            emit("intentAvailable", true, EventPump.Lane.STATE)
        }
        stateJob?.cancel()
        stateJob = scope.launch {
            var sent: UiWireKey? = null
            FlroneBridge.state
                .map { it.wireKey() }
                .distinctUntilChanged()
                .collect { key ->
                    val previous = sent
                    sent = key
                    // A hidden UI skips a change that only moved traffic: the next visible
                    // sample (the rates tick, or the resume arm of `ui.visible`) repeats it,
                    // so the push would buy nothing but an encoded frame nobody draws.
                    if (!shouldPushUiWire(previous, key, uiVisible)) return@collect
                    // pushState reads settings documents for the dashboard wire;
                    // build the whole snapshot on the bounded UI worker (KB-08)
                    // so the 1 Hz tick and state changes do no disk I/O on Main.
                    withContext(io.flrone.bridge.BridgeThreads.uiWire) { pushState() }
                }
        }
        // The dashboard sparkline is a window in time, not a list of changes: Bettbox appends one
        // sample per second (`tick1s`), so an idle tunnel scrolls to zero instead of freezing on
        // its last peak. A sample is pushed every second while the service runs, and not at all
        // while it is stopped — the window belongs to the session that produced it.
        //
        // In ffiMode the FFI status feed owns the traffic counters; this bridge keeps only a
        // mirrored dashboard value, so forcing a sample here would add a second series and
        // make the sparkline alternate between the two sources once a second.
        //
        // `uiVisible` is the FlClash rule for the same ticker: a backgrounded app has no frame
        // to draw, so it stops sampling until the lifecycle observer reports it visible again.
        // The loop itself keeps running — a first tick after resume lands within the second.
        ratesTick?.cancel()
        ratesTick = scope.launch {
            while (isActive) {
                delay(1_000)
                if (!FlroneKernel.ffiMode && uiVisible && DataStore.serviceState.connected) {
                    withContext(io.flrone.bridge.BridgeThreads.uiWire) { pushState(sampleRate = true, stateChanged = false) }
                }
            }
        }
    }

    override fun onCancel(arguments: Any?) {
        // Discard rather than flush: the Dart side just unsubscribed, so a queued event has no
        // reader left — and the pump's timer must not call into a sink about to become null.
        eventPump.detach()
        stateJob?.cancel()
        stateJob = null
        ratesTick?.cancel()
        ratesTick = null
        sink = null
    }

    /**
     * Queues one event for the UI.
     *
     * The lane is the delivery guarantee, not a priority hint: [EventPump.Lane.STATE] is for
     * the snapshots whose loss leaves a screen permanently wrong (a settings/preferences
     * document, the subscription queue's transitions, a waiting intent) and is never evicted
     * while any room is left; the default priority lane carries everything that a later push
     * would repeat (dashboard, rates, profiles, the counts-only groups snapshot, notices,
     * probes); the bulk feeds go through [emitBulk].
     */
    private fun emit(type: String, value: Any?, lane: EventPump.Lane = EventPump.Lane.PRIORITY) {
        eventPump.enqueue(type, value, lane)
    }

    /**
     * [emit] for a feed whose size follows the payload (log tails, the connection list, the
     * Proxies node rows).
     *
     * The codec cost is proportional to the payload (~134 B per node, up to 5000 rows), and the
     * producers above are on the platform thread. Encoding therefore runs on [bulkWireDispatcher]
     * (one worker, so bulk frames stay ordered); Main only enqueues the already-encoded bytes.
     * The pump still checks attachment at enqueue time — while it has no listener the encode is
     * skipped. The UI decodes it where it can afford to — inline for a small batch, on a
     * background isolate above 50 KiB (see [BulkWire]).
     */
    private fun emitBulk(type: String, value: Any?) {
        // A null value encodes to nothing; an empty frame would only fail on the UI side with a
        // generic codec error, so refuse it here, where the cause is still known.
        if (value == null) {
            Logs.w("bulk event $type encoded to nothing; dropped")
            return
        }
        if (!eventPump.isAttached) return
        scope.launch(bulkWireDispatcher) {
            // A detach can land while this waits for the worker: enqueueEncoded
            // drops the bytes then, so no frame reaches a dead sink.
            val bytes = runCatching { BulkWire.encode(value) }.getOrNull()
            if (bytes == null || bytes.isEmpty()) {
                Logs.w("bulk event $type encoded to nothing; dropped")
                return@launch
            }
            eventPump.enqueueEncoded(type, bytes)
        }
    }

    /**
     * Pushes whatever changed since the last push: the dashboard, the rates and the catalog are
     * separate events. [sampleRate] forces the rates through even when the numbers are identical,
     * because the sparkline needs one point per second rather than one per change.
     *
     * The dashboard half is rebuilt only when [FlroneUiPush.dashboardStateKey] moved since the last
     * build, so the 1 s rates tick sends the rates alone instead of rebuilding the whole dashboard
     * (a settings point-query snapshot plus a structural compare) every second.
     *
     * The catalog half is rebuilt only when `FlroneBridge.catalogRevision` moved — a repository change
     * or the Proxies screen toggling node delivery — because a rates sample used to rebuild every
     * node row and structurally compare it once a second for nothing.
     */
    private fun pushState(sampleRate: Boolean = false, stateChanged: Boolean = true) {
        // `ready` answers with this same snapshot; emitting it here too made the first frame build
        // and decode the whole catalog a second time.
        if (!readyServed) return
        val state = FlroneBridge.state.value
        // P1-1: the 1 s rates tick forces the rates through but must not rebuild (and structurally
        // compare) the whole dashboard — a settings point-query snapshot — while nothing changed.
        // State collector/visibility/settings call sites pass stateChanged=true, so every real
        // state move still rebuilds regardless of what the cheap fingerprint happens to cover.
        val dashboardState = FlroneUiPush.dashboardStateKey(state, FlroneBridge.catalogRevision)
        if (FlroneUiPush.shouldBuildDashboard(lastDashboardState, dashboardState, stateChanged)) {
            lastDashboardState = dashboardState
            val dashboard = dashboardWire(state)
            if (dashboard != lastDashboard) {
                lastDashboard = dashboard
                emit("dashboard", dashboard)
            }
        }
        // `memoryBytes` is not a rate: memory rides the dashboard wire (state/dashboard event) and
        // the memory panel's own 2 s `memory` event, so the per-second rates map stays two counters.
        // In ffiMode the driver's status feed is the only rates producer; this bridge's copy is
        // the service side's, which is not fed, so it is not emitted at all.
        if (!FlroneKernel.ffiMode) {
            val rates = FlroneUiPush.rates(state)
            if (sampleRate || rates != lastRates) {
                lastRates = rates
                emit("rates", rates)
            }
        }
        val catalog = FlroneBridge.catalogRevision to groupsVisible
        if (catalog == sentCatalog) return
        sentCatalog = catalog
        val profiles = profilesWire(state)
        if (profiles != lastProfiles) {
            lastProfiles = profiles
            emit("profiles", profiles)
        }
        val groups = groupsWire(state, withItems = groupsVisible)
        if (groups != lastGroups) {
            lastGroups = groups
            // With the Proxies screen open this carries every node row — ~134 B/node, the
            // largest payload the UI bridge sends — so it goes through the bulk lane, where
            // the UI decodes it inline or on an isolate above 50 KiB instead of on its frame
            // path. A bulk frame can wait one drain behind a priority one, and the rows are a
            // snapshot the next `groups.visible` rebuilds, so nothing needs a spill: this is
            // the biggest UI payload and the isolate threshold already covers it.
            if (groupsVisible) emitBulk("groups", groups) else emit("groups", groups)
        }
    }

    /** The Proxies screen asks for node rows on open and gives them back on close. */
    private suspend fun setGroupsVisible(visible: Boolean) {
        if (groupsVisible == visible) return
        // The rebuild reads settings for the dashboard wire and encodes the
        // largest payload the bridge sends; run it on the UI wire worker.
        withContext(io.flrone.bridge.BridgeThreads.uiWire) {
            groupsVisible = visible
            // The payload shape changes with the flag, so the previous copy is not a baseline for it.
            lastGroups = null
            pushState()
        }
    }

    /**
     * The change key behind the state collector, split so a hidden UI can skip a
     * traffic-only move (see [shouldPushUiWire]). The state half holds the fields a screen
     * cannot reconstruct from a later sample; the traffic half holds the counters and rates
     * the next sample replaces.
     */
    private fun FlroneUiState.wireKey(): UiWireKey = UiWireKey(
        // The same fields as [FlroneUiPush.dashboardStateKey]'s state half; both delegate to
        // [FlroneUiPush] so the visibility gate and the dashboard-rebuild gate cannot drift.
        state = FlroneUiPush.stateKey(this, FlroneBridge.catalogRevision),
        traffic = FlroneUiPush.trafficKey(this),
    )

    // ------------------------------------------------------------------------------------------------ calls

    /**
     * A malformed call: a missing or unparsable argument, distinct from a failure while handling a
     * well-formed one. Answered with the `invalid_argument` platform code so the UI can tell
     * "this screen sent something wrong" apart from "the operation failed".
     */
    private class InvalidArgument(message: String) : Exception(message)

    private fun invalidArgument(message: String): Nothing = throw InvalidArgument(message)

    /**
     * Runs [block] on the scope's dispatcher (the main thread) and answers the call with whatever it
     * produces. A thrown exception becomes the platform error whose message the UI shows, so a
     * failure is never a silent empty screen. A block that does I/O must switch dispatchers itself.
     *
     * The [Throwable] arm is not belt-and-braces: `onMethodCall`'s own Throwable catch only covers
     * the synchronous dispatch, and `lifecycleScope` has no exception handler, so an `Error` thrown
     * from inside a launched block left the Result unanswered (Dart waits forever) and took the
     * process down. Same failure class as the historical `NoSuchMethodError` / ICU
     * `ExceptionInInitializerError` crashes.
     */
    private fun MethodChannel.Result.respond(block: suspend () -> Any?) {
        if (!scope.isActive) {
            error("cancelled", "Activity closed", null)
            return
        }
        scope.launch {
            try {
                val answer = block()
                // The reply payload is StandardMethodCodec-encoded inside
                // success(); the old service bridge answered from a background
                // dispatcher (the codec and the messenger are thread-safe), so
                // the encode runs off the main thread — a multi-MB `backup.open`
                // envelope must not stall UI frames.
                withContext(Dispatchers.IO) { success(answer) }
            } catch (e: CancellationException) {
                error("cancelled", e.message ?: "Operation cancelled", null)
                throw e
            } catch (e: InvalidArgument) {
                Logs.w(e)
                error("invalid_argument", e.message ?: "Invalid argument", null)
            } catch (e: Exception) {
                Logs.w(e)
                error("failed", e.message ?: e.javaClass.simpleName, null)
            } catch (e: Throwable) {
                Logs.w(e)
                error("fatal", e.message ?: e.javaClass.simpleName, null)
            }
        }
    }

    /**
     * [respond] for the handlers whose work is disk-bound: the block runs on [Dispatchers.IO] and the
     * reply is encoded and sent there too (the codec and the messenger are thread-safe). Use this for
     * a block that opens a database or is the first to touch a preferences file — `data.path`'s Room
     * open can migrate on disk, and a cold `ready` loads the settings/preferences documents. Keep
     * [respond] for blocks that touch UI, services or
     * single-threaded host state; blocks that mix both should take [respond] and switch inside.
     */
    private fun MethodChannel.Result.respondIo(block: suspend () -> Any?) {
        if (!scope.isActive) {
            error("cancelled", "Activity closed", null)
            return
        }
        scope.launch {
            try {
                withContext(Dispatchers.IO) { success(block()) }
            } catch (e: CancellationException) {
                error("cancelled", e.message ?: "Operation cancelled", null)
                throw e
            } catch (e: InvalidArgument) {
                Logs.w(e)
                error("invalid_argument", e.message ?: "Invalid argument", null)
            } catch (e: Exception) {
                Logs.w(e)
                error("failed", e.message ?: e.javaClass.simpleName, null)
            } catch (e: Throwable) {
                // See respond(): an Error here would leave the call unanswered and crash.
                Logs.w(e)
                error("fatal", e.message ?: e.javaClass.simpleName, null)
            }
        }
    }

    /**
     * Starts the background service and, in VPN mode, waits until it exists before answering.
     *
     * `SagerNet.startService()` only posts a startForegroundService intent, so it returns before
     * the service object is created. Dart calls this immediately before the FFI kernel start, and
     * the core asks the platform for the tun as part of that start: with the wait removed, openTun
     * saw a null `DataStore.vpnService` and every start died with "configure tun interface:
     * bridge: platform callback failed". Answering the channel call only after the live VpnService
     * is registered makes the ordering deterministic instead of a race.
     */
    private suspend fun startServiceAndAwaitTun() {
        KernelServiceActions.startServiceAndAwaitTun()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                // The first payload reads three JSON documents and walks DataStore, so it is disk
                // work; the pushState baselines it sets are volatile.
                "ready" -> result.respondIo { serveReady() }
                "service.start" -> result.respond {
                    startServiceAndAwaitTun()
                    null
                }
                "service.stop" -> {
                    KernelServiceActions.stopService()
                    result.success(null)
                }
                "service.reload" -> {
                    KernelServiceActions.reloadService()
                    // S7: a reload rebuilds the route even when the selection looks identical.
                    FlroneBridge.routeMoved()
                    result.success(null)
                }
                // The dashboard's "Restart required" Apply: an AppRestart-level change (the log
                // buffer) only takes effect in a new process, so this is a rebirth — stop the
                // service, then relaunch — not a reload. The launch posts itself off-thread, so
                // answer before the process goes away.
                "app.restart" -> {
                    // Answer with the launch verdict: false leaves the Apply badge set and
                    // the dashboard reports "Restart failed" instead of losing the process.
                    result.success(triggerFullRestart(app))
                }
                "mode.set" -> result.respondIo {
                    val mode = call.argument<String>("mode") ?: invalidArgument("Missing mode")
                    // The mode write is a whole settings.json read-modify-write under
                    // a file lock; settings.set/patch already use respondIo for
                    // exactly this disk work. Service reload and the debounced
                    // catalog refresh are both background-safe.
                    FlroneCommands.setMode(mode)
                    // The mode moves the route by definition; the next wire would also see it, but
                    // a probe in flight across the tap must not answer under the old mode.
                    FlroneBridge.routeMoved()
                    null
                }
                // A node tap is NOT here: the running core switches its own selector
                // (`groupsSelect`, groups_actions.go -> RunAction in the kernel), and the
                // persistence half rides `profiles.platform` (persistSelection / selectMember).
                // The channel arm and the Clash API client it called are gone.
                "groups.test" -> {
                    val tag = call.argument<String>("tag") ?: invalidArgument("Missing tag")
                    val profileIds = call.argument<List<Any>>("profileIds")
                        .orEmpty()
                        .mapNotNull { (it as? Number)?.toLong() }
                    // The status card's show-only variant (P0-2): no document write, no catalog
                    // reload — the result rides the dashboard's display-latency overlay.
                    val display = call.argument<Boolean>("display") == true
                    result.respond { FlroneCommands.testNodeAwait(tag, profileIds, display) }
                }
                // ADR 0004 P4a: the five session controls (start/stop/dismiss/sort/remove)
                // now arrive over the JSON action bus -> platform_request -> FlroneTestSessions.
                // `visible` is NOT a session control: it is the UI feed's demand signal for
                // this bridge's EventChannel sink, so it stays on this channel — it must work
                // even with no core attached.
                "groups.testSession.visible" -> {
                    FlroneTestSessions.setVisible(
                        call.argument<Boolean>("visible")
                            ?: invalidArgument("groups.testSession.visible requires visible"),
                    )
                    result.success(null)
                }
                // ADR 0005 final stage: profiles/groups are Dart-owned data, written
                // through `profiles.applyDocument` into Dart's ProfileStore. The named
                // `profiles.*` arms this file used to carry are ONE duty boundary now:
                // what is left needs the Throne outbound model (parsing/validation),
                // the subscription queue, or a Kotlin-owned selection setting.
                // `FlroneProfileDuty` lists every op, and
                // tools/diagnostics/platform_duty_audit.py holds it to the Dart call
                // sites. `profiles.list`, `profiles.scan` and `profiles.scan.close`
                // were dead (no Dart caller; QR scanning uses `scan.qr` +
                // `profiles.platform/decodeIntent`).
                "profiles.platform" -> {
                    val op = call.argument<String>("op") ?: invalidArgument("Missing op")
                    @Suppress("UNCHECKED_CAST")
                    val payload = call.argument<Map<String, Any?>>("payload").orEmpty()
                    result.respond { FlroneProfileDuty.invoke(op, payload) }
                }
                // Single-engine phase 2: the UI engine hosts the document owner
                // itself (`flutter/lib/ui_engine.dart`), so UI-originated
                // structural writes land on the local owner directly — Dart's
                // BoxController no longer routes through this arm. It stays as
                // the self-check/legacy path: one opaque envelope, through the
                // same single writer, no Kotlin profile logic. A missing owner
                // fails loudly (no silent null for a write).
                "profiles.relay" -> {
                    val method = call.argument<String>("method") ?: invalidArgument("Missing method")
                    @Suppress("UNCHECKED_CAST")
                    val args = call.argument<Map<String, Any?>>("args").orEmpty()
                    result.respond {
                        // This engine's attach() already elected it as owner;
                        // a write racing the startup waits the bounded election
                        // window instead of failing instantly.
                        if (!DartProfileWriter.attached() &&
                            !ensureDocumentOwnerBounded()
                        ) {
                            throw io.flrone.bridge.ProfilesDocumentOwnerUnavailable(
                                "profiles document owner is unavailable",
                            )
                        }
                        // The owner's answer (Map/Boolean/null) is the relay's
                        // reply; the wrapper must not replace it with Unit.
                        DartProfileWriter.relay(method, args)
                    }
                }
                "files.open" -> {
                    val uri = call.argument<String>("uri").orEmpty()
                    result.respond { FlroneProfiles.decodeFile(uri) }
                }
                // SAF file picker (platform UI): the dialog is the platform's, and
                // the picked text is decoded by the same importer behind
                // `profiles.platform/decodeIntent`.
                "files.pickProfile" -> result.respond { importFile() }
                "notifications.state" -> result.respond { notificationPermissionState() }
                "notifications.openSettings" -> result.respond { openNotificationSettings(); true }
                // Preferences are one JSON document under one key: every write re-serialises the
                // whole map and rewrites the file, so this is disk IO like ready.
                "preferences.set" -> {
                    // KB-14: a malformed value must fail loudly; the old `orEmpty()`
                    // wrote an empty document and answered success.
                    val values = call.mapArgument("value") ?: invalidArgument("value must be a map")
                    result.respondIo { uiStore.writePreferences(values) }
                }
                // ADR 0005 phase 2: settings.get is gone. The one settings view (the document
                // plus the derived keys) is delivered on `ready` and on every `settings` event,
                // and Dart layers its own UI-only preferences over it on each read instead of
                // caching a whole map. The host has ONE authority: a UI-only key must never
                // reach this channel (Dart splits it out first), and a key the schema does not
                // know is rejected rather than written into a second store. Every write method
                // is one document transaction.
                "settings.set" -> {
                    val key = call.argument<String>("key") ?: invalidArgument("Missing key")
                    if (key in UI_ONLY_KEYS) invalidArgument("UI-only setting must not cross the channel: $key")
                    // Single authority: a key the schema does not know has nowhere to go now
                    // that the SharedPreferences overlay is retired. Fail loudly instead of
                    // resurrecting a second store for it.
                    if (!ThroneSettings.has(key)) invalidArgument("unknown setting key: $key")
                    // KB-14: `value` must be PRESENT. It used to be read as a
                    // nullable Any and handed straight to the setters, which
                    // coerce a null their own way — a boolean became `false`, text
                    // became "", serviceMode became VPN, perAppList became an
                    // empty list — so a malformed call silently flipped
                    // security-relevant switches and still answered success.
                    // `null` is a legitimate value for some keys, so only an
                    // ABSENT key is refused.
                    if (!call.hasArgument("value")) invalidArgument("settings.set requires value")
                    val value = call.argument<Any>("value")
                    // applySettings rewrites the settings document and settingsWire re-reads it: both
                    // are disk work. reloadService only posts a broadcast, so it is safe here too.
                    result.respondIo {
                        val answer = applyAndAnswerSettings(mapOf(key to value))
                        when {
                            // A tunnel-shape write needs a new descriptor, not just a core rebuild.
                            answer.apply == Apply.TunnelRestart -> KernelServiceActions.restartTunnel()
                            // A Reload-level write applies itself: the user asked for settings
                            // changes to take effect without a manual Apply badge. AppRestart
                            // keys fall through and apply on the next process start.
                            answer.apply == Apply.Reload && DataStore.serviceState.canStop -> {
                                SagerNet.reloadService()
                                FlroneBridge.routeMoved()
                            }
                            key in NOTIFICATION_LIVE_KEYS && DataStore.serviceState.canStop -> {
                                // The General page promises these apply on the next notification
                                // update without a restart — push them to the live notification.
                                KernelServiceActions.applyNotificationSettings()
                            }
                        }
                        answer.wire
                    }
                }
                "settings.patch" -> {
                    // KB-14: a malformed value must fail loudly; the old `orEmpty()`
                    // merged an empty patch and answered success.
                    val values = call.mapArgument("value") ?: invalidArgument("value must be a map")
                    val overlay = values.keys.filter { it in UI_ONLY_KEYS }
                    if (overlay.isNotEmpty()) {
                        invalidArgument("UI-only settings must not cross the channel: $overlay")
                    }
                    // Single authority: every key must be a Throne setting. The whole patch
                    // is then one document transaction inside applyAndAnswerSettings.
                    for (key in values.keys) {
                        if (!ThroneSettings.has(key)) invalidArgument("unknown setting key: $key")
                    }
                    result.respondIo {
                        val answer = applyAndAnswerSettings(values)
                        // Both Reload and TunnelRestart must be triggered here: AccessPage
                        // saves through settings.patch, and the old patch arm only pushed
                        // notification settings, so nothing rebuilt the running core.
                        when {
                            answer.apply == Apply.TunnelRestart -> KernelServiceActions.restartTunnel()
                            answer.apply == Apply.Reload && DataStore.serviceState.canStop -> {
                                SagerNet.reloadService()
                                FlroneBridge.routeMoved()
                            }
                            values.keys.any { it in NOTIFICATION_LIVE_KEYS } && DataStore.serviceState.canStop -> {
                                KernelServiceActions.applyNotificationSettings()
                            }
                        }
                        answer.wire
                    }
                }
                "settings.reset" -> {
                    // KB-14: an absent `keys` argument is malformed and must fail
                    // loudly. The old `orEmpty()` made it an empty list, and an
                    // empty list is the caller's deliberate "reset everything" —
                    // so a malformed call silently reset every setting. An EMPTY
                    // list stays legal (Dart sends it for "all"); a list holding a
                    // non-string is malformed too, because filterIsInstance would
                    // drop it and shrink the reset to the remaining keys.
                    val rawKeys = call.argument<List<Any?>>("keys")
                        ?: invalidArgument("settings.reset requires keys (an empty list resets every key)")
                    val keys = rawKeys.map {
                        it as? String ?: invalidArgument("settings.reset keys must be strings")
                    }
                    result.respondIo {
                        // One transaction: an empty list still resets every key, and an explicit
                        // list resets just those, but both commit in a single document write.
                        val need = ThroneSettings.resetAll(if (keys.isEmpty()) ThroneSettings.allKeys() else keys)
                            ?: Apply.None
                        // On demand only: a reset that changed nothing leaves the running core alone,
                        // a Reload rebuilds its config, a tunnel-shape reset re-establishes it,
                        // and AppRestart raises the badge only a process restart clears.
                        when {
                            need == Apply.AppRestart -> {
                                restartPending = true
                                emit("applyRequired", "Restart")
                            }
                            need == Apply.TunnelRestart && DataStore.serviceState.canStop -> {
                                KernelServiceActions.restartTunnel()
                            }
                            need == Apply.Reload && DataStore.serviceState.canStop -> {
                                SagerNet.reloadService()
                                FlroneBridge.routeMoved()
                            }
                        }
                        // reset() writes through ThroneSettings, not applySettings, so this arm
                        // still pushes the event itself — once, and answers with the same map.
                        // State lane: it is the one push of the reset, not a repeat of a poll.
                        // A reset that touched a live notification key (the high-priority
                        // channel or the buttons) applies to the running service now, not on
                        // the next reconnect — the same promise settings.set keeps.
                        val notificationReset = keys.isEmpty() ||
                            keys.any { it in NOTIFICATION_LIVE_KEYS }
                        if (notificationReset && DataStore.serviceState.canStop) {
                            KernelServiceActions.applyNotificationSettings()
                        }
                        publishSettings()
                    }
                }
                // The DNS server fields offer presets plus the servers typed before (DnsServerHistory::Fill).
                "dns.suggestions" -> result.respondIo {
                    mapOf(
                        "remote" to DnsServerHistory.remoteSuggestions(),
                        "direct" to DnsServerHistory.directSuggestions(),
                    )
                }
                // A kernel-side write to the Room profile/group tables cannot fire
                // GroupRepo's listeners, so the catalog Dart renders would stay stale.
                // W1: the document owner's host fact. The UI engine hosts the
                // profiles document writer (flutter/lib/ui_engine.dart), and the
                // owner resolves its store path from this answer: the documents
                // directory plus the localized default group name. Failing loudly
                // when the store is not mounted is the same contract the old
                // service arm had: a missing directory fact must fail the write,
                // never hand out a wrong path.
                // The bundled routing-table presets. The asset holds native kernel
                // rules only; saveRouteProfile derives the providers, so the picker
                // never needs a URL or the rule-set mirror.
                "route.presets" -> result.respondIo {
                    mapOf(
                        "presets" to io.nekohasekai.sagernet.database.RouteRepo.presets()
                            .map { (name, text) -> mapOf("name" to name, "json" to text) },
                    )
                }
                "document.path" -> result.respond {
                    val dir = DartProfileStore.directory
                        ?: throw IllegalStateException("documents directory is not mounted")
                    mapOf(
                        "directory" to dir.absolutePath,
                        "defaultGroupName" to
                            io.nekohasekai.sagernet.database.GroupRepo.defaultGroupName(),
                    )
                }
                "data.refresh" -> {
                    // A Dart-side document write (the one-time migration, a backup
                    // restore's replaceAll) does not pass through
                    // DartProfileWriter.applyDocument, so it would miss that
                    // path's cache invalidation; drop the Kotlin snapshot here
                    // or the catalog can answer the pre-write rows.
                    DartProfileStore.invalidate()
                    FlroneBridge.scheduleRefresh(immediate = true)
                    result.success(null)
                }
                // The Proxies screen asks for the node rows on open and gives them back on close;
                // `ready` and every other screen only get the counts.
                "groups.visible" -> result.respond {
                    setGroupsVisible(
                        call.argument<Boolean>("visible")
                            ?: invalidArgument("groups.visible requires visible"),
                    )
                    null
                }
                // The outbound picker's node catalog moved to the JSON action bus
                // (Go `groupNodes` reads the Dart-owned profiles.json). The old
                // `groups.nodes` channel arm read the same file, so it is gone —
                // one source of truth, no duplicate read.
                // What Wi-Fi rules need (location, background, services): the native walk-through
                // runs its dialogs and answers whether everything was granted. The caller saves the
                // rule either way — a refusal leaves the rules inactive, as in the native editor.
                "wifiPermissions.ensure" -> result.respond {
                    (activity as? FlroneActivity)?.ensureWifiPermissions() ?: false
                }
                // The scan screen asks for the camera before the host's scan activity opens:
                // a refusal comes back as false rather than an activity that closes with no reason.
                "permissions.camera" -> result.respond {
                    (activity as? FlroneActivity)?.ensureCameraPermission() ?: false
                }
                // The scan screen opens the host's ZXing activity; the decoded payload comes
                // back when the activity closes (null when it was dismissed).
                "scan.qr" -> result.respond {
                    (activity as? FlroneActivity)?.scanQrCode()
                }
                "url.open" -> {
                    val url = call.argument<String>("url").orEmpty()
                    FlroneCommands.openUrl(url)
                    result.success(null)
                }
                "intent.take" -> result.success(takeIntent())

                // The connections feed and its close controls are kernel actions now
                // (`connectionsWatch` / `connectionsClose` / `connectionsCloseAll`); the
                // page no longer crosses the host channel for them.
                // The Dart lifecycle observer's view of the app: while hidden the 1 s rates
                // tick above stops sampling and the state collector skips a traffic-only
                // change, because no frame would draw the result.
                "ui.visible" -> result.respond {
                    val visible = call.argument<Boolean>("visible") ?: invalidArgument("Missing visible")
                    val resumed = visible && !uiVisible
                    uiVisible = visible
                    // A hidden interval skipped traffic-only pushes; the first visible frame
                    // must not wait up to a second for the rates tick to carry the moved
                    // totals, so push one sample now (the tick's baseline catches up after).
                    // Build it off Main: the dashboard wire reads settings documents.
                    if (resumed) withContext(io.flrone.bridge.BridgeThreads.uiWire) {
                        pushState(sampleRate = true)
                    }
                    null
                }
                "logs.visible" -> {
                    setLogsVisible(
                        call.argument<Boolean>("visible")
                            ?: invalidArgument("logs.visible requires visible"),
                    )
                    result.success(null)
                }
                "logs.clear" -> result.respond {
                    val batch = withContext(Dispatchers.IO) {
                        FlroneLogs.clear()
                        FlroneLogs.Batch(reset = true, defaultLogLevel = FlroneLogs.level())
                    }
                    emitBulk("logs", FlroneLogs.wire(batch))
                    null
                }
                // The system logcat tab: same shape as the core log's events, a different source.
                // The durable crash records: core.log rotates, these files survive until pruned.
                "crashes.list" -> result.respond {
                    withContext(Dispatchers.IO) {
                        // Prune on read too: records older than the window otherwise
                        // survive until the next crash happens to fire.
                        CrashStore.prune()
                        CrashStore.list().map { file ->
                            mapOf("name" to file.name, "size" to file.length(), "time" to file.lastModified())
                        }
                    }
                }
                "crashes.read" -> result.respond {
                    val name = crashRecordName(call.argument<String>("name"))
                    withContext(Dispatchers.IO) { mapOf("name" to name, "content" to CrashStore.read(name)) }
                }
                // The diagnostics bundle's host-side facts: everything Dart cannot derive
                // (versionCode, the build flavor, the device build, the applied-config
                // stamps). Values only — no identifiers beyond the model strings, no
                // settings, no credentials; the stamps are size:mtime marks, not content.
                "diagnostics.facts" -> result.respond {
                    mapOf(
                        "versionCode" to BuildConfig.VERSION_CODE,
                        "flavor" to BuildConfig.FLAVOR,
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL,
                        "sdk" to Build.VERSION.SDK_INT,
                        "abi" to (Build.SUPPORTED_ABIS.firstOrNull() ?: ""),
                        // What the last accepted start was built from, and what the inputs
                        // stamp as now: a mismatch means a change is waiting to be applied.
                        "appliedFingerprint" to AppliedConfigStore.appliedFingerprint(),
                        "configFingerprint" to AppliedConfigStore.fingerprint(),
                    )
                }
                "logs.logcat.visible" -> {
                    // Capture is opt-in (openLogs): with it off no reader process
                    // is spawned at all. The UI gates the subscription too; this
                    // is the host-side belt for a caller that asks anyway.
                    if (call.argument<Boolean>("visible") == true &&
                        io.flrone.bridge.LogCapture.enabled
                    ) {
                        // The level arrives with the subscription and becomes logcat's filter
                        // spec, so the ring records at the floor the screen shows.
                        // wire() maps up to 1500 entries: build it on the ordered log worker
                        // (off Main), then emit posts to UI. The single-thread dispatcher keeps
                        // batch order and reset/firstId semantics identical.
                        FlroneLogcat.start(scope, call.argument<String>("level")) { batch ->
                            scope.launch(logWireDispatcher) { emitBulk("logcat", FlroneLogcat.wire(batch)) }
                        }
                    } else {
                        FlroneLogcat.stop()
                    }
                    result.success(null)
                }
                "logs.logcat.clear" -> result.respond {
                    withContext(Dispatchers.IO) { FlroneLogcat.clear() }
                    null
                }
                "dashboard.memory.visible" -> {
                    setMemoryVisible(
                        call.argument<Boolean>("visible")
                            ?: invalidArgument("dashboard.memory.visible requires visible"),
                    )
                    result.success(null)
                }
                "dashboard.releaseMemory" -> result.respond {
                    // ART + decoded-image trim only. Run the complete trim on IO (it notifies the
                    // UI to drop decoded images, then ART gc/trimHeap) and answer true only when it
                    // actually ran. The Go heap is NOT collected here: the memory page pairs this
                    // with the core's `forceGc(full=true)` so it can measure freed Go bytes; a
                    // caller invoking this alone must not report a whole-process release.
                    withContext(Dispatchers.IO) { FlroneMemory.release() }
                    true
                }

                // --- the subscription runtime's host seams (W1: the queue moved
                // to the UI engine with the document owner). These arms call
                // SubscriptionHostFetch, FlroneProfileDuty's revision guards and
                // CoreForeground — the same Kotlin objects the old service bridge
                // used.
                "subscription.fetch" -> result.respond {
                    val arguments = (call.arguments as? Map<*, *>) ?: emptyMap<Any?, Any?>()
                    withContext(Dispatchers.IO) { SubscriptionHostFetch.fetch(arguments) }
                }
                "revision.ticket" -> result.respond {
                    @Suppress("UNCHECKED_CAST")
                    val payload = call.argument<Map<String, Any?>>("payload").orEmpty()
                    FlroneProfileDuty.invoke("revision.ticket", payload)
                }
                "revision.holds" -> result.respond {
                    @Suppress("UNCHECKED_CAST")
                    val payload = call.argument<Map<String, Any?>>("payload").orEmpty()
                    FlroneProfileDuty.invoke("revision.holds", payload)
                }
                "subscription.foreground" -> result.respond {
                    // KB-14: an absent `active` used to read as false and release the
                    // foreground hold, which can get the subscription queue killed.
                    val active = call.argument<Boolean>("active")
                        ?: invalidArgument("subscription.foreground requires active")
                    if (active) {
                        CoreForeground.acquire("subscriptions")
                    } else {
                        CoreForeground.release("subscriptions")
                    }
                    null
                }

                // The subscription queue COMMANDS do not cross the box
                // channel: Kotlin's SubscriptionRouter delivers them on
                // io.flrone/ui_subscriptions (ui_engine.dart hosts the Dart
                // queue handler), and UI-originated refreshes call the local
                // runtime directly. No arm here on purpose.

                // --- the status card's exit-IP probe
                "dashboard.egress" -> result.respond { egressWire(force = call.argument<Boolean>("force") == true) }

                // --- LAN access to the running proxy
                "dashboard.lan.refresh" -> result.respondIo { lanWire() }
                "dashboard.lan.set" -> {
                    // KB-14: an absent `enabled` used to read as false and silently
                    // turn LAN access OFF (writing the loopback inbound address and
                    // reloading the running service). Dart always sends it.
                    val enabled = call.argument<Boolean>("enabled")
                        ?: invalidArgument("dashboard.lan.set requires enabled")
                    val port = call.argument<Int>("port")
                    // The form's optimistic-lock value, as transport invariant 4
                    // promises; without it a stale form silently overwrote a
                    // newer change.
                    val revision = call.argument<String>("revision")
                    result.respond { lanSet(enabled, port, revision) }
                }

                // --- per-app access control
                "apps.list" -> {
                    val refresh = call.argument<Boolean>("refresh") == true
                    val system = call.argument<Boolean>("system") == true
                    val nonInternet = call.argument<Boolean>("nonInternet") == true
                    // Package-manager scans belong off the main thread (the channel thread is it).
                    result.respond {
                        withContext(Dispatchers.IO) { FlroneApps.list(refresh, system, nonInternet) }
                            .map(FlroneApps.App::wire)
                    }
                }
                "apps.icon" -> result.respond {
                    withContext(Dispatchers.IO) { FlroneApps.icon(call.argument<String>("package").orEmpty()) }
                }
                // connections rows: path -> {package,label,icon} in one IO round trip, cached per path.
                "apps.process" -> result.respondIo {
                    FlroneApps.process(call.argument<String>("path").orEmpty())
                }
                // The access screen's smart selection: every installed package the mainland
                // rules call domestic. One query per app at most, cached per install.
                "apps.china" -> result.respond {
                    withContext(Dispatchers.IO) { ChinaApps.packages() }
                }
                // The traffic ledger's attribution feed is a core push now
                // (`connectionsWatch` with feed=attribution); nothing to arm here.

                // --- backup, restore and WebDAV -----------------------------------------------------
                // ADR 0005 phase 4: `backup.create` / `backup.restore` are gone. The Room snapshot and
                // THRN byte codec now live in Dart (`services/backup_write.dart` + `backup_store.dart`);
                // the host contributes only two facts Dart cannot derive (the UI documents and this
                // device's name/id) through the retained data-plane handlers below. `backup.open` —
                // the SAF picker's read-only decode — stays native; it returns the staged envelope
                // the confirmation dialog reads directly.
                "backup.open" -> result.respond { openBackupDocument() }
                // The UI documents a full-scope restore brings back. The native `backup.restore` used
                // to write these inline after the Room commit; with the Room write in Dart, the host
                // keeps only this narrow, idempotent writer around the same private helpers. The
                // WebDAV account is stripped by the caller and is never restored from a backup.
                // D-09: these are the restore path's only UI writes, so they commit synchronously —
                // "Restore complete" must mean the documents are on disk, not in the apply queue.
                "data.applyBackupUi" -> result.respondIo {
                    @Suppress("UNCHECKED_CAST")
                    // KB-14: a malformed payload must fail loudly. The old
                    // `?: emptyMap()` wrote nothing, still emitted the state
                    // events and answered success — "Restore complete" with no UI
                    // preferences restored. Dart sends `ui` on both restore paths
                    // (dashboard_api.dart applyBackupUi).
                    val ui = call.mapArgument("ui")
                        ?: invalidArgument("data.applyBackupUi requires ui as a map")
                    (ui["preferences"] as? Map<*, *>)?.let { uiStore.writePreferencesSync(it.mapKeys { (key, _) -> key.toString() }) }
                    // No `ui["settings"]` write: that was the retirement-time overlay, and
                    // the real settings document is restored by `settings.restore`.
                    // State lane: a restore replaces the document wholesale and nothing
                    // re-reads them afterwards, so a lost push leaves the screens on the
                    // pre-restore values until the app is restarted.
                    emit("preferences", uiStore.readPreferences(), EventPump.Lane.STATE)
                    emit("settings", settingsWire(), EventPump.Lane.STATE)
                    null
                }
                // ADR 0005 phases 0/1/4: all WebDAV channel methods are gone.
                // `webdav.check`, `webdav.get`/`webdav.set` moved to Dart earlier; phase 4 moved
                // `webdav.upload`/`webdav.read` to `services/backup_webdav.dart` (transport + index)
                // over the Dart-owned `backup.create` bytes (`services/backup_write.dart`). The four
                // Room rows remain only as the legacy-account fold on ready and the mirror of Dart
                // account writes.

                // --- documents and the share sheet
                "document.save" -> {
                    val name = call.argument<String>("name").orEmpty()
                    val content = call.argument<String>("content").orEmpty()
                    // Log exports carry credentials (URLs, keys); the native export always redacts
                    // (LogExport.build with redact = true), and so must anything that asks for it here.
                    val redact = call.argument<Boolean>("redact") == true
                    result.respond {
                        val text = withContext(Dispatchers.IO) {
                            if (!redact) content else {
                                // S-09: native log exports hide destinations by default.
                                val redactor = LogRedactor(hideDestinations = true)
                                content.lineSequence().joinToString("\n", transform = redactor::redact)
                            }
                        }
                        saveDocument(name, text)
                    }
                }
                // The same redactor the save path uses, offered on its own so a caller
                // that assembles a document from parts can redact the untrusted parts
                // and keep a section it has already made safe. The diagnostics bundle
                // needs exactly that: its [settings] keys are allow-listed, and a
                // blanket pass at save time turned every long camelCase key into <key>.
                "text.redact" -> {
                    val content = call.argument<String>("content").orEmpty()
                    result.respond {
                        withContext(Dispatchers.IO) {
                            val redactor = LogRedactor(hideDestinations = true)
                            content.lineSequence().joinToString("\n", transform = redactor::redact)
                        }
                    }
                }
                "share.text" -> {
                    val content = call.argument<String>("content").orEmpty()
                    result.respond { shareText(content) }
                }
                "config.check" -> result.respond { checkConfig(call.argument<String>("content").orEmpty()) }

                // --- the FFI path's slim surface (FlroneKernel): Dart drives the kernel
                // directly over dart:ffi and only DB/build work crosses here. ---
                // The one platform fact Dart cannot derive: where Room keeps its file.
                // `/data/data/<pkg>/databases` needs the package name, which the Dart side
                // has no way to learn, so it asks once at startup and then opens the file
                // itself. This is the last data-plane call on the channel.
                // The retired `routes.list` channel fallback is gone: the routing
                // data plane is the kernel's single table, with no legacy import.
                "data.path" -> {
                    // ADR 0006 stage C2c2b2: nothing here opens a database — the live data
                    // plane is documents. The answer names the real directories directly
                    // (`filesDir`, `documentsDir`); deriving them from a dead Room database
                    // path was a coupling that would break the day Key.DB_PROFILE was cleaned up.
                    result.respondIo {
                        // ADR 0002 phase 3c: the kernel owns the route documents and writes
                        // them under its base path, which the host sets to filesDir in
                        // CoreRuntime.setup. This side only reads, so the two must name the
                        // same directory.
                        val documentsDir =
                            java.io.File(activity.filesDir, "documents")
                        // ADR 0006 stage C1: the settings/markers documents live
                        // in the same directory. The mount is NOT here (stage C2):
                        // SagerNet.onCreate names it in every process, so a service
                        // that starts before any Dart engine reads the same store.
                        // ADR 0005 final stage: the same directory holds the
                        // Dart-owned profiles.json. Set the read view here so the
                        // first config.build after ready sees the document.
                        DartProfileStore.directory = documentsDir
                        // ADR 0005 phase 3: the rule-set picker reads srslist.h
                        // in pure Dart from filesDir/routeprofiles. Materialize
                        // the APK's bundled catalog first — the runtime copy is
                        // missing on a fresh install and stale after an update,
                        // and the Dart reader has no asset access.
                        RouteRepo.ensureCatalog()
                        // ADR 0005 phase 4: the backup write path is Dart-owned. These are the
                        // facts Dart cannot derive (app version, this device's id/name for the
                        // THRN meta, the localised default group name, and the preferences
                        // document the envelope embeds). Read-only; the `data.applyBackupUi`
                        // handler is the only writer, and the WebDAV credential is stripped by
                        // the caller.
                        mapOf(
                            "filesDir" to activity.filesDir.absolutePath,
                            "documentsDir" to documentsDir.absolutePath,
                            "appVersion" to BuildConfig.VERSION_NAME,
                            "deviceId" to DataStore.deviceId,
                            "deviceName" to DataStore.effectiveDeviceName(),
                            "defaultGroupName" to io.nekohasekai.sagernet.database.GroupRepo.defaultGroupName(),
                            "backupUi" to mapOf(
                                "preferences" to uiStore.readPreferencesForBackup(),
                            ),
                        )
                    }
                }
                // In-app diagnostics: the *Kotlin* view of the Dart-owned
                // profiles document. Dart's own status can say "1 group / 1
                // profile" while this process sees nothing (a missing directory,
                // a parse failure, a stale file); the data page shows both so a
                // "imported but not displayed" report is diagnosable without
                // logcat. Read-only; no cache is mutated.
                "data.profilesView" -> result.respondIo {
                    val groups = runCatching { DartProfileStore.groups().size }
                    val profiles = runCatching { DartProfileStore.profiles().size }
                    mapOf(
                        "directory" to (DartProfileStore.directory?.absolutePath ?: ""),
                        "exists" to DartProfileStore.documentExists(),
                        "groups" to groups.getOrDefault(-1),
                        "profiles" to profiles.getOrDefault(-1),
                        "error" to (groups.exceptionOrNull() ?: profiles.exceptionOrNull())
                            ?.let { error ->
                                // The exception this read actually threw first;
                                // `lastError` is a global "most recent parse
                                // failure" and can describe an unrelated
                                // earlier read.
                                error.message?.takeIf { it.isNotEmpty() }
                                    ?: DartProfileStore.lastError.orEmpty()
                            }
                            .orEmpty(),
                    )
                }
                // ADR 0006 stage C2c1: the backup container's SQL transport. It
                // replaces `data.roomSql`, whose `openRoom` op handed Dart a live
                // Room connection; this arm has no live-database handle at all and
                // only opens files in the app's own storage (see
                // FlroneRoomSnapshot.confinedContainerFile — `sager_net.db`, the
                // documents directory and the rule-set catalog are refused).
                // Stage C2c2a: the DAO row pumps are gone too; the backup's data
                // plane reads the documents (profiles.json, the kernel route
                // documents, settings.json/markers.json) and uses this arm only as
                // the container's SQL transport.
                "backup.container" -> result.respondIo {
                    @Suppress("UNCHECKED_CAST")
                    val args = (call.arguments as? Map<String, Any?>).orEmpty()
                    when (args["op"]) {
                        "open" -> FlroneRoomSnapshot.openContainer(args)
                        "close" -> { FlroneRoomSnapshot.closeContainer(args); null }
                        "exec" -> FlroneRoomSnapshot.exec(args)
                        "query" -> FlroneRoomSnapshot.query(args)
                        // NO_WRAP on the encode: dart's base64Decode rejects
                        // DEFAULT's 76-column newlines (decode below stays
                        // DEFAULT — it accepts either form).
                        // The path is Dart's; the object confines it to the app's
                        // own storage before anything is read or written (see
                        // FlroneRoomSnapshot.confinedContainerFile).
                        "readBytes" -> {
                            val file = FlroneRoomSnapshot.confinedContainerFile(args["path"] as? String ?: "")
                            // Bounded before the read: the whole file would otherwise be a byte
                            // array and a base64 string on this process's heap at the same time.
                            FlroneImports.requireFileCap(
                                file.length(), "The backup container is too large to read",
                            )
                            mapOf("bytes" to android.util.Base64.encodeToString(
                                file.readBytes(), android.util.Base64.NO_WRAP))
                        }
                        "writeBytes" -> {
                            val file = FlroneRoomSnapshot.confinedContainerFile(args["path"] as? String ?: "")
                            // KB-14: a missing/non-string `bytes` used to decode as
                            // "" — Base64.decode("") returns an EMPTY array without
                            // throwing — and then writeBytes(empty) truncated the
                            // staged container to zero bytes and answered success.
                            // A malformed write must not destroy the file.
                            val encoded = args["bytes"] as? String
                                ?: invalidArgument("backup.container writeBytes requires bytes as a base64 string")
                            val bytes = android.util.Base64.decode(encoded, android.util.Base64.DEFAULT)
                            // The same bound on the way in: the decoded payload is the heap spike.
                            FlroneImports.requireFileCap(
                                bytes.size.toLong(), "The backup container is too large to write",
                            )
                            file.writeBytes(bytes)
                            null
                        }
                        else -> error("unknown backup.container op: ${args["op"]}")
                    }
                }
                // ADR 0006 stage C2c2a: the backup's settings/markers documents.
                // The export reads the live settings/markers documents through the
                // snapshot ops (the host is their only writer, and the Dart side
                // cannot read the documents directory through `backup.container`).
                // A restore merges/replaces them in one call each: the merge rules
                // (device-local, Android-only, selection repair) live in
                // FlroneRoomSnapshot.restoreSettings, so the writer stays singular.
                "settings.snapshot" -> result.respondIo { FlroneRoomSnapshot.settingsSnapshot() }
                "markers.snapshot" -> result.respondIo { FlroneRoomSnapshot.markersSnapshot() }
                "settings.restore" -> result.respondIo {
                    // KB-14: a malformed call must fail loudly. The old `orEmpty()`
                    // turned absent/non-map arguments into `{}`, and restoreSettings
                    // reads `hasSettings` as false then — its "selection repair
                    // only" branch — so a restore silently did nothing and still
                    // answered success. Dart always sends a real map
                    // (room_snapshot_host.dart restoreSettings).
                    @Suppress("UNCHECKED_CAST")
                    val args = (call.arguments as? Map<String, Any?>)
                        ?: invalidArgument("settings.restore arguments must be a map")
                    if (!args.containsKey("hasSettings")) {
                        invalidArgument("settings.restore requires hasSettings")
                    }
                    restoreSettingsAndPublish(args)
                }
                // KB-14: a malformed call must fail loudly. The old `orEmpty()`
                // turned a missing payload into `rows = null`, and tableRows(null)
                // is an empty list — so `replaceMarkers` wrote an empty markers
                // document over the live one and answered success. Dart always
                // sends `rows` (room_snapshot_host.dart restoreMarkers).
                "markers.restore" -> result.respondIo {
                    @Suppress("UNCHECKED_CAST")
                    val args = (call.arguments as? Map<String, Any?>)
                        ?: invalidArgument("markers.restore arguments must be a map")
                    if (!args.containsKey("rows")) invalidArgument("markers.restore requires rows")
                    // The key's PRESENCE is not enough: tableRows answers an empty
                    // list for anything that is not a staged table or a list of
                    // maps, so `rows: null`, a string, or a list of non-maps still
                    // reached replaceMarkers(emptyList()) and wiped every marker.
                    val rows = args["rows"]
                    if (rows !is List<*> || rows.any { it !is Map<*, *> }) {
                        invalidArgument("markers.restore rows must be a list of row objects")
                    }
                    FlroneRoomSnapshot.restoreMarkers(args)
                    null
                }
                // Symmetric rollback for a failed restore: capture the two
                // settings documents and the three UI documents before the
                // first write, put them back on failure (settings/markers as
                // raw bytes so an absent document stays absent; UI documents
                // as the raw JSON strings the bridge stores them as).
                "settings.documents.snapshot" -> result.respondIo {
                    FlroneRoomSnapshot.snapshotDocuments() + uiStore.uiDocSnapshot()
                }
                // KB-14: a malformed call must fail loudly. The old `orEmpty()`
                // let a payload with no `settings`/`markers` key through, and
                // restoreDocuments treats a missing key exactly like an explicit
                // null — which SettingsJsonStore.restoreRaw turns into DELETING the
                // live document. One absent key destroyed both documents and still
                // answered success. A key that is PRESENT and null stays legal: it
                // means "this document did not exist before", which is how the
                // rollback restores an absent-before file (Dart always sends both
                // keys; see room_snapshot_host.dart restoreDocuments).
                "settings.documents.restore" -> result.respondIo {
                    val args = (call.arguments as? Map<String, Any?>)
                        ?: invalidArgument("settings.documents.restore arguments must be a map")
                    for (name in listOf("settings", "markers")) {
                        if (!args.containsKey(name)) {
                            invalidArgument("settings.documents.restore requires the $name key (null means it was absent)")
                        }
                    }
                    val documents = FlroneRoomSnapshot.restoreDocuments(args)
                    val result = uiStore.restoreUiDocSet(args)
                    if (result.restored != null) {
                        emit("preferences", result.restored, EventPump.Lane.STATE)
                        emit("settings", settingsWire(), EventPump.Lane.STATE)
                    }
                    listOf(documents, result.note).filter { it.isNotEmpty() }.joinToString(" ")
                }
                // Attaching the documents directory: establish the read-only views of
                // the Go/Dart-owned documents and publish host facts (batteryExempt)
                // that Go's settingsWire reads. No legacy route format exists: a
                // missing `route_object.json` is the kernel's native default route
                // object.
                "data.documents" -> result.respondIo {
                    val dir = java.io.File(activity.filesDir, "documents")
                    // ADR 0005 phase 3: the routing screen no longer takes the
                    // `data.path` -> SQLite path, so establish the read-only view
                    // of the Go-owned documents here (this runs on every attach,
                    // before any config.build). DartProfileStore must name the same
                    // directory as route_store.go's documentsDir or the config builder
                    // and the route picker read a stale snapshot.
                    DartProfileStore.directory = dir
                    // SettingsJsonStore is already mounted here: SagerNet.onCreate
                    // names it in every process (ADR 0006 stage C2), before any
                    // settings read in this one.
                    HostFactsStore.directory = dir
                    publishHostFacts(dir)
                    null
                }
                // Wi-Fi rules in ffiMode: Dart asks the core whether the config needs Wi-Fi
                // state and enables the monitor here. Only the Android callback stays on this
                // side; every change is announced so the core re-reads the SSID/BSSID.
                "wifi.watch" -> {
                    // KB-14: an absent `enabled` used to read as false and clear the
                    // Wi-Fi change hook silently.
                    val enabled = call.argument<Boolean>("enabled")
                        ?: invalidArgument("wifi.watch requires enabled")
                    // One stable sink per engine; a disable only clears ours, so
                    // a newer engine that already rebound the hook survives.
                    FlroneKernel.onWifiChanged = when {
                        enabled -> wifiChangedSink
                        FlroneKernel.onWifiChanged === wifiChangedSink -> null
                        else -> FlroneKernel.onWifiChanged
                    }
                    DataStore.baseService?.watchWifiRules(enabled)
                    result.success(null)
                }
                // Lifecycle breadcrumbs from the FFI driver, written into the same core.log the
                // log screen shows. A restart loop is otherwise invisible: the core simply
                // closes, and nothing in its own output says who asked for it or why.
                "log.note" -> result.respondIo {
                    KernelServiceActions.note(call.argument<String>("text").orEmpty())
                    null
                }
                "config.prepare" -> result.respond {
                    // The native DB owns the selection. Dart sends no id: a UI/group
                    // id or 0 is never a ProxyEntity id. The Go configBuild action
                    // reads the documents this prepared.
                    KernelServiceActions.prepareStart()
                }
                // A15: the last accepted config, so a relaunch or a silent start does
                // not pay for a build whose inputs are unchanged. Same bodies the old
                // service bridge used (AppliedConfigStore owns the record); the kernel
                // owns the reuse rule (fingerprint comparison, completeness,
                // clear-before-push). The UI engine's KernelService makes these calls
                // once it drives the core itself.
                "config.fingerprint" -> result.respondIo { AppliedConfigStore.fingerprint() }
                "config.appliedGet" -> result.respondIo {
                    val fingerprint = AppliedConfigStore.appliedFingerprint()
                    val options = AppliedConfigStore.appliedOptions()
                    if (fingerprint == null || options == null) null
                    else mapOf("fingerprint" to fingerprint, "options" to options)
                }
                // KB-14: a malformed record must fail loudly. The old guard stored
                // nothing and answered success, so the caller believed it had
                // saved the applied config while the relaunch/silent-start cache
                // stayed empty. Dart always sends both (applied_config_record.dart).
                "config.appliedSet" -> result.respondIo {
                    val fingerprint = call.argument<String>("fingerprint")
                    if (fingerprint.isNullOrEmpty()) invalidArgument("config.appliedSet requires a fingerprint")
                    val options = call.mapArgument("options")
                        ?: invalidArgument("config.appliedSet requires options as a map")
                    AppliedConfigStore.store(fingerprint, options)
                    null
                }
                "config.appliedClear" -> result.respondIo { AppliedConfigStore.clear(); null }
                // The driver pushes its real FFI-attach state after
                // KernelService.initialize(). Engine existence alone is not proof
                // the driver attached: initialize() returns silently when
                // libthrone.so is absent. Gate FlroneKernel.ffiMode on this fact so a
                // phantom driver cannot disable rates / no-op every kernel op.
                // The old service bridge served the same arm.
                "driver.ready" -> {
                    // KB-14: an absent `ready` used to read as false and drop the
                    // FFI claim. And the drop must be identity-guarded: a late
                    // `ready=false` from a replaced engine must not clear the new
                    // engine's claim (see FlroneKernel.setFfiModeForOwner).
                    val ready = call.argument<Boolean>("ready")
                        ?: invalidArgument("driver.ready requires ready")
                    FlroneKernel.setFfiModeForOwner(ready, kernelClaim)
                    result.success(null)
                }
                // A native UI kernel has no service bridge to install the
                // platform→Dart reload/stop/start callbacks. Bind them to this
                // engine's event stream; a closed bridge's emit is a no-op.
                "kernel.bindUiKernel" -> result.respond {
                    FlroneKernel.onReloadWanted = reloadWantedSink
                    FlroneKernel.onStopWanted = stopWantedSink
                    FlroneKernel.onStartWanted = startWantedSink
                    null
                }
                "state.setMode" -> result.respondIo {
                    FlroneKernel.setMode(call.argument<String>("mode") ?: invalidArgument("Missing mode"))
                    null
                }
                // The service used to write these two right after proxy.init(); the FFI driver
                // owns the start now, so it reports them once the core is actually up. The
                // reply waits for the main-looper promote (markRunningAwait): the driver emits
                // `Started` right after this returns, and the card's start-time test/probe must
                // find `serviceState.connected` already true (P0-1).
                "state.markRunning" -> result.respondIo {
                    val ids = (call.argument<List<*>>("involvedProfileIds") ?: emptyList<Any?>())
                        .mapNotNull { (it as? Number)?.toLong() }
                    KernelRunningState.markRunningAwait(ids)
                    null
                }
                "state.clearRunning" -> result.respondIo {
                    KernelRunningState.clearRunning()
                    null
                }
                // The kernel's status snapshot; this is the sole source of the
                // notification's speed line (there is no service-side traffic looper).
                "state.stats" -> {
                    KernelServiceActions.publishKernelStats(
                        txRate = (call.argument<Number>("txRate"))?.toLong() ?: 0L,
                        rxRate = (call.argument<Number>("rxRate"))?.toLong() ?: 0L,
                        txTotal = (call.argument<Number>("txTotal"))?.toLong() ?: 0L,
                        rxTotal = (call.argument<Number>("rxTotal"))?.toLong() ?: 0L,
                    )
                    result.success(null)
                }
                "updates.check" -> result.respond { updatesWire() }
                // The Dart updater's install step: the UI has downloaded and checksum-verified
                // the APK into the update directory; this re-derives the offer and hands the
                // file to the PackageInstaller session. See updatesInstall().
                "updates.install" -> result.respondIo { updatesInstall(call.argument<String>("path")) }
                "battery.open" -> result.respondIo {
                    openBatterySettings()
                    settingsWire()
                }
                // The General page's "Background restrictions" row: the vendor's own
                // autostart screen, else the app details page. Answering with the
                // settings wire refreshes batteryExempt/batteryRestricted on return.
                "system.autostart" -> result.respondIo {
                    openAutostartSettings()
                    settingsWire()
                }
                "systemProxy.set" -> {
                    // Upstream's switch: the VPN service writes its mixed inbound into the system
                    // settings, which API 29 allows and the proxy-only mode cannot do at all.
                    // KB-14: an absent `enabled` used to read as false and disable the system
                    // HTTP proxy silently.
                    val enabled = call.argument<Boolean>("enabled")
                        ?: invalidArgument("systemProxy.set requires enabled")
                    if (!systemProxyAvailable()) {
                        result.error("unsupported", "The system HTTP proxy needs VPN mode and Android 10 or newer", null)
                    } else {
                        // DataStore is a Room row: the write and the read-back are both queries.
                        result.respondIo {
                            DataStore.appendHttpProxy = enabled
                            if (DataStore.serviceState.canStop) {
                                SagerNet.reloadService()
                                FlroneBridge.routeMoved()
                            }
                            mapOf("available" to true, "enabled" to DataStore.appendHttpProxy)
                        }
                    }
                }
                else -> result.error(
                    "unsupported",
                    "This screen is not wired to Throne yet: ${call.method}",
                    null,
                )
            }
        } catch (e: InvalidArgument) {
            Logs.w(e)
            result.error("invalid_argument", e.message ?: "Invalid argument", null)
        } catch (e: Exception) {
            Logs.w(e)
            result.error("failed", e.message ?: e.javaClass.simpleName, null)
        } catch (e: Throwable) {
            // An Error (NoSuchMethodError on an older API, ExceptionInInitializerError,
            // a ClassCastException from a hostile wire map) used to escape this
            // callback and crash the app — the same class of failure as the old
            // longVersionCode crash. Answer with an error instead.
            Logs.w(e)
            result.error("fatal", e.message ?: e.javaClass.simpleName, null)
        }
    }

    // -------------------------------------------------------------------------------------------- live views

    private fun setLogsVisible(visible: Boolean) {
        // Capture is opt-in: with openLogs off the core writes nothing, so there
        // is no tail to poll. The UI gates the subscription too; this is the
        // host-side belt for a caller that asks anyway.
        if (!visible || !io.flrone.bridge.LogCapture.enabled) {
            FlroneLogs.stop()
            return
        }
        // wire() now runs inside FlroneLogs on a background dispatcher; emit posts to UI.
        FlroneLogs.start(scope) { emitBulk("logs", it) }
    }

    /**
     * The client publishes its model every 100 ms; the panel's feed relays at 400 ms and only what
     * changed, which is what the native panel's diffing achieved on a slower path.
     */
    private fun setTestSessionVisible(visible: Boolean) {
        testSessionJob?.cancel()
        testSessionJob = null
        if (!visible) {
            lastTestSession = null
            return
        }
        testSessionJob = scope.launch {
            while (isActive) {
                val wire = withContext(Dispatchers.IO) { FlroneTestSessions.wire() }
                if (wire != lastTestSession) {
                    lastTestSession = wire
                    emit("testSession", wire)
                }
                delay(400)
            }
        }
    }

    /** Memory is cheap to read but not free on a television, so it is sampled only while a panel shows it. */
    private fun setMemoryVisible(visible: Boolean) {
        memoryJob?.cancel()
        memoryJob = null
        if (!visible) return
        memoryJob = scope.launch {
            while (isActive) {
                // memoryWire() only calls Debug.getMemoryInfo and Runtime (no HTTP
                // any more), but a 2 s sample still belongs off the main looper.
                emit("memory", withContext(Dispatchers.IO) { memoryWire() })
                delay(2000)
            }
        }
    }

    /**
     * What the memory panel shows, all of it from Android's own accounting.
     *
     * `Debug.MemoryInfo` reports PSS — what the process actually has resident — and splits it by
     * allocator: `dalvikPss` for the ART heap, `nativePss` for native allocations (the Go runtime is
     * one) and `otherPss` for the rest. The three add up to `totalPss`, so the panel can show four
     * numbers that agree with each other without any arithmetic of its own.
     *
     * The core used to grade itself instead: `Status().Memory` is the heap the Go runtime has
     * *mapped*, which is a different quantity from resident memory and can exceed RSS. On a 286 MB
     * process it read 319 MB, and every way of folding it into the panel produced a part larger
     * than the whole.
     *
     * `heapInuse`/`heapIdle` stay the ART heap's own counters: they answer "how full is the heap",
     * which PSS cannot.
     */
    private fun memoryWire(): Map<String, Any?> {
        val runtime = Runtime.getRuntime()
        val heapUsed = runtime.totalMemory() - runtime.freeMemory()
        val info = Debug.MemoryInfo()
        Debug.getMemoryInfo(info)
        fun kb(value: Int) = value.toLong() * 1024
        return mapOf(
            "total" to runtime.maxMemory(),
            "app" to kb(info.dalvikPss),
            "core" to kb(info.nativePss),
            "other" to kb(info.otherPss),
            "rss" to kb(info.totalPss),
            "running" to DataStore.serviceState.connected,
            "remote" to false,
            "heapInuse" to heapUsed,
            "heapIdle" to (runtime.totalMemory() - heapUsed),
        )
    }

    // -------------------------------------------------------------------------------------------- egress

    private suspend fun egressWire(force: Boolean = false): Map<String, Any?> = withContext(Dispatchers.IO) {
        // The probe reaches the internet through the mixed inbound, which nothing answers until the core is up. Rather
        // than leaving the card blank while stopped, ask over the phone's own connection: the answer is the address
        // this device appears as without the tunnel, and `direct` tells the screen which of the two it is looking at.
        // A connected session with no mixed inbound (disabled in VPN mode, no port) has no route at all: the probe
        // fails and the error reaches the card. It must not answer over the device network, because `direct: false`
        // would then present the phone's own address as the tunnel's exit.
        val direct = !DataStore.serviceState.connected
        val cachedAt = FlroneEgress.cachedAt(direct)
        var failure: String? = null
        // A forced tap joins an in-flight probe instead of cancelling and starting a
        // second race (see EgressProbeGate); a double tap therefore costs one check.
        val info = FlroneEgress.probe(force = force, direct = direct) { failure = it }
        val checkedAt = FlroneEgress.cachedAt(direct)
        // `failure` is a mutable capture, so narrowing it into a local (rather than `!!` on the
        // var) stays correct if `onError` ever becomes asynchronous.
        val forcedFailure = if (force && checkedAt == cachedAt) failure else null
        if (forcedFailure != null) error(forcedFailure)
        if (info.isEmpty) error(failure ?: "Unreachable")
        if (force) FlroneEgress.touch(direct)
        val reportedAt = FlroneEgress.cachedAt(direct)
        // "Look up exit country" (General → Exit detection) turns the country
        // off at the card, not at the probe: the address and ISP still come
        // from the same answer, only the country fields are withheld. Without
        // this the toggle was stored and never read.
        val countryOn = DataStore.exitCountryLookup
        // Bettbox's normalization: a domestic provider labels a Hong Kong, Macau or Taiwan
        // address CN (or supplies only the region text), so the flag and country row derive
        // the real region before the card sees them.
        val countryCode = FlroneEgress.normalizeCountryCode(
            info.country,
            info.countryName,
            info.region,
        )
        val countryName = FlroneEgress.normalizeCountry(
            info.countryName,
            countryCode,
            info.region,
        )
        // S7: the route version this answer belongs to, read after the probe finished. A route
        // that moved while the request was in flight (a proxy switch, a mode change, a reload)
        // stamps a newer version here than the one the card started under, so the card discards
        // this address instead of painting the old exit under the new selection.
        val routeVersion = FlroneBridge.routeVersion()
        mapOf(
            "ip" to info.ip,
            "country" to countryCode.takeIf { countryOn && it.isNotEmpty() },
            "countryName" to countryName?.takeIf { countryOn },
            "region" to info.region,
            "city" to info.city,
            "isp" to info.isp,
            "organization" to info.organization,
            "asn" to info.asn,
            "type" to info.type,
            // Honest by construction: the probe only fills this slot over the mixed inbound, so a cached answer from
            // an earlier connected session is not shown as a direct one, and a failed tunnel probe never lands here.
            "direct" to direct,
            "ipSource" to (info.source?.substringAfter("://")?.substringBefore('/') ?: "ip-api.com"),
            // A fresh probe carries the moment it was measured; a normal cache hit keeps that
            // honest time, while a forced failure above never reaches this wire at all.
            "checkedAt" to (reportedAt.takeIf { it > 0 } ?: System.currentTimeMillis()),
            "routeVersion" to routeVersion,
        )
    }

    // ------------------------------------------------------------------------------------------------ LAN access

    /**
     * Whether the running service answers on the LAN.
     *
     * Throne's mixed inbound binds to a configured address; loopback keeps the proxy private to the device and a
     * wildcard address shares it with everything on the same network. That choice *is* the LAN switch, so this reads
     * and writes the same setting the core configuration is built from.
     */
    private fun lanWire(): Map<String, Any?> {
        val shared = isSharedInbound()
        val port = DataStore.inboundSocksPort
        val addresses = lanAddresses()
        val endpoints = if (shared && DataStore.serviceState.connected) {
            addresses.map { "$it:$port" }
        } else {
            emptyList()
        }
        return mapOf(
            "addresses" to addresses,
            "canToggle" to true,
            "running" to (shared && DataStore.serviceState.connected),
            "enabled" to shared,
            "profileId" to (FlroneBridge.catalog.selectedGroupId.takeIf { it > 0 } ?: -1),
            "revision" to io.flrone.bridge.LanRevision.current(port, DataStore.inboundAddress),
            "stamp" to io.flrone.bridge.LanRevision.current(port, DataStore.inboundAddress),
            "error" to null,
            "bindings" to listOf(
                mapOf(
                    "tag" to "mixed",
                    "type" to "mixed",
                    "tls" to false,
                    "authentication" to false,
                    "port" to port,
                    "endpoints" to endpoints,
                    "lan" to shared,
                )
            ),
            "activeBindings" to if (endpoints.isEmpty()) emptyList<Map<String, Any?>>() else listOf(
                mapOf("tag" to "mixed", "type" to "mixed", "port" to port, "endpoints" to endpoints, "lan" to true)
            ),
        )
    }

    private suspend fun lanSet(enabled: Boolean, port: Int?, revision: String?): Map<String, Any?> = withContext(Dispatchers.IO) {
        if (lanBusy) error("Already switching the LAN listener")
        lanBusy = true
        try {
            // The form's revision guard: a save over a change it never saw is
            // refused instead of overwriting it. An empty revision is an older
            // UI and keeps last-write-wins.
            val current = io.flrone.bridge.LanRevision.current(
                DataStore.inboundSocksPort, DataStore.inboundAddress
            )
            if (!io.flrone.bridge.LanRevision.matches(revision, current)) {
                error("The LAN listener changed since this form was opened; reload and try again")
            }
            if (port != null) DataStore.inboundSocksPort = port
            // One "on" value for the whole app: SettingsRegistry.LAN_ADDRESS ("::"),
            // the same literal the settings schema writes and the consumers
            // (FlroneEgress, Nets) special-case. Writing "0.0.0.0"
            // here made every `if (it == "::")` check miss and left the LAN
            // listener bound to an address the rest of the code did not expect.
            val address = if (enabled) SettingsRegistry.LAN_ADDRESS else SettingsRegistry.LOOPBACK_ADDRESS
            if (address != DataStore.inboundAddress) {
                DataStore.inboundAddress = address
                if (DataStore.serviceState.canStop) SagerNet.reloadService()
            }
            lanWire().also { emit("lan", it) }
        } finally {
            lanBusy = false
        }
    }

    private fun isSharedInbound(): Boolean {
        val address = DataStore.inboundAddress
        return address.isNotBlank() && address != SettingsRegistry.LOOPBACK_ADDRESS && address != "127.0.0.1" && address != "::1"
    }

    private fun lanAddresses(): List<String> = runCatching {
        NetworkInterface.getNetworkInterfaces().toList()
            .filter { it.isUp && !it.isLoopback }
            .flatMap { it.inetAddresses.toList() }
            .filter { !it.isLoopbackAddress && it.hostAddress?.contains(':') != true }
            .mapNotNull { it.hostAddress }
    }.getOrDefault(emptyList())

    // ------------------------------------------------------------------------------------------------ documents

    private suspend fun saveDocument(name: String, content: String): Boolean? {
        val host = activity as? FlroneActivity ?: return false
        val mime = when {
            name.endsWith(".json", ignoreCase = true) -> "application/json"
            name.endsWith(".log", ignoreCase = true) -> "text/plain"
            else -> "application/octet-stream"
        }
        val uri = host.pickSaveTarget(name, mime) ?: return null
        return withContext(Dispatchers.IO) {
            runCatching {
                // A null stream means nothing was written; reporting success here would let the
                // UI confirm an export that did not happen.
                val output = host.contentResolver.openOutputStream(uri) ?: error("cannot open $uri")
                output.use { it.write(content.toByteArray(Charsets.UTF_8)) }
                true
            }.onFailure { Logs.w(it) }.getOrDefault(false)
        }
    }

    private suspend fun shareText(content: String): Boolean {
        if (content.isBlank()) return false
        return runCatching {
            activity.startActivity(
                Intent.createChooser(
                    Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, content),
                    null,
                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
            true
        }.onFailure { Logs.w(it) }.getOrDefault(false)
    }

    /**
     * The local "Restore" entry: the user picks the file, and either the JSON envelope the local
     * "Backup" entry wrote or a `.thrbackup` container ends up as the same staged payload the WebDAV
     * read produces. A cancelled picker answers null, which the page treats as "nothing chosen"
     * rather than "no backup"; a file that is neither is an error the page can show.
     */
    private suspend fun openBackupDocument(): Map<String, Any?>? {
        val host = activity as? FlroneActivity ?: error("The file picker is unavailable")
        val uri = host.pickDocument() ?: return null
        // S-07: the picker's content URI is streamed into a private container
        // file, never buffered whole. THRN containers reach Dart by path
        // (`thrPath`); a non-container is read as text under the smaller cap.
        return withContext(Dispatchers.IO) {
            val container = FlroneBackup.newContainerFile()
            var handedOver = false
            try {
                val size = host.contentResolver.openInputStream(uri)?.use {
                    FlroneImports.copyCapped(
                        it,
                        container,
                        FlroneImports.MAX_BACKUP_BYTES,
                        "The backup is too large to open",
                    )
                } ?: error("The selected file cannot be read")
                if (FlroneBackup.hasMagic(container)) {
                    val envelope = FlroneBackup.stageFileBlocking(container)
                        ?: error("This is not a Throne backup")
                    // Dart owns the container file from here: restore deletes it
                    // on success and on failure, and the TTL prune catches a
                    // confirmation the user abandoned.
                    handedOver = true
                    envelope
                } else {
                    FlroneImports.requireTextCap(size.toInt(), "The file is too large to import")
                    val text = container.readText(Charsets.UTF_8)
                    FlroneBackup.openJson(text) ?: error("This is not a Throne backup")
                }
            } finally {
                if (!handedOver) runCatching { container.delete() }
            }
        }
    }

    /** A picked file becomes the same draft a pasted link becomes, so both open the same editor. */
    private suspend fun importFile(): Map<String, Any?>? {
        val host = activity as? FlroneActivity ?: return null
        val uri = host.pickDocument() ?: return null
        val text = withContext(Dispatchers.IO) {
            // A read failure stays "nothing chosen" (the old behaviour); a cap breach is a
            // diagnosable refusal and is reported instead of silently swallowed.
            runCatching {
                host.contentResolver.openInputStream(uri)?.use {
                    String(
                        FlroneImports.readCapped(it, FlroneImports.MAX_IMPORT_BYTES, "The file is too large to import"),
                        Charsets.UTF_8,
                    )
                }
            }.getOrElse { error -> if (error is FlroneImports.TooLarge) throw error else null }.orEmpty()
        }
        if (text.isBlank()) return null
        return FlroneProfiles.decodeIntent(text.trim())
    }

    // ------------------------------------------------------------------------------------------------ JSON editing

    /** The document keys a group's configuration may carry; everything else is an app setting. */
    private val CONFIG_KEYS = setOf("name", "url", "autoUpdate", "updateIntervalMinutes", "nodes")

    /** "DNS, routing rules and log settings are app settings": the Throne split the document follows. */
    private fun refuseForeignConfigKey(key: String): Nothing =
        error("\"$key\" is not part of the configuration; DNS, routing rules and log settings are app settings")

    /**
     * The configuration is the group's manifest — name, url, autoUpdate, updateIntervalMinutes and its nodes.
     * DNS and routing live in the app settings as in Throne, so those keys are refused here instead of being
     * dropped by a save that only reads the manifest.
     */
    private suspend fun checkConfig(content: String): Any? = withContext(Dispatchers.IO) {
        val parsed = JsonTree.parse(content)
        val root = parsed.root ?: error(parsed.error.ifBlank { "Not valid JSON" })
        if (root.type != JsonType.Object) error("The configuration must be a JSON object")
        for (key in root.keys) if (key !in CONFIG_KEYS) refuseForeignConfigKey(key)
        root.member("name")?.takeIf { it.type != JsonType.String }?.let { error("\"name\" must be a string") }
        root.member("url")?.takeIf { it.type != JsonType.String }?.let { error("\"url\" must be a string") }
        root.member("autoUpdate")?.takeIf { it.type != JsonType.Bool }?.let { error("\"autoUpdate\" must be true or false") }
        root.member("updateIntervalMinutes")?.takeIf { it.type != JsonType.Number }?.let { error("\"updateIntervalMinutes\" must be a number") }
        root.member("nodes")?.takeIf { it.type != JsonType.Array }?.let { error("\"nodes\" must be an array") }
        null
    }

    // ------------------------------------------------------------------------------------------------ updates

    private suspend fun updatesWire(): Map<String, Any?> = withContext(Dispatchers.IO) {
        when (val result = UpdateChecker.check(app, withNotes = true)) {
            is UpdateChecker.Result.UpToDate -> mapOf(
                "available" to false,
                "version" to BuildConfig.VERSION_NAME,
                "hasMetadata" to true,
            )
            is UpdateChecker.Result.Available -> {
                val offer = result.offer
                mapOf(
                    "available" to true,
                    "version" to offer.versionName,
                    "notes" to offer.notes,
                    "notesZh" to offer.notesZh,
                    "hasMetadata" to true,
                    "downloadUrl" to offer.apk?.url,
                    "url" to offer.release.htmlUrl,
                    // The installable offer's manifest facts (throne-update.json, already parsed
                    // by the checker): Dart downloads the APK and verifies it against this
                    // digest before it may call updates.install. All null on a browser-only
                    // offer, which stays download-in-browser.
                    "sha256" to offer.expected?.sha256,
                    "size" to offer.expected?.size,
                    "apkName" to offer.expected?.name,
                    "abi" to offer.abi,
                    "updateDir" to UpdateManager.updateDirectory().absolutePath,
                )
            }
            is UpdateChecker.Result.Failed -> mapOf(
                "available" to false,
                "version" to BuildConfig.VERSION_NAME,
                "hasMetadata" to false,
            )
        }
    }

    /**
     * `updates.install`: the loop's last step. Dart has downloaded the APK into
     * [UpdateManager.updateDirectory] and verified its SHA-256 against the manifest digest the
     * checker sent on `updates.check`; this side does not take Dart's word for it — it validates
     * the path, re-derives the offer (a fresh manifest read, so the expected digest is the live
     * one), re-runs the full verifier (size, digest, package identity, version, signatures,
     * signer pin) and commits the PackageInstaller session. The session's own result — the
     * confirm dialog while the app is foreground, cancelled/failed notifications otherwise —
     * flows back through [UpdateManager.onInstallStatus].
     */
    private suspend fun updatesInstall(path: String?): Map<String, Any?> = withContext(Dispatchers.IO) {
        val file = UpdateManager.downloadedFile(
            UpdateManager.updateDirectory(),
            path ?: invalidArgument("Missing path"),
        )
        val offer = when (val result = UpdateChecker.check(app)) {
            is UpdateChecker.Result.Available -> result.offer.takeIf { it.installable }
                ?: error(app.getString(R.string.update_reason_no_manifest))
            is UpdateChecker.Result.UpToDate -> error(app.getString(R.string.update_up_to_date))
            is UpdateChecker.Result.Failed -> error(result.message)
        }
        UpdateVerifier.verify(app, file, offer)
        UpdateManager.installVerified(offer, file)
        mapOf("started" to true, "version" to offer.versionName)
    }

    private fun openBatterySettings() {
        runCatching {
            activity.startActivity(
                Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                    .setData(Uri.parse("package:${app.packageName}"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.onFailure {
            runCatching {
                activity.startActivity(
                    Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            }.onFailure { Logs.w(it) }
        }
    }

    /** The vendor autostart screen (BatteryOptimizations falls back to app details). */
    private fun openAutostartSettings() {
        runCatching {
            activity.startActivity(io.nekohasekai.sagernet.utils.BatteryOptimizations.autostartIntent(app))
        }.onFailure {
            Logs.w("autostart screen refused: ${it.message}")
            openBatterySettings()
        }
    }

    private fun notificationPermissionState(): Map<String, Any?> {
        val granted = if (Build.VERSION.SDK_INT >= 33) {
            ContextCompat.checkSelfPermission(app, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        } else true
        val enabled = NotificationManagerCompat.from(app).areNotificationsEnabled()
        return mapOf("granted" to granted, "enabled" to enabled, "sdk" to Build.VERSION.SDK_INT)
    }

    private fun openNotificationSettings() {
        runCatching {
            activity.startActivity(
                Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                    .putExtra(Settings.EXTRA_APP_PACKAGE, app.packageName)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
        }.onFailure { Logs.w(it) }
    }

    /** The system HTTP proxy is written by the VPN service, so proxy-only mode cannot offer it. */
    private fun systemProxyAvailable(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && DataStore.serviceMode == Key.MODE_VPN

    private fun batteryExempt(): Boolean = runCatching {
        val power = activity.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
        power.isIgnoringBatteryOptimizations(activity.packageName)
    }.getOrDefault(false)

    /** Publishes host facts (batteryExempt) so Go's settingsWire can read them. */
    private fun publishHostFacts(dir: java.io.File) {
        HostFactsStore.writeHostFacts(mapOf("batteryExempt" to batteryExempt()))
    }

    /**
     * The share / open-with payload, delivered once per intent: the first `intent.take` after an
     * intent arrives consumes it (per the ready payload's contract), and a later intent starts the
     * cycle again — [notifyIntentAvailable] tells the UI to ask again. Two intents before either is
     * taken keep only the latest, as `setIntent` replaced the first.
     */
    private fun takeIntent(): String? {
        if (pendingIntent == null) {
            val intent = activity.intent
            if (intent != null && intent !== deliveredIntent) {
                // A file arrives in the data slot when it was opened (VIEW) and in the stream slot when it
                // was shared (SEND); the text slot is the QR scanner's and the share sheet's.
                pendingIntent = intent.takeIf { it.action != Intent.ACTION_MAIN }?.dataString
                    ?: intent.getStringExtra(Intent.EXTRA_TEXT)
                    ?: intent.streamUri?.toString()
                deliveredIntent = intent
            }
        }
        return pendingIntent.also { pendingIntent = null }
    }

    /**
     * A new intent has replaced the old one; the UI picks it up with `intent.take`. When the UI is
     * not attached the intent still waits for the next `ready`, so nothing is lost — only the ping
     * is, and the pending flag re-raises it in [onListen].
     */
    fun notifyIntentAvailable() {
        if (sink == null) {
            intentAvailablePending = true
            return
        }
        // State lane: the ping is not repeated, so a dropped one strands the intent until the
        // next share replaces it.
        emit("intentAvailable", true, EventPump.Lane.STATE)
    }

    // ------------------------------------------------------------------------------------------------ payloads

    /**
     * Answers `ready` and seeds the pushState baselines with what it just sent.
     *
     * Without the baselines the first push after this answer would rebuild the catalog and emit it
     * again — the very duplicate this release removes — and pushState stays silent until this has
     * answered, so nothing is emitted twice around the first frame.
     */
    @Suppress("UNCHECKED_CAST")
    private fun serveReady(): Map<String, Any?> {
        // One-time fold of the retired settings overlay into the document, before the
        // first settings wire is built; cheap and idempotent once the overlay is empty.
        migrateSettingsOverlay()
        val state = FlroneBridge.state.value
        val revision = FlroneBridge.catalogRevision
        val payload = readyPayload(state)
        lastDashboard = payload["dashboard"] as? Map<String, Any?>
        lastProfiles = payload["profiles"] as? List<Map<String, Any?>>
        lastGroups = payload["groups"] as? List<Map<String, Any?>>
        sentCatalog = revision to groupsVisible
        // Seed the dashboard-rebuild fingerprint as well, so the first pushState after this answer
        // does not rebuild (and rebuild the settings snapshot for) the dashboard just sent.
        lastDashboardState = FlroneUiPush.dashboardStateKey(state, revision)
        readyServed = true
        return payload
    }

    private fun readyPayload(state: FlroneUiState): Map<String, Any?> = mapOf(
        "version" to BuildConfig.VERSION_NAME,
        // The version CI injects into the core (`-ldflags -X constant.Version`). It used to be a
        // literal placeholder here, so the settings page could not tell which core an APK carried.
        // `ready` is answered on IO, so a cold-start bootstrap still in flight (CORE-07/T7-12)
        // loads the library on this worker rather than the platform thread; `version` needs
        // none of the base paths CoreRuntime.setup installs, so it is not gated (gating would
        // only delay the first UI payload behind a setup it does not use).
        "coreVersion" to runCatching { CoreHost.version() }.getOrNull()?.trim().orEmpty(),
        // The upstream commit the AAR was built from; short enough for a subtitle.
        "coreRef" to BuildConfig.THRONE_CORE_REF.orEmpty(),
        // The build edition (full/lite); the UI hides protocols a lite kernel lacks.
        "flavor" to BuildConfig.THRONE_FLAVOR.orEmpty(),
        "systemAccentColor" to 0xFF6750A4.toInt(),
        "dashboard" to dashboardWire(state),
        "profiles" to profilesWire(state),
        // Counts only: the node rows are the largest thing the bridge carries, and the first
        // screen does not render them. `groups.visible` sends them when the Proxies screen opens.
        "groups" to groupsWire(state, withItems = groupsVisible),
        "settings" to settingsWire(),
        "capabilities" to Capabilities.map(),
        // The WebDAV account is one Dart-owned `webdavAccount` value here; the
        // legacy Room fold and its tombstone were retired with the Room chain.
        "preferences" to uiStore.readPreferences(),
        "lan" to lanWire(),
        "tools" to emptyMap<String, Any?>(),
        "intent" to takeIntent(),
        // A low-RAM device gets a smaller decoded-image budget than the 50 MiB the UI assumes.
        "lowRam" to LowRamDevice.of(app),
        // The badge an AppRestart-level write or reset raised; it clears only when the restart
        // gives the process a fresh [restartPending].
        "applyRequired" to (if (restartPending) "Restart" else null),
    )

    private fun dashboardWire(state: FlroneUiState): Map<String, Any?> {
        val dashboard = state.dashboard
        val status = when {
            dashboard.status.transitioning && dashboard.status.statusText == "Stopping" -> "Stopping"
            dashboard.status.transitioning -> "Starting"
            dashboard.status.running -> "Started"
            else -> "Stopped"
        }
        // FlroneMode.get(), systemProxyAvailable() (serviceMode) and appendHttpProxy are each a
        // SettingsStore point query. pushState builds this on Main up to 1 Hz, so serve all three
        // from one snapshot (a single SELECT *) instead — same values, one query, consistent view.
        // The store's snapshot is thread-scoped, so an IO settings wire cannot observe these rows.
        val store = DataStore.configurationStore
        return store.withSnapshot(store.all()) {
            val selectedProfileId = FlroneBridge.catalog.selectedGroupId.takeIf { it > 0 } ?: -1
            val mode = FlroneMode.get().id
            // S7: stamp the version from the same values this map carries, so a probe answer can
            // never be attributed to a route other than the one beside it. The stamp moves when
            // the selection, the mode, the running session or any group's selected member moves,
            // and whenever a reload/route switch bumped it explicitly.
            val routeVersion = FlroneBridge.noteRoute(
                status = status,
                selectedProfileId = selectedProfileId,
                mode = mode,
                startedAt = dashboard.status.startedAt,
                groups = dashboard.groups,
            )
            // The selected node's last latency, for the status card's delay
            // capsule: the groups wire only ships node items while the Proxies
            // screen holds a lease, so the dashboard carries the one row it
            // paints. A storing test refreshes the catalog and the next push
            // carries the new number; a display-only test (P0-2) writes the
            // state's overlay instead, served here without any catalog reload.
            // The newer of the two wins (FlroneUiPush.selectedLatency): the
            // overlay used to outrank the catalog unconditionally, so one failed
            // display run outlived every later storing test on the Proxy page.
            val selectedGroup = dashboard.groups.firstOrNull { it.id == selectedProfileId.toLong() }
            val selectedNode = selectedGroup?.nodes?.firstOrNull { it.id == selectedGroup.selectedId }
            val display = dashboard.displayLatency?.takeIf { it.first == selectedNode?.id }?.second
            val (selectedDelay, selectedTestedAt) = FlroneUiPush.selectedLatency(
                display,
                selectedNode?.delay,
                selectedNode?.testedAt,
            )
            mapOf(
                "selectedProfileId" to selectedProfileId,
                "selectedProfileName" to (dashboard.profile?.name ?: ""),
                "selectedDelay" to selectedDelay,
                "selectedDelayTestedAt" to selectedTestedAt,
                "selectedTag" to selectedNode?.tag,
                "modes" to dashboard.modes,
                // Read the store instead of the cached copy: the cached mode only changes on a
                // catalog refresh, and between the switch tap and that refresh the dashboard would
                // otherwise emit the previous mode back to Dart and revert the chip highlight.
                "mode" to mode,
                "routeVersion" to routeVersion,
                // Only the VPN service can hand its mixed inbound to apps as the system HTTP proxy.
                "systemProxyAvailable" to systemProxyAvailable(),
                "systemProxy" to DataStore.appendHttpProxy,
                "deprecated" to emptyList<Map<String, Any?>>(),
            ) + if (FlroneKernel.ffiMode) {
                // One producer per field: the FFI driver owns the live fields
                // (status, startedAt, totals, connections, memory, goroutines)
                // while it runs the core. The host has no service-side box to
                // measure them and used to send zeros/stale values, which Dart
                // had to arbitrate against with a flag that flickered during
                // every stop and reload. Omitting them here removes the
                // arbitration from the wire.
                emptyMap<String, Any?>()
            } else {
                mapOf(
                    "status" to status,
                    "startedAt" to dashboard.status.startedAt,
                    "uploadTotal" to dashboard.traffic.uploadTotal,
                    "downloadTotal" to dashboard.traffic.downloadTotal,
                    "connections" to 0,
                    "memory" to FlroneUiPush.dashboardMemory(state),
                    "goroutines" to 0,
                )
            }
        }
    }

    private fun profilesWire(state: FlroneUiState): List<Map<String, Any?>> =
        FlroneProfileWire.profiles(state.profiles)

    /**
     * The groups the UI renders. [withItems] is false until the Proxies screen asks for them; the
     * shaping itself lives in [FlroneGroupsWire] so the contract is unit-tested.
     */
    private fun groupsWire(state: FlroneUiState, withItems: Boolean): List<Map<String, Any?>> =
        FlroneGroupsWire.groups(state.dashboard.groups, withItems)

    /**
     * The settings map, from one authority: [ThroneSettings.read] plus the derived/read-only
     * keys. ADR 0005 phase 2: the UI-only overlay keys ([UI_ONLY_KEYS]) are Dart-owned and
     * layered on top by the UI on every read, so the host does not carry them as authority.
     * The old SharedPreferences overlay under `flrone_ui["settings"]` is retired — it is not
     * read here, so a stale overlay value can never shadow a native setting; unknown keys
     * written through the old channel were folded into the document once at startup
     * ([migrateSettingsOverlay]) and then dropped. This wire is sent on `ready` and on every
     * `settings` event — there is no `settings.get` channel any more.
     */
    private fun settingsWire(): Map<String, Any?> {
        val result = LinkedHashMap<String, Any?>()
        result.putAll(ThroneSettings.read())
        result["fontSize"] = 0
        result["perAppManaged"] = false
        result["perAppManagedList"] = emptyList<String>()
        result["batteryExempt"] = batteryExempt()
        return result
    }

    /**
     * Folds the retired SharedPreferences overlay into the settings document exactly once.
     *
     * Old installs may still carry `flrone_ui["settings"]`: `settings.set`/`settings.patch`
     * used to write a key the schema did not know into that second store. A key that is now
     * part of the schema is promoted into the document — but only when the document does not
     * already store it, so a live value wins over the stale overlay — and keys the schema
     * still does not know were only ever echoed back to Dart, so they are dropped. The overlay
     * is then cleared, which makes the fold idempotent and cheap: an empty overlay (the normal
     * state after the first start) costs one read and nothing else.
     */
    private fun migrateSettingsOverlay() {
        val overlay = uiStore.readMap(FlroneUiStore.SETTINGS_KEY)
        if (overlay.isEmpty()) return
        val known = LinkedHashMap<String, Any?>()
        for ((key, value) in overlay) {
            if (ThroneSettings.has(key)) known[key] = value
        }
        ThroneSettings.foldOverlay(known)
        uiStore.writeMapSync(FlroneUiStore.SETTINGS_KEY, emptyMap())
    }

    /**
     * Applies [values] to the one settings document as ONE transaction and returns the heaviest
     * follow-up action. Unknown keys never reach a second store: the callers reject them, and
     * anything that still slips through is dropped by [ThroneSettings.setAll].
     *
     * A key that only applies on a process restart is remembered in [restartPending] so `ready`
     * can tell the UI to show the badge; a typed DNS server joins its suggestion list
     * (RouteProfileActivity's save does the same).
     */
    private fun applySettings(values: Map<String, Any?>): Apply {
        val apply = ThroneSettings.setAll(values) ?: Apply.None
        if (apply == Apply.AppRestart) restartPending = true
        values.forEach { (key, value) ->
            when (key) {
                "remoteDns" -> (value as? String)?.let(DnsServerHistory::rememberRemote)
                "directDns" -> (value as? String)?.let(DnsServerHistory::rememberDirect)
            }
        }
        return apply
    }

    /**
     * One settings write plus the single read that answers both the caller and every other
     * listener: the map is computed once and both emitted and returned (previously
     * `applySettings` emitted one read and each caller read again, i.e. two full 158-key
     * passes per save). [SettingsAnswer.apply] is the same decision the write made, so the
     * caller acts on it instead of recomputing it from the keys.
     */
    private fun applyAndAnswerSettings(values: Map<String, Any?>): SettingsAnswer {
        val apply = applySettings(values)
        return SettingsAnswer(apply, publishSettings())
    }

    private data class SettingsAnswer(val apply: Apply, val wire: Map<String, Any?>)

    /**
     * A restore's `settings.restore` is a whole-document replacement. `data.applyBackupUi`
     * pushes the same event for a full-scope restore, but a profiles/routes/settings-scope
     * restore does not call it — without this push the UI kept the pre-restore settings until
     * a restart. Delegates to [restoreAndPublishSettings] so the ordering is JVM-testable.
     */
    private fun restoreSettingsAndPublish(args: Map<String, Any?>): Map<String, Any?> =
        restoreAndPublishSettings(
            restore = { FlroneRoomSnapshot.restoreSettings(args) },
            wire = { settingsWire() },
            publish = { wire -> emit("settings", wire, EventPump.Lane.STATE) },
        )

    private fun publishSettings(): Map<String, Any?> {
        val wire = settingsWire()
        // State lane: the settings document is a whole snapshot, and a listener that misses
        // it keeps rendering the pre-write values with no correction on the way.
        emit("settings", wire, EventPump.Lane.STATE)
        return wire
    }
}
