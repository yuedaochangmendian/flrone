package io.nekohasekai.sagernet.bg.test

import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.SpeedTestSettings
import io.nekohasekai.sagernet.bg.proto.SpeedTestSnapshot
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.GroupSort
import io.nekohasekai.sagernet.database.ProfileManager
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.SortInput
import io.nekohasekai.sagernet.database.StoredProfile
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.flrone.core.CoreInstance
import io.flrone.core.SpeedTest
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

/**
 * One test sweep (TestRunner's session): resolves the profiles, runs the kind's runner, persists every result as it
 * lands (desktop result codes) and streams it to [listener], shows the progress notification, and after a URL sweep
 * clears the unavailable profiles of a group with `auto_clear_unavailable`.
 */
internal class TestSession(
    val id: Int,
    val spec: TestSpec,
    /** The in-process event sink; null for the silent URL-test sweep. */
    val listener: TestEngine.TestSessionListener?,
    /** Gets each URL result once stored (TestRunner's ResultHook). */
    private val onUrlStored: ((ProxyEntity) -> Unit)? = null,
) {

    /** The spec's values, else the desktop settings. */
    class Options(spec: TestSpec) {
        val url: String = effectiveTestUrl(spec.url.ifBlank { DataStore.testUrl })
        val timeoutMs: Int = spec.timeoutMs.takeIf { it > 0 } ?: DataStore.urlTestTimeoutMs
        val concurrency: Int = spec.concurrency.takeIf { it > 0 } ?: DataStore.testConcurrent
        val speedMode: Int = spec.speedMode.takeIf { it in SpeedTestSettings.FULL..SpeedTestSettings.COUNTRY }
            ?: DataStore.speedTestMode
        val speedTimeoutMs: Int = spec.speedTimeoutMs.takeIf { it > 0 } ?: DataStore.speedTestTimeoutMs
        val simpleDlUrl: String = spec.simpleDlUrl.ifBlank { DataStore.simpleDlUrl }
        // The disable_traffic_stats toggle was removed; speed-test traffic is always credited.
        val creditTraffic: Boolean = true
    }

    val kind: Int get() = spec.kind

    val options by lazy { Options(spec) }

    @Volatile
    var cancelled = false
        private set

    /** The engine's handle on the running sweep, cancelled when a stop does not wind it down in time. */
    @Volatile
    var job: Job? = null

    @Volatile
    var total = 0
        private set

    private val done = AtomicInteger()
    private val ok = AtomicInteger()
    private val failed = AtomicInteger()

    val doneCount: Int get() = done.get()
    val okCount: Int get() = ok.get()
    val failedCount: Int get() = failed.get()

    private val notification = TestNotification(this)

    /** The profiles under test by id, for the names in the log. */
    @Volatile
    private var tested: Map<Long, ProxyEntity> = emptyMap()

    /** stop(): the core cancels the tests in flight, the sweep starts nothing new. */
    fun stop() {
        cancelled = true
        CoreInstance.stopTests()
    }

    suspend fun run() {
        notification.start()
        try {
            coroutineScope {
                val refresher = launch { notification.refreshLoop() }
                try {
                    if (spec.testCurrent) runCurrent() else runProfiles()
                } finally {
                    refresher.cancel()
                }
            }
        } catch (e: CancellationException) {
            stop()
            throw e
        } catch (e: Exception) {
            Logs.w(e)
        } finally {
            repositionTested()
            notification.finish()
            notifyClient { it.onDone(id, cancelled) }
        }
    }

    /** TestRunner.cpp: kept sorts move once the run is over, so rows do not jump while results stream in. */
    private fun repositionTested() {
        // the running connection's URL and IP results are shown, never stored
        if (spec.testCurrent && kind != TestSpec.KIND_SPEED) return
        val changed = tested.values.groupBy({ it.groupId }, { it.id })
        GroupSort.repositionLater(changed, SortInput.TEST_RESULT)
        // A speed test also credits the traffic it moved.
        if (kind == TestSpec.KIND_SPEED) GroupSort.repositionLater(changed, SortInput.TRAFFIC)
    }

    private suspend fun runProfiles() {
        val profiles = resolve()
        tested = profiles.associateBy { it.id }
        if (notification.scope.isBlank()) {
            notification.scope = profiles.firstOrNull()?.let { GroupRepo.get(it.groupId)?.displayName() }.orEmpty()
        }
        started(profiles.size)
        when (kind) {
            TestSpec.KIND_URL -> {
                val runner = UrlTestRunner(this)
                val runningId = ProfileManager.runningProfileId()
                if (runningId > 0L && profiles.any { it.id == runningId }) {
                    // The live exit is measured through the instance already carrying traffic. A failed probe
                    // box must not be the verdict for that node, including during a group/all test.
                    runner.run(profiles.filterNot { it.id == runningId })
                    runner.runCurrent(null, persist = true)
                } else {
                    runner.run(profiles)
                }
                autoClearUnavailable(profiles)
            }

            TestSpec.KIND_IP -> IpTestRunner(this).run(profiles)
            TestSpec.KIND_SPEED -> SpeedTestRunner(this).run(profiles)
        }
    }

    private suspend fun runCurrent() {
        started(1)
        val runningId = ProfileManager.runningProfileId()
        ProfileManager.getProfile(runningId)?.let { tested = mapOf(it.id to it) }
        when (kind) {
            TestSpec.KIND_URL -> UrlTestRunner(this).runCurrent(runningId, persist = spec.persistCurrentResult)
            TestSpec.KIND_SPEED -> SpeedTestRunner(this).runCurrent(runningId)
            else -> reportIp(
                listOf(
                    ProbeResult(
                        runningId,
                        error = app.getString(R.string.test_engine_ip_current_unsupported),
                        measured = false,
                    )
                )
            )
        }
    }

    /** The requested profiles that exist, in order, without auto-selectors (withoutAutoSelectors, TestRunner.cpp:25-35). */
    private fun resolve(): List<ProxyEntity> {
        val ids = spec.profileIds.distinct()
        val rows = ProfileManager.getProfiles(ids).associateBy { it.id }
        return ids.mapNotNull { rows[it] }.filter { it.type != TYPE_AUTO_SELECTOR }
    }

    private fun started(count: Int) {
        total = count
        notifyClient { it.onStarted(id, kind, count) }
        notification.changed()
    }

    /** TestRunner.cpp:393-404: the first tested profile's group drops its unavailable ones; the running one stays. */
    private suspend fun autoClearUnavailable(profiles: List<ProxyEntity>) {
        val group = profiles.firstOrNull()?.let { GroupRepo.get(it.groupId) } ?: return
        if (!group.autoClearUnavailable) return
        // ADR 0005: [profiles] came from the Dart-owned document and already
        // carries the current latency; a Room getWithoutData would be stale.
        val unavailable = profiles.filter { it.isUnavailable() }.map { it.id }
        if (unavailable.isEmpty()) return
        Logs.i("URL test finished, clearing ${unavailable.size} unavailable profiles")
        ProfileManager.batchDeleteProfiles(unavailable, stopRunning = false)
    }

    // ------------------------------------------------------------------------------------------------ results

    /**
     * applyUrlResult (TestRunner.cpp:127-142); the callback carries the latency code as stored. A Connect OK verdict
     * turns the failure its profile already reported into a success.
     */
    fun reportUrl(results: List<ProbeResult>) {
        val stored = ArrayList<ProxyEntity>()
        // One document write for the whole batch: the per-result path is a
        // full read-modify-write + fsync through the channel, and a group URL
        // test reports 100+ rows per batch.
        val patches = LinkedHashMap<Long, Map<String, Any?>>()
        for (result in results) {
            if (!result.measured) continue
            val profile = ProfileManager.getProfile(result.profileId) ?: continue
            profile.applyUrlResult(result.latency, result.error, result.connectOnly)
            patches[profile.id] = ProfileManager.testResultPatch(profile)
            stored.add(profile)
        }
        if (patches.isNotEmpty()) {
            try {
                ProfileManager.saveTestResults(patches)
            } catch (e: Exception) {
                Logs.w(e)
                // A failed batch persisted nothing, so no row reaches the hook
                // below: the stored list describes the document, not memory.
                stored.clear()
            }
        }
        val hook = onUrlStored
        // A failing hook must not end the session, whose other results are still to come.
        if (hook != null) for (profile in stored) runCatching { hook(profile) }.onFailure { Logs.w(it) }
        for (result in results) {
            val latency = if (result.measured) latencyCode(result.latency, result.error, result.connectOnly) else 0
            if (result.connectOnly) {
                failed.decrementAndGet()
                ok.incrementAndGet()
                notification.changed()
            } else {
                counted(ProxyEntity.isWorking(latency), ProxyEntity.isUnavailable(latency))
            }
            if (ProxyEntity.isUnavailable(latency)) Logs.w("[${nameOf(result.profileId)}] test error: ${result.error}")
            notifyClient { it.onUrlResult(result.profileId, latency, if (result.connectOnly) "" else result.error) }
        }
    }

    /** The running connection's URL test is shown, never stored; its error is logged (mainwindow_view.cpp:446-448). */
    fun reportCurrentUrl(result: ProbeResult) {
        if (result.error.isNotEmpty()) Logs.w("UrlTest error: ${result.error}")
        val latency = if (result.measured) latencyCode(result.latency, result.error, result.connectOnly) else 0
        counted(ProxyEntity.isWorking(latency), ProxyEntity.isUnavailable(latency))
        val error = if (result.measured || result.error.isEmpty()) result.error else notMeasured(result.error)
        // P0-2: a display fallback session (non-live) also pushes its number straight to the
        // dashboard wire. The storing path's round trip (document write -> catalog reload ->
        // next dashboard push) is the seconds-long tail this skips; a display verdict is
        // transient by design and the next catalog refresh re-reads the stored value over it.
        // The live display run never gets here — FlroneCommands.displayCurrentAwait measures
        // outside the engine and writes the same overlay itself. Only a working verdict is
        // noted: a failed attempt must not paint over a working stored number.
        if (spec.displayOnly && ProxyEntity.isWorking(latency)) {
            io.flrone.bridge.FlroneBridge.noteDisplayLatency(result.profileId, latency)
        }
        notifyClient { it.onUrlResult(result.profileId, latency, if (result.connectOnly) "" else error) }
    }

    /** applyIpResult (TestRunner.cpp:144-157). */
    fun reportIp(results: List<ProbeResult>) {
        // One document write for the whole batch, same as reportUrl.
        val patches = LinkedHashMap<Long, Map<String, Any?>>()
        for (result in results) {
            if (!result.measured) continue
            val profile = ProfileManager.getProfile(result.profileId) ?: continue
            profile.applyIpResult(result.ip, result.country, result.error)
            patches[profile.id] = ProfileManager.testResultPatch(profile)
        }
        if (patches.isNotEmpty()) {
            try {
                ProfileManager.saveTestResults(patches)
            } catch (e: Exception) {
                Logs.w(e)
            }
        }
        for (result in results) {
            val success = result.measured && result.error.isEmpty()
            val failure = result.measured && !success && !ProxyEntity.isTestAborted(result.error)
            counted(success, failure)
            if (failure) Logs.w("[${nameOf(result.profileId)}] IP test error: ${result.error}")
            val error = if (result.measured) result.error else notMeasured(result.error)
            notifyClient {
                it.onIpResult(
                    result.profileId, if (success) result.ip else "", if (success) result.country else "", error,
                )
            }
        }
    }

    /**
     * The speed result loop of TestRunner.cpp:632-647 (the server's country name mapped to its code); the callback
     * carries the values as stored.
     */
    fun reportSpeed(profileId: Long, result: SpeedTest) {
        val error = result.error.orEmpty()
        val dl = result.dlSpeed.orEmpty()
        val ul = result.ulSpeed.orEmpty()
        val country = CountryNames.toCode(result.serverCountry)
        if (error.isNotEmpty()) Logs.w("[${nameOf(profileId)}] speed test error: $error")
        val stored = try {
            if (error.isEmpty()) {
                ProfileManager.saveSpeedTestResult(profileId, dl, ul, result.latency, country, "")
            } else {
                ProfileManager.saveSpeedTestResult(profileId, "", "", 0, "", error)
            }
        } catch (e: Exception) {
            Logs.w(e)
            null
        }
        counted(error.isEmpty(), error.isNotEmpty())
        notifyClient {
            if (stored != null) {
                it.onSpeedResult(
                    profileId, stored.dlSpeed.orEmpty(), stored.ulSpeed.orEmpty(), stored.latency,
                    stored.testCountry.orEmpty(), error,
                )
            } else if (error.isEmpty()) {
                it.onSpeedResult(profileId, dl, ul, result.latency, country, error)
            } else {
                it.onSpeedResult(profileId, ProxyEntity.SPEED_NA, ProxyEntity.SPEED_NA, -1, "", error)
            }
        }
    }

    /** A profile the speed test did not measure (stopped, skipped, probe failure): reported, nothing stored. */
    fun reportSpeedUnmeasured(profileId: Long, reason: String) {
        counted(false, false)
        notifyClient { it.onSpeedResult(profileId, "", "", 0, "", notMeasured(reason)) }
    }

    fun speedProgress(snapshot: SpeedTestSnapshot) {
        notification.speed(snapshot)
        notifyClient { it.onSpeedProgress(snapshot) }
    }

    /** Saves the measured results in order; each save is one atomic edit of the document. */
    /** DisplayTypeAndName, as the desktop's result log lines name a profile. */
    private fun nameOf(profileId: Long): String =
        tested[profileId]?.let { StoredProfile.displayTypeAndName(it.name, it.type, it.outboundJson) }
            ?: profileId.toString()

    private fun counted(success: Boolean, failure: Boolean) {
        done.incrementAndGet()
        if (success) ok.incrementAndGet()
        if (failure) failed.incrementAndGet()
        notification.changed()
    }

    /**
     * Streams an event to the UI's in-process listener. Silent sweeps (queueUrlTests) have no listener; dispatch
     * happens on the main thread and individual listener failures are contained by [TestEngine].
     */
    private inline fun notifyClient(noinline block: (TestEngine.TestSessionListener) -> Unit) {
        if (listener != null) TestEngine.dispatch(block)
    }

    companion object {
        const val TYPE_AUTO_SELECTOR = "autoselector"

        /** ProxyEntity.displayName, read from the stored columns ([StoredProfile]) instead of a parsed outbound. */
        fun displayNameOf(profile: ProxyEntity): String =
            StoredProfile.displayName(profile.name, profile.type, profile.outboundJson)

        /** The latency code of a core result: ms, aborted = untested (0), a VPN tunnel that is up, else failed (-1). */
        fun latencyCode(latencyMs: Int, error: String, connectOnly: Boolean): Int = when {
            error.isEmpty() -> latencyMs
            ProxyEntity.isTestAborted(error) -> 0
            connectOnly -> ProxyEntity.LATENCY_CONNECT_ONLY
            else -> -1
        }

        /**
         * IP and speed results have no untested code, so one the core never measured (skip, stop, probe failure) reads
         * as aborted and keeps its reason.
         */
        fun notMeasured(reason: String): String =
            if (ProxyEntity.isTestAborted(reason)) reason else "$ERROR_ABORTED: $reason"
    }
}
