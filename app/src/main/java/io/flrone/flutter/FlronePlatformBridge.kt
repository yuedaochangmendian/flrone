package io.flrone.flutter

import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.fragment.app.FragmentActivity
import androidx.lifecycle.lifecycleScope
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.core.CoreHost
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.SagerNet
import android.os.Build
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.utils.CrashStore
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ktx.streamUri
import io.nekohasekai.sagernet.ktx.triggerFullRestart
import io.flrone.bridge.AppliedConfigStore
import io.flrone.bridge.BulkWire
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneCommands
import io.flrone.bridge.LowRamDevice
import io.flrone.bridge.FlroneGroupsWire
import io.flrone.bridge.FlroneKernel
import io.flrone.bridge.FlroneLogcat
import io.flrone.bridge.FlroneLogs
import io.flrone.bridge.FlroneMemory
import io.flrone.bridge.FlroneMode
import io.flrone.bridge.FlroneProfileWire
import io.flrone.bridge.FlroneProfileDuty
import io.flrone.bridge.FlroneTestSessions
import io.flrone.bridge.FlroneUiPush
import io.flrone.bridge.DartProfileStore
import io.nekohasekai.sagernet.bg.CoreForeground
import io.nekohasekai.sagernet.bg.KernelRunningState
import io.flrone.bridge.DartProfileWriter
import io.flrone.bridge.Capabilities
import io.flrone.bridge.Apply
import io.flrone.bridge.EventPump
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
    internal val activity: FragmentActivity,
    private val messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler, Closeable {

    private val channel = MethodChannel(messenger, "io.flrone/box")
    private val events = EventChannel(messenger, "io.flrone/events")

    internal val scope = activity.lifecycleScope

    /**
     * Single-threaded worker for building log payloads. FlroneLogs/Logcat can emit up to 1500
     * entries per batch; mapping those to wire maps on Main stalled frames. One worker keeps
     * the (reset/firstId-ordered) sequence of emitted batches intact while running off Main.
     */
    internal val logWireDispatcher = Dispatchers.Default.limitedParallelism(1)

    /**
     * One worker for the `StandardMessageCodec` encoding of bulk feeds. The
     * producers (node rows, log clears) run on Main, so the codec work is
     * enqueued here instead; a single thread keeps the bulk lane's arrival
     * order stable when several producers fire in one frame (KB-03).
     */
    internal val bulkWireDispatcher = io.flrone.bridge.BridgeThreads.bulkWire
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
    internal val uiStore = FlroneUiStore(activity)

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
    internal var uiVisible = true

    /** The memory panel and the log screen each hold one subscription while they are open. */
    internal var memoryJob: Job? = null

    /** Detaches the trim listener `attach` installs; null while the bridge is closed. */
    private var stopTrimObserver: (() -> Unit)? = null

    /** The batch test panel's state feed, polled only while the panel shows it. */
    internal var testSessionJob: Job? = null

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
    internal var lastTestSession: Map<String, Any?>? = null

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
    internal var lanBusy = false

    /** Set when a write only takes effect on a process restart, cleared once the UI was told. */
    @Volatile
    internal var restartPending = false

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
    internal fun emit(type: String, value: Any?, lane: EventPump.Lane = EventPump.Lane.PRIORITY) {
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
    internal fun emitBulk(type: String, value: Any?) {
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
    internal fun MethodChannel.Result.respond(block: suspend () -> Any?) {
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
    internal fun MethodChannel.Result.respondIo(block: suspend () -> Any?) {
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
                "files.open" -> handleFilesOpen(call, result)
                // SAF file picker (platform UI): the dialog is the platform's, and
                // the picked text is decoded by the same importer behind
                // `profiles.platform/decodeIntent`.
                "files.pickProfile" -> handleFilesPickProfile(call, result)
                "notifications.state" -> result.respond { notificationPermissionState() }
                "notifications.openSettings" -> result.respond { openNotificationSettings(activity); true }
                // Preferences are one JSON document under one key: every write re-serialises the
                // whole map and rewrites the file, so this is disk IO like ready.
                "preferences.set" -> handlePreferencesSet(call, result)
                // ADR 0005 phase 2: settings.get is gone. The one settings view (the document
                // plus the derived keys) is delivered on `ready` and on every `settings` event,
                // and Dart layers its own UI-only preferences over it on each read instead of
                // caching a whole map. The host has ONE authority: a UI-only key must never
                // reach this channel (Dart splits it out first), and a key the schema does not
                // know is rejected rather than written into a second store. Every write method
                // is one document transaction (see FlroneBridgeSettingsHandlers.kt).
                "settings.set" -> handleSettingsSet(call, result)
                "settings.patch" -> handleSettingsPatch(call, result)
                "settings.reset" -> handleSettingsReset(call, result)
                // The DNS server fields offer presets plus the servers typed before (DnsServerHistory::Fill).
                "dns.suggestions" -> handleDnsSuggestions(call, result)
                // The bundled routing-table presets: the asset holds native kernel rules
                // only; saveRouteProfile derives the providers.
                "route.presets" -> handleRoutePresets(call, result)
                // W1: the document owner's host fact — the documents directory plus the
                // localized default group name (the write path must fail loudly when unmounted).
                "document.path" -> handleDocumentPath(call, result)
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
                // The scan screen asks for the camera before the host's scan activity opens:
                // a refusal comes back as false rather than an activity that closes with no reason.
                "permissions.camera" -> handlePermissionsCamera(call, result)
                "scan.qr" -> handleScanQr(call, result)
                "url.open" -> handleUrlOpen(call, result)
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
                "logs.clear" -> handleLogsClear(call, result)
                // The system logcat tab and the durable crash records.
                "crashes.list" -> handleCrashesList(call, result)
                "crashes.read" -> handleCrashesRead(call, result)
                // The diagnostics bundle's host-side facts — values only.
                "diagnostics.facts" -> handleDiagnosticsFacts(call, result)
                "logs.logcat.visible" -> handleLogcatVisible(call, result)
                "logs.logcat.clear" -> handleLogcatClear(call, result)
                "dashboard.memory.visible" -> handleDashboardMemoryVisible(call, result)
                "dashboard.releaseMemory" -> handleDashboardReleaseMemory(call, result)

                // --- the subscription runtime's host seams (W1: the queue moved
                // to the UI engine with the document owner). These arms call
                // SubscriptionHostFetch, FlroneProfileDuty's revision guards and
                // CoreForeground — the same Kotlin objects the old service bridge
                // used.
                "subscription.fetch" -> result.respond {
                    val arguments = (call.arguments as? Map<*, *>) ?: emptyMap<Any?, Any?>()
                    withContext(Dispatchers.IO) { SubscriptionHostFetch.fetch(arguments) }
                }
                "revision.ticket" -> handleRevisionTicket(call, result)
                "revision.holds" -> handleRevisionHolds(call, result)
                "subscription.foreground" -> handleSubscriptionForeground(call, result)

                // The subscription queue COMMANDS do not cross the box
                // channel: Kotlin's SubscriptionRouter delivers them on
                // io.flrone/ui_subscriptions (ui_engine.dart hosts the Dart
                // queue handler), and UI-originated refreshes call the local
                // runtime directly. No arm here on purpose.

                // --- the status card's exit-IP probe
                "dashboard.egress" -> handleDashboardEgress(call, result)
                // --- LAN access to the running proxy
                "dashboard.lan.refresh" -> handleDashboardLanRefresh(call, result)
                "dashboard.lan.set" -> handleDashboardLanSet(call, result)
                // --- per-app access control
                "apps.list" -> handleAppsList(call, result)
                "apps.icon" -> handleAppsIcon(call, result)
                "apps.process" -> handleAppsProcess(call, result)
                "apps.china" -> handleAppsChina(call, result)

                // --- backup, restore and WebDAV -----------------------------------------------------
                // ADR 0005 phase 4: `backup.create` / `backup.restore` are gone. The Room snapshot and
                // THRN byte codec now live in Dart (`services/backup_write.dart` + `backup_store.dart`);
                // the host contributes only two facts Dart cannot derive (the UI documents and this
                // device's name/id) through the retained data-plane handlers below. `backup.open` —
                // the SAF picker's read-only decode — stays native; it returns the staged envelope
                // the confirmation dialog reads directly.
                "backup.open" -> handleBackupOpen(call, result)
                // D-09: the UI documents a full-scope restore brings back commit
                // synchronously — "Restore complete" must mean on disk.
                "data.applyBackupUi" -> handleApplyBackupUi(call, result)
                // --- documents and the share sheet
                "document.save" -> handleDocumentSave(call, result)
                "text.redact" -> handleTextRedact(call, result)
                "share.text" -> handleShareText(call, result)
                "config.check" -> handleConfigCheck(call, result)
                // --- the FFI path's slim surface: facts Dart cannot derive
                "data.path" -> handleDataPath(call, result)
                "data.profilesView" -> handleDataProfilesView(call, result)
                // ADR 0006 stage C2c2a: the backup container's SQL transport and the
                // settings/markers snapshot/restore documents.
                "backup.container" -> handleBackupContainer(call, result)
                "settings.snapshot" -> handleSettingsSnapshot(call, result)
                "markers.snapshot" -> handleMarkersSnapshot(call, result)
                "settings.restore" -> handleSettingsRestore(call, result)
                "markers.restore" -> handleMarkersRestore(call, result)
                "settings.documents.snapshot" -> handleSettingsDocumentsSnapshot(call, result)
                "settings.documents.restore" -> handleSettingsDocumentsRestore(call, result)
                // Attaching the documents directory: establish the read-only views of the
                // Go/Dart-owned documents and publish host facts (batteryExempt).
                "data.documents" -> handleDataDocuments(call, result)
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
                "updates.check" -> handleUpdatesCheck(call, result)
                // The Dart updater's install step: the UI has downloaded and checksum-verified
                // the APK into the update directory; this re-derives the offer and hands the
                // file to the PackageInstaller session.
                "updates.install" -> handleUpdatesInstall(call, result)
                "battery.open" -> handleBatteryOpen(call, result)
                // The General page's "Background restrictions" row: the vendor's own
                // autostart screen, else the app details page.
                "system.autostart" -> handleSystemAutostart(call, result)
                "systemProxy.set" -> handleSystemProxySet(call, result)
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
}
