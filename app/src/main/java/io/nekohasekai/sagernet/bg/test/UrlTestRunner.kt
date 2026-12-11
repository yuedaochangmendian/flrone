package io.nekohasekai.sagernet.bg.test

import io.nekohasekai.sagernet.bg.proto.CoreConfig
import io.nekohasekai.sagernet.bg.proto.exitsThroughVpn
import io.nekohasekai.sagernet.database.ProfileManager
import io.nekohasekai.sagernet.database.ProxyEntity
import io.flrone.core.CoreTest
import io.flrone.core.CoreTestRequest
import io.nekohasekai.sagernet.ktx.readableMessage
import kotlinx.coroutines.CancellationException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicReference

/**
 * URL latency tests (runUrlProbe, TestRunner.cpp:159-232): results stream as the core reports them, then a failed
 * OpenVPN/OpenConnect profile whose tunnel the core reports up is reported again as Connect OK.
 */
internal class UrlTestRunner(session: TestSession) : LatencySweep(session) {

    override fun start(probe: TestProbe, batch: List<ProxyEntity>, emit: (ProbeResult) -> Unit, done: () -> Unit) {
        val request = probe.request().apply {
            url = session.options.url
            timeoutMs = session.options.timeoutMs
            maxConcurrency = session.options.concurrency
        }
        // The probe box closes with the test, so the verdict is asked for up front (TestRunner.cpp:171-176).
        probe.tagsOf(batch.filter { it.isVpnProfile() }.mapTo(HashSet()) { it.id }).forEach(request::addVPNEndpointTag)
        val handler = Handler(probe::profileOf, emit, done)
        CoreTest.startUrlTest(request, handler::onResult, handler::onVPNStatus, handler::onDone)
    }

    override fun report(results: List<ProbeResult>) = session.reportUrl(results)

    /** BuildTestConfig marks it SetLatency(-1): a failed test with the generator's reason. */
    override fun invalid(profileId: Long, reason: String) = ProbeResult(profileId, error = reason)

    /**
     * Measures the running core's actual exit. The instance is owned by the Dart engine, so there is no local
     * handle: the patched bridge resolves the last live instance in this process from the profile id the service
     * recorded. The proxy page asks for the result to be stored; the stats bar keeps the original show-only behavior.
     */
    suspend fun runCurrent(currentProfileId: Long? = null, persist: Boolean = false) {
        val profileId = currentProfileId?.takeIf { it > 0L }
            ?: ProfileManager.runningProfileId().takeIf { it > 0L }
            ?: session.spec.profileIds.firstOrNull()?.takeIf { it > 0L }
            ?: 0L
        if (profileId <= 0L) {
            session.reportCurrentUrl(
                ProbeResult(0L, error = describeUrlTestFailure(ERROR_NOT_RUNNING, session.options.url), measured = false),
            )
            return
        }
        val outcome = measureCurrent(
            profileId,
            session.options.url,
            session.options.timeoutMs,
            singleAttempt = false,
            awaitCore = session::awaitCore,
        )
        // A failed attempt must never replace a working verdict; the stats bar's show-only test stores nothing.
        val storedLatency = { ProfileManager.getProfile(profileId)?.latency ?: 0 }
        if (shouldPersistCurrentResult(persist, outcome, storedLatency)) {
            session.reportUrl(listOf(outcome))
        } else {
            session.reportCurrentUrl(outcome)
        }
    }

    /**
     * Emits every result; once they are in, a failed (not aborted) VPN profile whose tunnel is up is emitted again with
     * the verdict (applyUrlResult's vpnConnected, TestRunner.cpp:127-142).
     */
    private class Handler(
        private val profileOf: (String?) -> Long?,
        private val emit: (ProbeResult) -> Unit,
        private val done: () -> Unit,
    ) {
        // Results may land on another Go thread than the verdicts.
        private val failures = ConcurrentHashMap<String, ProbeResult>()

        fun onResult(tag: String, latencyMs: Int, error: String) = guarded {
            val id = profileOf(tag) ?: return@guarded
            val result = ProbeResult(id, latency = latencyMs, error = error)
            if (result.error.isNotEmpty() && !ProxyEntity.isTestAborted(result.error)) {
                failures[tag] = result
            }
            emit(result)
        }

        fun onVPNStatus(tag: String, connected: Boolean, state: String, err: String) = guarded {
            val failure = failures.remove(tag) ?: return@guarded
            if (connected) {
                emit(ProbeResult(failure.profileId, failure.latency, error = failure.error, connectOnly = true))
            }
        }

        fun onDone() = guarded(done)
    }

    companion object {
        /** The core's errInstanceNotRunning text. */
        const val ERROR_NOT_RUNNING = "instance is not running"

        /**
         * One measurement of the running core's exit, outside any [TestSession]: the status
         * card's display run calls this directly (P1-5), so a proxy-page sweep holding the
         * engine's session mutex cannot refuse the capsule's number. The session path calls
         * the same code with its own [awaitCore] (whose cancellation stops the core tests).
         *
         * Cross-talk with a concurrent session is prevented at the tag level, not the session
         * level: [TestTags.CURRENT] is held for the whole attempt, and every test of the
         * running instance (sessions included) takes the same tag, so the Go result buffer
         * is only ever claimed by one consumer at a time.
         *
         * [singleAttempt] skips the retry: the live path has no warm-up request (test.go's
         * `twice` is probe-only), so a single cold muxed handshake can time out on an exit
         * whose traffic is fine — the storing path retries once, the glanceable display
         * number does not.
         */
        internal suspend fun measureCurrent(
            profileId: Long,
            url: String,
            timeoutMs: Int,
            singleAttempt: Boolean,
            awaitCore: suspend (start: (done: () -> Unit) -> Unit) -> Unit,
        ): ProbeResult {
            val request = CoreTestRequest().apply {
                testCurrent = true
                this.url = url
                this.timeoutMs = timeoutMs
                maxConcurrency = 1
                if (exitsThroughVpn(ProfileManager.getProfile(profileId))) addVPNEndpointTag(CoreConfig.TAG_PROXY)
            }
            // The last emitted result wins: the verdict comes after the failure it replaces. A start failure is not a
            // measurement, so it can never overwrite a working proxy with "Unreachable".
            var measured = ProbeResult(profileId, error = ERROR_NO_RESULT, measured = false)
            var attempt = 0
            val attempts = if (singleAttempt) 1 else 2
            while (attempt < attempts) {
                attempt++
                val result = AtomicReference(ProbeResult(profileId, error = ERROR_NO_RESULT, measured = false))
                try {
                    TestTags.holding(listOf(TestTags.CURRENT)) {
                        awaitCore { done ->
                            val handler = Handler({ profileId }, result::set, done)
                            CoreTest.startUrlTest(request, handler::onResult, handler::onVPNStatus, handler::onDone)
                        }
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    result.set(ProbeResult(profileId, error = e.readableMessage, measured = false))
                }
                measured = result.get()
                if (measured.error.isEmpty() || measured.connectOnly || ProxyEntity.isTestAborted(measured.error)) break
            }
            // Surface the probe URL in a failure reason: a mistyped `test_url` is then
            // diagnosable from the error alone. A success or a connect-only verdict is
            // unchanged; only the reason text changes, never the latency verdict.
            return if (measured.error.isEmpty() || measured.connectOnly) measured
            else ProbeResult(
                measured.profileId, measured.latency, measured.ip, measured.country,
                describeUrlTestFailure(measured.error, url),
                measured.measured, measured.connectOnly,
            )
        }
    }
}

/**
 * Whether a live URL result replaces the profile's stored latency.
 *
 * The proxy page's card test asks for the result to be stored ([persist]); the stats bar's test of the running
 * connection only shows it and keeps the original show-only behavior. A failed attempt must never replace a
 * working verdict: the single cold HTTPS GET to the test URL can time out on an exit where the user's traffic
 * still flows, and persisting -1 turned a usable node red "Unreachable". A result the core never measured (a
 * start failure, a skipped profile) is not a measurement at all.
 *
 * [storedLatency] is read only when the result could be stored, so the show-only call does not read the profile
 * at all.
 */
/**
 * Appends the probe URL to a failed latency result's reason so a mistyped
 * `test_url` is diagnosable from the error text alone. A success, a connect-only
 * verdict or an already-empty error is returned unchanged.
 */
internal fun describeUrlTestFailure(error: String, url: String): String =
    if (error.isEmpty() || url.isEmpty()) error else "$error ($url)"

internal fun shouldPersistCurrentResult(
    persist: Boolean,
    result: ProbeResult,
    storedLatency: () -> Int,
): Boolean = persist && result.measured &&
    !(result.error.isNotEmpty() && !result.connectOnly && ProxyEntity.isWorking(storedLatency()))
