package io.flrone.bridge

import io.flrone.model.FlroneUiState

/**
 * The JVM-testable half of [io.flrone.flutter.FlronePlatformBridge.pushState]'s 1 Hz split (P1-1).
 *
 * The bridge builds the whole dashboard wire on a push — a settings point-query snapshot plus a
 * structural compare of the resulting map — and used to do it on the 1 s `rates` tick *and* on the
 * state collector, i.e. twice a second, even when only the rates had moved. [dashboardStateKey] is
 * the cheap fingerprint of the fields whose change actually has to rebuild that wire; the rates
 * (`upload`/`download`) are deliberately absent because the dedicated `rates` event already carries
 * them every second.
 *
 * Memory stays *in* the key: it is a dashboard field (`memory`), so when the runtime heartbeat moves
 * it the key changes and the next push rebuilds the dashboard and carries the new value. That is how
 * memory still updates after leaving its old home in the `rates` map (the memory panel keeps its own
 * 2 s `memory` event too). Totals ride the dashboard, not the rates event, so they are in the key as
 * well: a producer that moves a total must rebuild the dashboard instead of dropping the change.
 *
 * Pure JVM (no Android, no box): the split is pinned by unit tests without an emulator, the same way
 * [UiWireKey] / `shouldPushUiWire` are, and [stateKey]/[trafficKey] are the single source of truth
 * the bridge's `wireKey()` delegates to so the two cannot drift.
 */
object FlroneUiPush {

    /**
     * The state half of the wire key: everything a screen cannot reconstruct from a later traffic
     * sample. Memory is part of it on purpose (see the file comment).
     */
    fun stateKey(state: FlroneUiState, catalogRevision: Long): String {
        val dashboard = state.dashboard
        return buildString {
            append(dashboard.status.running).append('|')
            append(dashboard.status.transitioning).append('|')
            append(dashboard.status.startedAt).append('|')
            append(dashboard.profile?.id).append('|')
            append(dashboard.memory?.inUse).append('|')
            append(dashboard.mode).append('|')
            // The display latency is a dashboard field (P0-2): a new measurement must move
            // the key so the collector pushes and the wire rebuilds, exactly like memory.
            append(dashboard.displayLatency).append('|')
            append(catalogRevision)
        }
    }

    /** The traffic half of the wire key: the counters and rates the next sample replaces anyway. */
    fun trafficKey(state: FlroneUiState): String {
        val traffic = state.dashboard.traffic
        return buildString {
            append(traffic.uploadTotal).append('|')
            append(traffic.downloadTotal).append('|')
            append(traffic.uploadRate).append('|')
            append(traffic.downloadRate)
        }
    }

    /**
     * The dashboard rebuild fingerprint: the state half plus the totals the dashboard also carries.
     * A push may skip rebuilding the dashboard exactly when this key is unchanged since the last
     * build — nothing the dashboard would send has moved.
     */
    fun dashboardStateKey(state: FlroneUiState, catalogRevision: Long): String {
        val traffic = state.dashboard.traffic
        return buildString {
            append(stateKey(state, catalogRevision)).append('|')
            append(traffic.uploadTotal).append('|')
            append(traffic.downloadTotal)
        }
    }

    /**
     * Whether this push must (re)build the dashboard wire. The first push has no baseline, and any
     * move of [dashboardStateKey] rebuilds; an unchanged key means the previous dashboard is still
     * an accurate snapshot, so a forced `sampleRate` tick only sends the rates.
     */
    fun shouldBuildDashboard(
        previousKey: String?,
        nextKey: String,
        stateChanged: Boolean = false,
    ): Boolean = stateChanged || previousKey == null || previousKey != nextKey

    /**
     * Which measurement the dashboard wire serves for the selected node: the newer one wins.
     *
     * [display] is the status card's show-only overlay — (latency code, wall-clock ms) — and the
     * stored pair is the catalog's (delay, testedAt). The overlay alone used to outrank the
     * catalog unconditionally, so one failed display run (a cold-starting exit painting -1)
     * outlived every later storing test the Proxy page ran and the card stayed "Unreachable"
     * until a stop or route move (the pre.57 regression). Both timestamps are epoch ms
     * (`ProxyEntity.latencyAt * 1000` feeds [io.flrone.model.ProxyNode.testedAt]), so a storing
     * result measured after the overlay simply wins. Equal stamps keep the stored value: it is
     * the authoritative one.
     */
    fun selectedLatency(
        display: Pair<Int, Long>?,
        storedDelay: Int?,
        storedTestedAt: Long?,
    ): Pair<Int?, Long?> {
        if (display == null) return storedDelay to storedTestedAt
        if (storedTestedAt != null && storedTestedAt >= display.second) {
            return storedDelay to storedTestedAt
        }
        return display.first to display.second
    }

    /**
     * The rates sample of one tick. `memoryBytes` is gone: memory is a state/dashboard field (and
     * has the panel's own event), not a rate, and nothing reads a `memoryBytes` rate.
     */
    fun rates(state: FlroneUiState): Map<String, Any?> = mapOf(
        "upload" to state.dashboard.traffic.uploadRate,
        "download" to state.dashboard.traffic.downloadRate,
    )

    /** The memory value the dashboard wire carries; kept here so its update is JVM-testable. */
    fun dashboardMemory(state: FlroneUiState): Long = state.dashboard.memory?.inUse ?: 0L
}
