package io.nekohasekai.sagernet.bg.test

import io.flrone.testing.TestSource
import io.nekohasekai.sagernet.database.ProxyEntity
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * A URL test of the running connection has two callers with two outcomes: the proxy page's card test stores the
 * measurement, the stats bar's test only shows it. The wiring is `TestSpec.persistCurrentResult` ->
 * `TestSession.runCurrent` -> `UrlTestRunner.runCurrent(persist)`, and the "do not overwrite a working verdict"
 * guard is [shouldPersistCurrentResult].
 *
 * The policy half is pure JVM code (no Android, no database). The wiring half pins the production text, the same
 * convention as this module's other cross-process pins ([TestSource]), because the spec field is what a refactor
 * can silently drop back to show-only.
 */
class UrlTestCurrentPersistTest {

    @Test
    fun `the card test stores the live measurement`() {
        val measured = ProbeResult(7L, latency = 123)
        assertTrue(shouldPersistCurrentResult(persist = true, result = measured, storedLatency = { 0 }))
    }

    @Test
    fun `the stats bar's current test stays show only`() {
        // startCurrent: no persistCurrentResult argument, so the live result is shown and never stored.
        assertFalse(shouldPersistCurrentResult(persist = false, result = ProbeResult(7L, latency = 123), storedLatency = { 0 }))
        assertFalse(shouldPersistCurrentResult(persist = false, result = ProbeResult(7L, error = "timeout"), storedLatency = { 123 }))
    }

    @Test
    fun `a failed live attempt never replaces a working verdict`() {
        val failed = ProbeResult(7L, latency = -1, error = "timeout")
        assertFalse(shouldPersistCurrentResult(persist = true, result = failed, storedLatency = { 123 }))
        // -2 (LATENCY_CONNECT_ONLY) is a working verdict too: a connected VPN tunnel keeps its code.
        assertFalse(
            shouldPersistCurrentResult(
                persist = true,
                result = failed,
                storedLatency = { ProxyEntity.LATENCY_CONNECT_ONLY },
            ),
        )
    }

    @Test
    fun `a failed live attempt is stored for a profile with no working verdict`() {
        val failed = ProbeResult(7L, latency = -1, error = "timeout")
        assertTrue(shouldPersistCurrentResult(persist = true, result = failed, storedLatency = { 0 }))
        assertTrue(shouldPersistCurrentResult(persist = true, result = failed, storedLatency = { -1 }))
    }

    @Test
    fun `a connect-only verdict replaces a working latency`() {
        // The tunnel is up: -2 is a working result, not the failure the guard protects against.
        val connectOnly = ProbeResult(7L, latency = ProxyEntity.LATENCY_CONNECT_ONLY, error = "timeout", connectOnly = true)
        assertTrue(shouldPersistCurrentResult(persist = true, result = connectOnly, storedLatency = { 123 }))
    }

    @Test
    fun `a result the core never measured is never stored`() {
        // Start failure / skip: measured = false, so even a never-tested profile keeps its (absent) latency.
        val notMeasured = ProbeResult(7L, error = UrlTestRunner.ERROR_NOT_RUNNING, measured = false)
        assertFalse(shouldPersistCurrentResult(persist = true, result = notMeasured, storedLatency = { 0 }))
        assertFalse(shouldPersistCurrentResult(persist = true, result = notMeasured, storedLatency = { 123 }))
    }

    @Test
    fun `the proxy page's groups-test arm reaches the awaitable session`() {
        val bridge = source("src/main/java/io/flrone/flutter/FlronePlatformBridge.kt")
        assertTrue(
            "groups.test must start the card/group session and await it, threading the display flag",
            bridge.contains("result.respond { FlroneCommands.testNodeAwait(tag, profileIds, display) }"),
        )
    }

    @Test
    fun `the card test threads persistCurrentResult from the spec to the runner`() {
        val spec = source("src/main/java/io/nekohasekai/sagernet/bg/test/TestSpec.kt")
        assertTrue(
            "TestSpec must carry the card test's store/show choice",
            spec.contains("val persistCurrentResult: Boolean = false"),
        )

        val commands = source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        assertTrue(
            "the proxy page's live test asks for its result to be stored; a display run never does",
            commands.contains("persistCurrentResult = live && !display,"),
        )

        val session = source("src/main/java/io/nekohasekai/sagernet/bg/test/TestSession.kt")
        assertTrue(
            "runCurrent must hand the spec's store choice to the URL runner",
            session.contains("UrlTestRunner(this).runCurrent(runningId, persist = spec.persistCurrentResult)"),
        )
    }

    @Test
    fun `the display run pushes its result without a document write or catalog reload`() {
        val session = source("src/main/java/io/nekohasekai/sagernet/bg/test/TestSession.kt")
        val reportCurrent = session.substringAfter("fun reportCurrentUrl").substringBefore("fun reportIp")
        TestSource.bounded(reportCurrent, session, "TestSession.reportCurrentUrl")
        assertTrue(
            "a display result must reach the dashboard through the state overlay",
            reportCurrent.contains("if (spec.displayOnly && ProxyEntity.isWorking(latency))") &&
                reportCurrent.contains("FlroneBridge.noteDisplayLatency(result.profileId, latency)"),
        )
        assertFalse(
            "the show-only report must never write the document",
            reportCurrent.contains("saveTestResults"),
        )

        val commands = source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        assertTrue(
            "a display fallback session must not install the catalog-refresh watcher",
            commands.contains("if (!target.first.displayOnly) watchTestSession()"),
        )
        assertTrue(
            "the display run gets the proxy page's timeout floor",
            commands.contains("if (display && live) DISPLAY_TEST_TIMEOUT_MS") &&
                commands.contains("internal const val DISPLAY_TEST_TIMEOUT_MS = URL_TEST_TIMEOUT_FLOOR_MS"),
        )
    }

    @Test
    fun `a failed display attempt never paints over a working stored verdict`() {
        // The pre.57 regression: one failed display run (a cold first dial) wrote -1 into the
        // overlay, and the wire served the overlay over the catalog forever, so the card said
        // Unreachable while the Proxy page measured normally.
        val commands = source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        val direct = commands.substringAfter("private suspend fun displayCurrentAwait")
            .substringBefore("/** The stop tail")
        TestSource.bounded(direct, commands, "FlroneCommands.displayCurrentAwait")
        assertTrue(
            "only a working verdict may reach the overlay",
            direct.contains("if (ProxyEntity.isWorking(latency))") &&
                direct.contains("FlroneBridge.noteDisplayLatency(profileId, latency)"),
        )
    }

    @Test
    fun `the live display run measures outside the engine's session mutex`() {
        val commands = source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        val direct = commands.substringAfter("private suspend fun displayCurrentAwait")
            .substringBefore("/** The stop tail")
        TestSource.bounded(direct, commands, "FlroneCommands.displayCurrentAwait")
        assertTrue(
            "a live display run must take the direct path before any session starts",
            commands.contains("if (target.first.displayOnly && target.first.testCurrent)") &&
                commands.contains("return displayCurrentAwait(target.first)"),
        )
        assertTrue(
            "the direct path measures through the shared single-attempt helper",
            direct.contains("UrlTestRunner.measureCurrent(") && direct.contains("singleAttempt = true,"),
        )
        assertFalse(
            "the direct path must not start a session or take the engine's mutex",
            direct.contains("TestSessionClient.start") || direct.contains("TestEngine"),
        )
        assertTrue(
            "the direct result rides the same display overlay",
            direct.contains("FlroneBridge.noteDisplayLatency(profileId, latency)"),
        )
        assertTrue(
            "an expired direct run stops the core tests instead of leaving them unwatched",
            direct.contains("CoreInstance.stopTests()"),
        )

        val runner = source("src/main/java/io/nekohasekai/sagernet/bg/test/UrlTestRunner.kt")
        val measure = runner.substringAfter("internal suspend fun measureCurrent")
            .substringBefore("/**\n * Whether a live URL result")
        TestSource.bounded(measure, runner, "UrlTestRunner.measureCurrent")
        assertTrue(
            "cross-talk with a concurrent session is prevented at the tag level",
            measure.contains("TestTags.holding(listOf(TestTags.CURRENT))"),
        )
        assertTrue(
            "the storing path keeps its one retry; only the display run is single-attempt",
            measure.contains("val attempts = if (singleAttempt) 1 else 2"),
        )
    }

    @Test
    fun `the stats bar's current test keeps the show-only default`() {
        val client = source("src/main/java/io/nekohasekai/sagernet/ui/test/TestSessionClient.kt")
        val startCurrent = client.substringAfter("fun startCurrent").substringBefore("fun stop")
        TestSource.bounded(startCurrent, client, "TestSessionClient.startCurrent")
        assertTrue(
            "startCurrent must keep testing the running connection",
            startCurrent.contains("testCurrent = true,"),
        )
        assertFalse(
            "startCurrent must not opt into storing the stats bar's result",
            startCurrent.contains("persistCurrentResult"),
        )
    }

    private fun source(path: String): String = TestSource.text(path)
}
