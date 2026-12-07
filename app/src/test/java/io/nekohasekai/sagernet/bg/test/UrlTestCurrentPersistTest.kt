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
            "groups.test must start the card/group session and await it",
            bridge.contains("result.respond { FlroneCommands.testNodeAwait(tag, profileIds) }"),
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
            "the proxy page's live test asks for its result to be stored",
            commands.contains("persistCurrentResult = live,"),
        )

        val session = source("src/main/java/io/nekohasekai/sagernet/bg/test/TestSession.kt")
        assertTrue(
            "runCurrent must hand the spec's choice to the URL runner",
            session.contains("UrlTestRunner(this).runCurrent(runningId, persist = spec.persistCurrentResult)"),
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
