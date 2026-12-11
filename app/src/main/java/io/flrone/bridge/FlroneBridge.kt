package io.flrone.bridge

import android.content.Context
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.aidl.TrafficData
import io.nekohasekai.sagernet.bg.BaseService
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.ProfileManager
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.ProxyGroup
import io.nekohasekai.sagernet.ktx.Logs
import moe.matsuri.nb4a.utils.CoreLog
import io.flrone.model.FlroneStatus
import io.flrone.model.FlroneUiState
import io.flrone.model.DashboardState
import io.flrone.model.MemoryInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File

/**
 * The bridge between Throne's backend and the ported B-box UI.
 *
 * Throne spreads its state over three places: the preference store (`selectedProxy`, the service state mirror), the
 * profile and group repositories, and the routing profile. The old UI read each of them where it needed them, from a
 * fragment that also owned the service connection. This object replaces that: service state changes arrive in process
 * from [BaseService] (see [onServiceState]), the rest are mirrored into a single immutable [FlroneUiState], and the UI is
 * handed a snapshot to render.
 *
 * Writes go the other way through [FlroneCommands], which keeps the UI free of `SagerNet` and database calls.
 */
object FlroneBridge : GroupRepo.Listener, ProfileManager.Listener {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /**
     * Same-process service state notifications. Service + UI share one process, so
     * [BaseService.Data.changeState] and [BaseService.Interface.switchProfile] call this straight
     * into the bridge — there is no AIDL/SagerConnection path. This is FlroneBridge's own
     * state-publishing listener: the state itself is read from [DataStore].
     */
    fun onServiceState(state: BaseService.State, msg: String?) {
        // DataStore mirrors the state synchronously (changeState already wrote it); scope is
        // Main.immediate, so launching here keeps a main-thread callback contract whether
        // changeState came from main or a receiver.
        DataStore.serviceState = state
        scope.launch {
            // The service state is the other half of a restart loop: the core closing on its own and
            // the service bouncing are indistinguishable from the outside. One line per transition,
            // in the same file the log screen tails, makes the sequence readable after the fact.
            // The write is file I/O (and may rotate): never on the main thread — the start/stop
            // window is exactly where it used to cost frames.
            scope.launch(Dispatchers.IO) {
                runCatching { CoreLog.write("[service] state -> $state${if (msg.isNullOrEmpty()) "" else " ($msg)"}") }
            }
            when (state) {
                BaseService.State.Connected -> {
                    if (connectedAt == null) connectedAt = System.currentTimeMillis()
                    // Warm the exit cache before the card is opened: a bounded IO
                    // coroutine whose failures stay silent (no card error).
                    FlroneEgress.prewarm(direct = false)
                }
                // A start invalidates the exit the previous session reported; a stop makes the direct answer stale.
                // The display latency belongs to the session/route that measured it: any transition drops it.
                BaseService.State.Connecting, BaseService.State.Stopping -> {
                    FlroneEgress.invalidate()
                    clearDisplayLatency()
                }
                BaseService.State.Stopped, BaseService.State.Idle -> {
                    connectedAt = null
                    FlroneEgress.invalidate()
                    clearDisplayLatency()
                }
                else -> Unit
            }
            scheduleRefresh(immediate = true)
        }
    }

    /**
     * The selected profile changed in the service; mirror it into the shared preference store.
     *
     * The mirror has one writer ([SelectionMirror]); the authority is the selection document.
     * Both keys land in one settings-document write, so a switch does not fsync `settings.json`
     * twice more (KB-07/T7-07).
     */
    fun onSelectedProfile(profileId: Long) {
        SelectionMirror.write(profileId)
        scheduleRefresh()
    }

    private val _state = MutableStateFlow(FlroneUiState())
    val state: StateFlow<FlroneUiState> = _state.asStateFlow()

    /** The catalog as last read; the Flutter host needs the selected group, which the UI state does not carry. */
    @Volatile
    var catalog: FlroneCatalog.Catalog = FlroneCatalog.Catalog()
        private set

    /**
     * Moves every time the catalog is re-read. The bridge rebuilds the profile and node rows only
     * when this moves, instead of on every one-second rates sample.
     */
    @Volatile
    var catalogRevision: Long = 0L
        private set

    // ------------------------------------------------------------------------------------------------ display latency

    /**
     * The status card's show-only measurement (P0-2), held in the UI state so the ordinary
     * state collector pushes it: profile id -> (latency code, wall-clock ms). Written by
     * [noteDisplayLatency] from a display test session, read by the dashboard wire for the
     * selected node. Deliberately not persisted and not part of the catalog: it describes the
     * running session only, and a stop or a route move drops it.
     */
    private fun DashboardState.withDisplayLatency(value: Pair<Long, Pair<Int, Long>>?): DashboardState =
        if (displayLatency == value) this else copy(displayLatency = value)

    /**
     * Records a display-only latency for [profileId]. No catalog reload and no document write:
     * this is the whole point of the display channel — the number reaches the card in one
     * state push instead of after the cross-engine write + full reparse. A zero code (never
     * measured / aborted) is ignored: it must not blank a real stored number.
     */
    fun noteDisplayLatency(profileId: Long, latency: Int) {
        if (profileId <= 0L || latency == 0) return
        val entry = profileId to (latency to System.currentTimeMillis())
        _state.update { it.copy(dashboard = it.dashboard.withDisplayLatency(entry)) }
    }

    /** Drops the display overlay: the route/session it was measured on is gone. */
    private fun clearDisplayLatency() {
        _state.update { it.copy(dashboard = it.dashboard.withDisplayLatency(null)) }
    }

    // ------------------------------------------------------------------------------------------------ route provenance

    /** The current route version (see [RouteProvenance]); read by an egress answer at completion. */
    fun routeVersion(): Long = RouteProvenance.version

    /**
     * An event the caller knows moved the route (a config reload, a route-profile switch).
     * [noteRoute] would catch most of these on the next snapshot; an explicit bump also
     * covers a move whose inputs look identical in the snapshot (a reload that rebuilds the
     * same selection can still change the exit).
     */
    fun routeMoved(): Long {
        val version = RouteProvenance.bump()
        // The cached exit identity was measured on the old route; it must not be served under
        // the new one (the card also discards it by version, but a fresh card starts at the new
        // version and would otherwise accept the old cache).
        FlroneEgress.invalidate()
        clearDisplayLatency()
        FlroneEgress.prewarm(direct = !DataStore.serviceState.connected)
        return version
    }

    /**
     * Stamps the route version for a wire built from exactly these values, and returns the
     * stamp. Feed the values the wire itself carries, so a version can never describe a
     * different route than the map beside it: the selected profile, the outbound mode, the
     * running session and every group's selected member all move where traffic exits.
     */
    fun noteRoute(
        status: String,
        selectedProfileId: Long,
        mode: String,
        startedAt: Long?,
        groups: List<io.flrone.model.ProxyGroup>,
    ): Long {
        val observation = RouteProvenance.observeMoved(
            RouteProvenance.signature(
                status = status,
                selectedProfileId = selectedProfileId,
                mode = mode,
                startedAt = startedAt,
                selections = groups.map { "${it.tag}:${it.selected}" },
            ),
        )
        if (observation.moved) {
            FlroneEgress.invalidate()
            clearDisplayLatency()
            FlroneEgress.prewarm(direct = !DataStore.serviceState.connected)
        }
        return observation.version
    }

    private var ticker: Job? = null
    private val refreshDebouncer = RefreshDebouncer(scope = scope, onRefresh = { refreshNow() })

    /**
     * Wakes the runtime loop out of its cadence wait. Only a hidden→visible resume sends here:
     * the resumed UI must draw one fresh frame before the next heartbeat, not a snapshot from
     * before the app was backgrounded.
     */
    private val tickerWake = Channel<Unit>(Channel.CONFLATED)

    /**
     * Visibility and cadence of the runtime publisher. The process starts headless (a tile,
     * boot or always-on start has no window); `SagerNet`'s activity callbacks report the first
     * resume. See [BackgroundCadence] for the intervals.
     */
    private val cadence = RuntimeCadence(initialVisible = false)

    /** `ActivityManager.isLowRamDevice`, read once at install; steps the cadence down one notch. */
    @Volatile
    private var lowRam = false

    /** When the running service reached [BaseService.State.Connected], for the dashboard's run time. */
    private var connectedAt: Long? = null

    @Volatile
    private var installed = false

    fun install(context: Context) {
        if (installed) return
        installed = true
        lowRam = LowRamDevice.of(context)
        // ADR 0005 final stage: the first catalog refresh below reads the
        // Dart-owned profiles document, and this is the earliest point in the
        // process where that directory is knowable. Waiting for Dart's
        // `data.path`/`data.documents` calls left a window: a refresh that won
        // the race read no document, cached an empty catalog, and — because the
        // later handlers only set the directory — nothing re-read it, so the
        // profiles screen stayed empty until an unrelated profile write. The
        // handlers set the same path again; the setter drops the parse cache,
        // so the redundant assignment is harmless.
        DartProfileStore.directory = File(context.filesDir, "documents")
        GroupRepo.addListener(this)
        ProfileManager.addListener(this)
        // Service + UI are one process: state changes reach onServiceState directly from
        // BaseService, and the current state/profile are read from DataStore. No binder needed.
        DataStore.baseService?.let { service ->
            onServiceState(service.data.state, null)
        }
        ticker = scope.launch {
            while (isActive) {
                // SupervisorJob does not restart a dead child, so one throw here froze the
                // speed/memory/uptime readout for the rest of the process with no log line
                // (publishRuntime reads Runtime and rebuilds MemoryInfo). Keep the beat going.
                try {
                    publishRuntime()
                } catch (e: Throwable) {
                    Logs.w(e)
                }
                // Hidden windows and low-RAM devices get a slower heartbeat (see BackgroundCadence);
                // a hidden -> visible resume wakes this wait so the first visible frame is immediate.
                val wait = cadence.intervalMs(lowRam)
                if (wait > 0L) {
                    withTimeoutOrNull(wait) { tickerWake.receive() }
                }
            }
        }
        scheduleRefresh(immediate = true)
    }

    /**
     * Reports whether a window is drawing, from `SagerNet`'s process-wide activity lifecycle
     * callbacks (the same fact the headless memory cleanup uses). The runtime publisher samples
     * at [BackgroundCadence.RUNTIME_VISIBLE_MS] while true and at the hidden heartbeat
     * otherwise; a hidden -> visible transition wakes the loop for an immediate frame.
     *
     * State and connection changes do not come through here: they publish through
     * [onServiceState] / [scheduleRefresh] and are immediate in either visibility.
     */
    fun setUiVisible(visible: Boolean) {
        val resumed = cadence.onVisibilityChanged(visible)
        // Before install there is no loop to wake; install publishes its first frame anyway.
        if (resumed && installed) {
            tickerWake.trySend(Unit)
            // The first card open after a resume should read a warm cache.
            FlroneEgress.prewarm(direct = !DataStore.serviceState.connected)
        }
    }

    fun shutdown() {
        if (!installed) return
        installed = false
        GroupRepo.removeListener(this)
        ProfileManager.removeListener(this)
        ticker?.cancel()
        ticker = null
        refreshDebouncer.cancel()
        FlroneEgress.cancelPrewarm()
        // The shared probe client's dispatcher/pool is owned here, not by the probe sessions;
        // releasing it on host shutdown is the only place it is torn down.
        FlroneEgress.shutdown()
    }

    // ------------------------------------------------------------------------------------------------ repository callbacks

    override suspend fun groupAdd(group: ProxyGroup) = scheduleRefresh()

    override suspend fun groupUpdated(group: ProxyGroup) = scheduleRefresh()

    override suspend fun groupUpdated(groupId: Long) = scheduleRefresh()

    override suspend fun groupRemoved(groupId: Long) = scheduleRefresh()

    override suspend fun groupsReordered() = scheduleRefresh()

    override suspend fun onAdd(profile: ProxyEntity) = scheduleRefresh()

    override suspend fun onUpdated(data: List<TrafficData>) = Unit

    override suspend fun onUpdated(profile: ProxyEntity, noTraffic: Boolean) = scheduleRefresh()

    override suspend fun onRemoved(groupId: Long, profileId: Long) = scheduleRefresh()

    // ------------------------------------------------------------------------------------------------ state assembly

    /** Debounces bursts of change notifications into one catalog read. The debouncer owns the
     *  in-flight/pending flags under a single lock, so concurrent notifications can neither start
     *  two readers nor be dropped in the gap between the drain loop and coroutine completion. */
    fun scheduleRefresh(immediate: Boolean = false) = refreshDebouncer.schedule(immediate)

    private suspend fun refreshNow() {
        // ADR 0005 final stage: Dart is the sole writer of profiles/groups and
        // the document is the read authority. There is no Room -> document
        // publish here any more — every write handler updates the document
        // directly, so a refresh only reloads the catalog from DartProfileStore.
        val loaded = withContext(Dispatchers.IO) {
            runCatching { FlroneCatalog.load() }.getOrElse {
                Logs.w(it)
                FlroneCatalog.Catalog()
            }
        }
        catalog = loaded
        catalogRevision++
        _state.update { current ->
            current.copy(
                profiles = loaded.profiles,
                totalNodes = loaded.totalNodes,
                dashboard = current.dashboard.copy(
                    groups = loaded.groups,
                    profile = loaded.current,
                    modes = FlroneMode.modes,
                    mode = FlroneMode.get().id,
                ),
            )
        }
        publishRuntime()
    }

    /**
     * Recomputes the cheap parts of the heartbeat: status, run time and memory.
     *
     * Traffic is deliberately carried over: the FFI driver's status feed (`state.stats`) is the
     * only live traffic source and feeds the notification and widget directly; the host-side
     * meter that used to mirror it here had no producer in FFI mode, so republishing its zeroes
     * would only overwrite what the driver owns.
     */
    private fun publishRuntime() {
        val state = DataStore.serviceState
        val runtime = Runtime.getRuntime()
        val used = runtime.totalMemory() - runtime.freeMemory()
        val startedAt = connectedAt
        _state.update { current ->
            current.copy(
                dashboard = current.dashboard.copy(
                    status = FlroneStatus(
                        running = state.connected,
                        transitioning = state == BaseService.State.Connecting || state == BaseService.State.Stopping,
                        statusText = when (state) {
                            BaseService.State.Connected -> "Running"
                            BaseService.State.Connecting -> "Connecting"
                            BaseService.State.Stopping -> "Stopping"
                            else -> "Not running"
                        },
                        startedAt = startedAt,
                        remote = false,
                    ),
                    memory = MemoryInfo(inUse = used, total = runtime.maxMemory()),
                ),
            )
        }
    }
}
