package io.flrone.bridge

import android.content.Intent
import android.net.Uri
import io.nekohasekai.sagernet.Action
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.bg.test.ProbeResult
import io.nekohasekai.sagernet.bg.test.TestSession
import io.nekohasekai.sagernet.bg.test.TestSpec
import io.nekohasekai.sagernet.bg.test.TestTags
import io.nekohasekai.sagernet.bg.test.UrlTestRunner
import io.nekohasekai.sagernet.bg.test.effectiveTestUrl
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.ProfileManager
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.ProxyGroup
import io.nekohasekai.sagernet.group.SubscriptionFetch
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ui.test.TestSessionClient
import io.flrone.flutter.KernelServiceActions
import io.flrone.flutter.SubscriptionRouter
import io.flrone.flutter.SubscriptionHostFetch
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * A URL test's shortest timeout. Eight seconds covers a cold muxed handshake plus the live probe's retry; a
 * larger user setting always wins.
 */
internal const val URL_TEST_TIMEOUT_FLOOR_MS = 8_000

/** A configured timeout is honored when it is at least the floor. */
internal fun effectiveUrlTestTimeoutMs(configuredTimeoutMs: Int): Int =
    maxOf(configuredTimeoutMs, URL_TEST_TIMEOUT_FLOOR_MS)

/**
 * Catalog refreshes are merged per result batch: the first result batch boundary schedules one refresh, later
 * changes inside that batch only mark the debouncer dirty. [running] is false at the session end, which always
 * schedules the final refresh. A size of 0 disables batching for callers that want every result.
 */
internal const val TEST_RESULT_REFRESH_BATCH = 10

internal fun shouldRefreshTestResults(
    previousDone: Int,
    currentDone: Int,
    running: Boolean,
    batchSize: Int = TEST_RESULT_REFRESH_BATCH,
): Boolean {
    if (!running) return true
    if (batchSize <= 0 || currentDone <= 0) return false
    return currentDone / batchSize != previousDone.coerceAtLeast(0) / batchSize
}

/**
 * The write half of the bridge: every gesture the ported UI can make, expressed in Throne's terms.
 *
 * The UI never touches `SagerNet`, the database or broadcasts itself; it calls these methods, which run the blocking
 * parts on IO and hand the resulting change back through [FlroneBridge]'s state flow.
 */
object FlroneCommands {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** The session watcher that turns a test's results into catalog refreshes; one at a time. */
    private var testWatcher: Job? = null

    /** A URL test's timeout plus its bind, stop and catalog-refresh allowance. */
    private const val TEST_NODE_TIMEOUT_MS = 45_000L

    /**
     * How long [testNodeAwait] waits for [spec] to finish.
     *
     * The 45 s floor is the old flat cap, which fitted a handful of nodes. A group run is
     * `ceil(nodes / concurrency)` rounds of `timeoutMs`, so 100 nodes at the 5 s floor over 10
     * concurrent probes need about 50 s: the flat cap cancelled the session mid-sweep, the UI
     * cleared its spinner with half the rows still untested, and nothing said why. The Dart side
     * already scaled its own wait; this is the host's copy of the same arithmetic.
     */
    private fun sessionBudgetMs(spec: TestSpec): Long {
        val nodes = spec.profileIds.size.coerceAtLeast(1)
        val perNode = effectiveUrlTestTimeoutMs(spec.timeoutMs)
        val concurrency = DataStore.testConcurrent.coerceAtLeast(1)
        val rounds = (nodes + concurrency - 1) / concurrency
        return maxOf(TEST_NODE_TIMEOUT_MS, rounds.toLong() * perNode + 20_000L)
    }

    /** The floor for a proxy-page test's timeout, shared with the live retry. */
    private const val FLCLASH_TEST_TIMEOUT_MS = URL_TEST_TIMEOUT_FLOOR_MS

    /**
     * The status card's display-only test budget: the same floor as the proxy page's test.
     * The first dial through a freshly started exit pays the full mux/TLS handshake inside
     * this window (the live path has no warm-up request), so a shorter budget painted
     * "Unreachable" on exits the proxy page measures fine — the pre.57 regression. The
     * saving grace is elsewhere: no retry ([displayCurrentAwait] is single-attempt, so the
     * worst wait is one floor, not two), no session mutex, no document write.
     */
    internal const val DISPLAY_TEST_TIMEOUT_MS = URL_TEST_TIMEOUT_FLOOR_MS

    /**
     * The proxy page tests the actual running exit whenever it targets that profile. A probe box remains only
     * for offline/other-node tests, because a probe-only verdict is not allowed to replace a live usable node.
     */
    private fun urlTestSpec(ids: List<Long>, scopeLabel: String): TestSpec {
        val live = DataStore.serviceState.connected && ids.size == 1 && ids[0] == ProfileManager.runningProfileId()
        // One resolver for every session path: a set `test_url` is used verbatim
        // (trimmed), and only an unset/blank one falls back to the documented
        // default. Rewriting a configured URL here was the old defect.
        val url = effectiveTestUrl(DataStore.testUrl)
        return TestSpec(
            kind = TestSpec.KIND_URL,
            profileIds = ids.toLongArray(),
            testCurrent = live,
            persistCurrentResult = live,
            scopeLabel = scopeLabel,
            url = url,
            timeoutMs = maxOf(DataStore.urlTestTimeoutMs, FLCLASH_TEST_TIMEOUT_MS),
        )
    }

    /**
     * Refresh the proxy cards once per batch of stored results and once at session end.
     * The debouncer coalesces changes that arrive while the catalog is being read.
     */
    private fun watchTestSession() {
        if (testWatcher?.isActive == true) return
        testWatcher = scope.launch {
            // Captured so the watcher cancels itself and never a newer one installed while
            // this body ran: with Dispatchers.Main.immediate the body can start before the
            // assignment above returns, so `testWatcher` may not be this job yet.
            val watcher = coroutineContext[Job]
            var seen = -1
            TestSessionClient.state.collect { state ->
                if (state.done != seen) {
                    val refresh = shouldRefreshTestResults(seen, state.done, state.running)
                    seen = state.done
                    if (refresh) FlroneBridge.scheduleRefresh()
                }
                // Cancel when the session is no longer running and we have seen at least
                // one state emission (seen >= 0 covers sessions that end with 0 results).
                if (!state.running && seen >= 0) {
                    FlroneBridge.scheduleRefresh(immediate = true)
                    watcher?.cancel()
                    if (testWatcher === watcher) testWatcher = null
                }
            }
        }
    }

    fun toggleService() {
        val state = DataStore.serviceState
        when {
            state.canStop -> SagerNet.stopService()
            DataStore.selectedProxy <= 0L -> Logs.w("flrone: start asked with no profile selected")
            else -> SagerNet.startService()
        }
    }

    fun setMode(mode: String) {
        FlroneMode.set(FlroneMode.Mode.of(mode))
        if (DataStore.serviceState.canStop) SagerNet.reloadService()
        FlroneBridge.scheduleRefresh(immediate = true)
    }

    /**
     * The settings half of a selection Dart owns (ADR 0008 S4). Dart resolves the member and its
     * group from the profiles document, writes `profile_selection.json`, and asks this method to
     * mirror the settled choice into the settings the platform still reads: widgets, quick
     * toggle, the foreground service and the next `config.prepare`.
     *
     * Deliberately NO [Action.SWITCH_PROFILE] broadcast and no reload: Dart decides whether the
     * running core switches in place (`groupsSelect`) or rebuilds (`onSelectionChanged`). An
     * unresolved/removed row answers false instead of moving the settings to a dead id.
     */
    suspend fun mirrorSelection(profileId: Long, groupId: Long): Boolean {
        if (profileId <= 0L) return false
        val moved = withContext(Dispatchers.IO) {
            if (DartProfileStore.profile(profileId) == null) return@withContext false
            val previous = applySelection(profileId, announce = false) ?: return@withContext false
            if (groupId > 0L && GroupRepo.get(groupId) != null) GroupRepo.setCurrent(groupId)
            runCatching {
                ProfileManager.getProfile(previous)?.let { ProfileManager.postUpdate(it.id, true) }
                ProfileManager.postUpdate(profileId, true)
            }
            true
        }
        if (moved) FlroneBridge.scheduleRefresh(immediate = true)
        return moved
    }

    /** Makes [profileId] the selection; a running service switches to it instead of restarting from scratch. */
    fun select(profileId: Long) {
        val previous = applySelection(profileId) ?: return
        scope.launch { postSelectionUpdate(profileId, previous) }
    }

    /**
     * Writes the selection and asks a running service to switch to it. Returns the profile that
     * was selected before, or null when [profileId] is not a usable selection, so the caller can
     * post the row updates for both sides of the change.
     */
    private fun applySelection(profileId: Long, announce: Boolean = true): Long? {
        if (profileId <= 0L) return null
        val previous = DataStore.selectedProxy
        // The mirror has one writer (both keys in one settings-document write, one
        // fsync — KB-07/T7-07); the authority is the selection document.
        SelectionMirror.write(profileId)
        if (announce && DataStore.serviceState.canStop && previous != profileId) {
            app.sendBroadcast(
                Intent(Action.SWITCH_PROFILE)
                    .setPackage(app.packageName)
                    .putExtra(Action.EXTRA_PROFILE_ID, profileId)
            )
        }
        return previous
    }

    /** Refreshes both affected profile rows and the catalog; IO-bound, so it hops off the caller. */
    private suspend fun postSelectionUpdate(profileId: Long, previous: Long) {
        withContext(Dispatchers.IO) {
            runCatching {
                ProfileManager.getProfile(previous)?.let { ProfileManager.postUpdate(it.id, true) }
                ProfileManager.postUpdate(profileId, true)
            }
        }
        FlroneBridge.scheduleRefresh(immediate = true)
    }

    /**
     * The proxy page's card and group actions need the call to live for as long
     * as the spinner should. Resolve the target, start one session, and answer
     * once that session has finished.
     *
     * A display request must never reach a probe-box session: runProfiles persists results
     * and may clear unavailable profiles. Don't resolve an absent id by group name either.
     */
    suspend fun testNodeAwait(tag: String, profileIds: List<Long> = emptyList(), display: Boolean = false): Boolean {
        if (display) return withContext(Dispatchers.IO) { displayCurrentAwait(profileIds) }
        val target = withContext(Dispatchers.IO) {
            if (profileIds.isNotEmpty()) {
                val ids = profileIds.distinct()
                return@withContext urlTestSpec(ids, tag) to 0L
            }
            val groups = GroupRepo.all()
            val group = groups.firstOrNull { it.displayName() == tag }
            if (group != null) {
                val ids = ProfileManager.memberIds(group.id)
                return@withContext if (ids.isEmpty()) null else {
                    urlTestSpec(ids, group.displayName()) to group.id
                }
            }
            val owner = groups.firstOrNull { candidate ->
                ProfileManager.members(candidate.id).any { it.displayName() == tag }
            } ?: return@withContext null
            val profile = ProfileManager.members(owner.id).firstOrNull { it.displayName() == tag }
                ?: return@withContext null
            urlTestSpec(listOf(profile.id), profile.displayName()) to profile.groupId
        } ?: return false
        val before = TestSessionClient.state.value
        if (!TestSessionClient.start(target.first, target.second)) return false
        watchTestSession()
        // Scaled by the node count: the flat 45 s cap cut big group runs off mid-sweep.
        val finished = withTimeoutOrNull(sessionBudgetMs(target.first)) {
            TestSessionClient.state.first { state ->
                !state.running && (state.startedAt > before.startedAt || state.session != before.session)
            }
        }
        if (finished != null) return true
        TestSessionClient.stop()
        delay(500)
        FlroneBridge.scheduleRefresh(immediate = true)
        return false
    }

    /** One live attempt on IO. The extra 2 s covers tag contention and the core's polling tail. */
    internal suspend fun displayCurrentAwait(
        profileIds: List<Long>,
        measure: suspend (Long) -> ProbeResult = ::measureDisplay,
    ): Boolean {
        val profileId = profileIds.singleOrNull()?.takeIf { it > 0L } ?: return false
        val generation = FlroneBridge.state.value.dashboard.displayGeneration
        if (!isLive(profileId)) return false
        val outcome = withTimeoutOrNull(DISPLAY_TEST_TIMEOUT_MS + 2_000L) { measure(profileId) } ?: return false
        if (!isLive(profileId)) return false
        // A cold failure, abort or missing verdict must not paint over a working stored one.
        if (outcome.measured) {
            val latency = TestSession.latencyCode(outcome.latency, outcome.error, outcome.connectOnly)
            if (ProxyEntity.isWorking(latency)) FlroneBridge.noteDisplayLatency(profileId, latency, generation)
        }
        return true
    }

    private fun isLive(profileId: Long) =
        DataStore.serviceState.connected && ProfileManager.runningProfileId() == profileId

    private suspend fun measureDisplay(profileId: Long): ProbeResult = UrlTestRunner.measureCurrent(
        profileId,
        effectiveTestUrl(DataStore.testUrl),
        DISPLAY_TEST_TIMEOUT_MS,
        singleAttempt = true,
        awaitCore = TestTags::awaitDisplay,
    )

    /** Awaitable variant: completes after the selection is persisted, so the caller can
     *  safely rebuild the core config without racing the DB write. */
    suspend fun selectProfileAwait(id: Long) {
        val member = withContext(Dispatchers.IO) {
            val group = GroupRepo.get(id) ?: return@withContext null
            GroupRepo.setCurrent(group.id)
            // The selection moves even while the service runs (switchProfile hot-switches it):
            // the profile card, the proxies screen and the running config all follow the same
            // selected member. A group that already holds it keeps it; another gets its first.
            val ids = ProfileManager.memberIds(group.id)
            ids.firstOrNull { it == DataStore.selectedProxy } ?: ids.firstOrNull()
        }
        member?.let { selectSuspend(it) }
        FlroneBridge.scheduleRefresh(immediate = true)
    }

    /** Awaitable variant of [select]: returns after the selection is written and the
     *  profile-update notifications are dispatched. */
    suspend fun selectSuspend(profileId: Long) {
        val previous = applySelection(profileId) ?: return
        postSelectionUpdate(profileId, previous)
    }

    /**
     * The user-facing sentence for a group the Dart/host fetch cannot handle, or
     * null when it can.
     *
     * The Dart refresh owns the queue and the document edit; `content://` and
     * front/landing-proxy groups use the host `subscription.fetch` seam, which
     * runs Kotlin's own
     * [io.nekohasekai.sagernet.group.SubscriptionFetch] (ContentResolver path,
     * RequestIdentity, OkHttp/proxy path) and answers the same result shape.
     * A scheme outside http(s)/content, an empty URL, or a content:// URI the app has no persisted SAF read
     * grant for is left, and there is no Kotlin fetch/queue path any more: callers fail loudly with this
     * sentence instead of silently falling back.
     */
    fun subscriptionFetchError(group: ProxyGroup): String? =
        SubscriptionHostFetch.unsupportedReason(group)
            // A content:// URL must be a SAF-persisted grant; an imported profile must not be able to read an
            // arbitrary provider (see SubscriptionFetch.contentAccessRejection).
            ?: SubscriptionFetch.contentAccessRejection(group.url.orEmpty())

    /**
     * Manual refresh entry, always through the Dart owner queue.
     *
     * Throws with the reason when the host reader cannot fetch the group's URL,
     * so the UI reports a real error instead of going quiet. The download is
     * enqueued, not awaited: its outcome arrives as `subscriptionState` /
     * `subscriptionReport` events.
     */
    suspend fun updateSubscription(id: Long) {
        if (id <= 0L) return
        val group = GroupRepo.get(id) ?: return
        SubscriptionHostFetch.unsupportedReason(group)?.let { reason ->
            error("Cannot update ${group.displayName()}: $reason")
        }
        // Await the dispatch: the duty must not answer success when the queue
        // is gone. The UI's local runtime is used when present; otherwise the
        // command fails loudly (single-engine has no fallback).
        SubscriptionRouter.dispatchSuspend(
            "subscription.refresh",
            mapOf("gid" to id, "showDiff" to true),
        )
    }

    fun deleteProfile(id: Long) {
        if (id <= 0L) return
        scope.launch {
            withContext(Dispatchers.IO) { runCatching { GroupRepo.delete(id) } }
            FlroneBridge.scheduleRefresh(immediate = true)
        }
    }

    fun openUrl(url: String) {
        if (url.isBlank()) return
        runCatching {
            app.startActivity(
                Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.onFailure { Logs.w(it) }
    }
}
