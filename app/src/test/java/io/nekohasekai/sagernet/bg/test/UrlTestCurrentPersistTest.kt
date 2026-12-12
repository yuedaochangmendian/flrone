package io.nekohasekai.sagernet.bg.test

import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneCommands
import io.flrone.bridge.SelectionMirror
import io.flrone.testing.TestSeams
import io.flrone.testing.TestSource
import io.nekohasekai.sagernet.bg.BaseService
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.SettingsJsonStore
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.rules.TemporaryFolder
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

    @get:Rule val seams = TestSeams()
    @get:Rule val files = TemporaryFolder()
    private val initialState = DataStore.serviceState

    private fun connect(id: Long = 7L) {
        SettingsJsonStore.logger = { _, _ -> }
        SettingsJsonStore.directory = files.newFolder()
        SelectionMirror.write(id)
        DataStore.serviceState = BaseService.State.Connected
    }

    @After
    fun restore() {
        DataStore.serviceState = initialState
        FlroneBridge.clearDisplayLatency()
    }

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
            commands.contains("persistCurrentResult = live,"),
        )

        val session = source("src/main/java/io/nekohasekai/sagernet/bg/test/TestSession.kt")
        assertTrue(
            "runCurrent must hand the spec's store choice to the URL runner",
            session.contains("UrlTestRunner(this).runCurrent(runningId, persist = spec.persistCurrentResult)"),
        )
    }

    @Test
    fun `the display run pushes its result without a document write or catalog reload`() = runBlocking {
        connect()
        val revision = FlroneBridge.catalogRevision
        assertTrue(FlroneCommands.displayCurrentAwait(listOf(7L)) { ProbeResult(it, latency = 85) })
        val display = FlroneBridge.state.value.dashboard.displayLatency!!
        assertEquals(7L, display.first)
        assertEquals(85, display.second.first)
        assertEquals(revision, FlroneBridge.catalogRevision)
        assertEquals(8_000, FlroneCommands.DISPLAY_TEST_TIMEOUT_MS)
    }

    @Test
    fun `a failed display attempt never paints over a working stored verdict`() = runBlocking {
        connect()
        for (outcome in listOf(
            ProbeResult(7L, error = "timeout"), ProbeResult(7L, latency = 85, measured = false),
            ProbeResult(7L, error = ERROR_ABORTED), ProbeResult(7L, latency = 0),
        )) {
            FlroneCommands.displayCurrentAwait(listOf(7L)) { outcome }
            assertNull(FlroneBridge.state.value.dashboard.displayLatency)
        }
        FlroneCommands.displayCurrentAwait(listOf(7L)) { ProbeResult(it, error = "timeout", connectOnly = true) }
        assertEquals(-2, FlroneBridge.state.value.dashboard.displayLatency!!.second.first)
    }

    @Test
    fun `the live display run measures outside the engine's session mutex`() = runBlocking {
        connect()
        // A missing/ambiguous id or mismatched exit must return before any tag lookup,
        // probe box, session, notification, document write or group cleanup.
        for (ids in listOf(emptyList(), listOf(0L), listOf(8L), listOf(7L, 8L))) {
            assertFalse(FlroneCommands.testNodeAwait("group", ids, display = true))
        }
        DataStore.serviceState = BaseService.State.Connecting
        assertFalse(FlroneCommands.testNodeAwait("group", listOf(7L), display = true))
        val commands = source("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        val direct = commands.substringAfter("internal suspend fun displayCurrentAwait").substringBefore("suspend fun selectProfileAwait")
        TestSource.bounded(direct, commands, "FlroneCommands.displayCurrentAwait")
        assertTrue(direct.contains("singleAttempt = true") && direct.contains("TestTags::awaitDisplay"))
        assertFalse(direct.contains("TestSessionClient") || direct.contains("stopTests()"))
    }

    @Test
    fun `a result cannot follow a stop or a round trip to another node`() = runBlocking {
        connect()
        FlroneCommands.displayCurrentAwait(listOf(7L)) {
            SelectionMirror.write(8L)
            SelectionMirror.write(7L)
            ProbeResult(it, latency = 100)
        }
        assertNull(FlroneBridge.state.value.dashboard.displayLatency)
        FlroneCommands.displayCurrentAwait(listOf(7L)) {
            DataStore.serviceState = BaseService.State.Stopping
            ProbeResult(it, latency = 90)
        }
        assertNull(FlroneBridge.state.value.dashboard.displayLatency)
    }

    @Test
    fun `abandoning a display wait keeps the tags until the core really ends`() = runBlocking<Unit> {
        lateinit var finish: () -> Unit
        val display = async(start = CoroutineStart.UNDISPATCHED) {
            TestTags.awaitDisplay { finish = it }
        }
        display.cancelAndJoin()
        val manual = async(start = CoroutineStart.UNDISPATCHED) {
            TestTags.holding(listOf("proxy")) { 42 }
        }
        try {
            assertFalse(manual.isCompleted)
            // A second display request, cancelled in the queue, cannot steal or free either tag.
            val waiting = async(start = CoroutineStart.UNDISPATCHED) {
                TestTags.awaitDisplay { error("started after cancellation") }
            }
            waiting.cancelAndJoin()
            assertFalse(manual.isCompleted)
        } finally {
            finish()
        }
        assertEquals(42, withTimeout(2_000) { manual.await() })
    }

    @Test
    fun `a synchronous core start failure releases the live tags`() = runBlocking<Unit> {
        val failure = runCatching { TestTags.awaitDisplay { error("no running instance") } }
        assertEquals("no running instance", failure.exceptionOrNull()?.message)
        withTimeout(2_000) { TestTags.awaitDisplay { done -> done() } }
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
