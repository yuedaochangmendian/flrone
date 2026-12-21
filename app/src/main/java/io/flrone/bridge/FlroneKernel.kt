// The Dart-driven kernel's slim Kotlin surface (zero AIDL, zero cross-process).
//
// The kernel lives in the service Flutter engine and is owned exclusively by Dart
// over dart:ffi. Kotlin here only performs Android-side duties (VPN fd, Wi-Fi/SSID,
// config.prepare's side effects, reload/stop signals into the service engine). It
// holds no FFI handle and has no gobind fallback: every kernel call goes through
// the service engine, and config generation itself is Go's `configBuild` action.
package io.flrone.bridge

import io.nekohasekai.sagernet.database.DataStore

object FlroneKernel {

    /** True once Dart's service engine announced a real FFI attach (`driver.ready`). */
    @Volatile
    var ffiMode: Boolean = false

    /**
     * Which engine claimed [ffiMode]. Boolean has no identity, so a closing old
     * engine must not clear a newer engine's claim (KB-05). Written only through
     * [setFfiMode] / [releaseEngineHooks].
     */
    @Volatile
    var ffiModeOwner: Any? = null

    private val ffiLock = Any()

    /** Claims or drops the FFI fact for one engine; a `false` answer drops it unconditionally. */
    fun setFfiMode(ready: Boolean, owner: Any?) = synchronized(ffiLock) {
        ffiMode = ready
        ffiModeOwner = if (ready) owner else null
    }

    /**
     * The same, but a `false` only drops THIS engine's claim.
     *
     * A late `driver.ready(ready=false)` from an engine that has already been
     * replaced used to clear the NEW engine's claim: [setFfiMode] ignores
     * [owner] when [ready] is false, so after a fast engine swap `ffiMode`
     * flipped false and the rates/tick/host paths behaved as if no driver were
     * attached until the new engine sent `ready` again. [releaseEngineHooks] is
     * identity-guarded for exactly this reason (KB-05); the claim must be too.
     */
    fun setFfiModeForOwner(ready: Boolean, owner: Any?) = synchronized(ffiLock) {
        if (ready) {
            ffiMode = true
            ffiModeOwner = owner
        } else if (ffiModeOwner === owner) {
            ffiMode = false
            ffiModeOwner = null
        }
    }

    /**
     * Drops only this engine's hooks and FFI claim. An identity check matters
     * during a fast engine swap: the new bridge may already have rebound a
     * callback, and clearing it here would leave the live engine with no Wi-Fi
     * or reload channel (KB-05).
     */
    fun releaseEngineHooks(
        owner: Any,
        wifi: () -> Unit,
        reload: () -> Unit,
        stop: (Long) -> Unit,
        start: () -> Unit = {},
    ) {
        if (onWifiChanged === wifi) onWifiChanged = null
        if (onReloadWanted === reload) onReloadWanted = null
        if (onStopWanted === stop) onStopWanted = null
        if (onStartWanted === start) onStartWanted = null
        synchronized(ffiLock) {
            if (ffiModeOwner === owner) {
                ffiModeOwner = null
                ffiMode = false
            }
        }
    }

    /**
     * How a non-Dart reload (widget, tile, notification) reaches Dart in ffiMode:
     * the bridge plugs an emitter here so BaseService.reload can ask the FFI
     * driver to rebuild the core without bouncing the service.
     */
    @Volatile
    var onReloadWanted: (() -> Unit)? = null

    /**
     * t13/T7-06: how an *automatic* start that cannot build its own config reaches the UI engine.
     *
     * The case is a tile/boot/always-on start that arrives while a UI engine is attached: that
     * engine owns the selection document, so `NativeConfigBuild` refuses to write it and the only
     * owner that can produce this config is Dart. [onReloadWanted] is not enough — `reloadService`
     * stands down when no core is running, which is exactly the state a hand-off starts from.
     *
     * The bridge plugs this emitter in (`kernel.bindUiKernel`), so the service can ask the UI to
     * run its own start (`KernelService.startService`: build the config, start the native core,
     * report `state.markRunning`). Null means no UI engine has bound it: nothing to wait for.
     */
    @Volatile
    var onStartWanted: (() -> Unit)? = null

    /**
     * How an SSID/BSSID change reaches Dart in ffiMode. The monitor has to live on the Android
     * side (it owns the ConnectivityManager callback), but the core that must re-read the state
     * is Dart's, so the change is announced rather than applied here.
     */
    @Volatile
    var onWifiChanged: (() -> Unit)? = null

    /**
     * How a non-Dart stop (widget/tile/notification) reaches the UI engine's
     * Dart kernel: the UI bridge registers this callback and it asks the kernel
     * to close the core it adopted. With no UI engine the service stops natively
     * instead; the host never owns an FFI handle.
     */
    @Volatile
    var onStopWanted: ((Long) -> Unit)? = null

    /**
     * Runs the Android-side pre-start duties (config.prepare): random port,
     * dashboard port fallback, secret repair, dashboard install, empty rule-set
     * placeholder and the deferred-start consent. The Go `configBuild` action
     * then reads the documents this prepared; no config is generated here.
     */
    suspend fun prepareStart(): Map<String, Any?> = ConfigPrepare.prepare()

    /**
     * The running-config fact the service used to write right after `proxy.init()`
     * (`runningProfiles`). It is not decoration: `ProfileManager.runningUses` reads it to refuse
     * deleting a node a running chain still uses. Dart owns the core now, so it reports the fact
     * here once the start actually succeeded — writing it in [prepareStart] would leave
     * stale values behind whenever the core refuses to come up. There is one global rule table,
     * so no routing identity is tracked at runtime.
     */
    fun markRunning(involvedProfileIds: List<Long>) {
        DataStore.runningProfiles = involvedProfileIds.map { it.toString() }
        // W3a: a started core is the headless-cleanup schedule's other half. The
        // report can arrive with the UI up (the common path) — setUiVisible's
        // default keeps that from scheduling anything.
        HeadlessMemoryRuntime.setCoreRunning(true)
    }

    /** The stop half of [markRunning]: nothing is running, so nothing may look like it is. */
    fun clearRunning() {
        DataStore.runningProfiles = emptyList()
        // Nothing runs any more: drop any pending 30 s / 180 s step.
        HeadlessMemoryRuntime.setCoreRunning(false)
    }

    /** The mode switch's persist half; Dart reloads the core itself (FFI). */
    fun setMode(mode: String) {
        FlroneMode.set(FlroneMode.Mode.of(mode))
        // Writing the store is not enough: FlroneBridge caches the mode in its UI state
        // and re-publishes that cache every second. Without this refresh the pump kept
        // pushing the *old* mode, so it stomped the value Dart had just pushed and the
        // mode chips kept highlighting the previous choice until some unrelated catalog
        // change happened to rebuild the state. FlroneCommands.setMode does the same.
        FlroneBridge.scheduleRefresh(immediate = true)
    }
}
