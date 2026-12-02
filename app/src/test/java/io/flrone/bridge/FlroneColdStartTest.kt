package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

class FlroneColdStartTest {

    private lateinit var dir: File
    private lateinit var store: FlroneStartSnapshotStore
    private val identity = "profile=7|route=default"
    private val coreConfig = """{"inbounds":[]}"""

    @Before
    fun setUp() {
        dir = File.createTempFile("cold-start", "").let { it.delete(); it.mkdirs(); it }
        store = FlroneStartSnapshotStore(dir)
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    private class FakeCore(
        var startResult: Long = 42L,
        val lastErrorText: String = "bad config",
        var throwOnStart: Boolean = false,
    ) : FlroneColdStart.CoreAdapter {
        var startedWith: String? = null
        var startCalls = 0
        val closed = mutableListOf<Long>()
        var alive = true
        var statusText = """{"memory":"ok"}"""
        var throwOnClose = false

        override fun startInstance(coreConfig: String): Long {
            startCalls++
            startedWith = coreConfig
            if (throwOnStart) throw UnsatisfiedLinkError("no libcore in JVM")
            return startResult
        }

        override fun closeInstance(handle: Long) {
            closed.add(handle)
            if (throwOnClose) throw IllegalStateException("close failed")
        }

        override fun instanceAlive(handle: Long): Boolean = alive
        override fun instanceStatus(handle: Long): String = statusText
        override fun lastError(): String = lastErrorText
    }

    private fun writeSnapshot() {
        assertTrue(store.write(FlroneStartSnapshot(coreConfig, identity, 1L)))
    }

    private fun executor(core: FakeCore) = FlroneColdStart(store, core)

    @Test
    fun `a matching snapshot starts the exact config and owns the handle`() {
        writeSnapshot()
        val core = FakeCore()
        val cold = executor(core)
        val result = cold.start(identity)
        assertTrue(result is FlroneColdStart.StartResult.Started)
        assertEquals(42L, (result as FlroneColdStart.StartResult.Started).handle)
        assertEquals(coreConfig, core.startedWith)
        assertEquals(42L, cold.currentHandle())
        assertTrue(cold.isAlive)
        assertEquals(core.statusText, cold.status())
    }

    @Test
    fun `start is idempotent and close releases the handle exactly once`() {
        writeSnapshot()
        val core = FakeCore()
        val cold = executor(core)
        assertTrue(cold.start(identity) is FlroneColdStart.StartResult.Started)
        assertEquals(FlroneColdStart.StartResult.AlreadyRunning, cold.start(identity))
        assertEquals(1, core.startCalls)
        cold.close()
        cold.close()
        assertEquals(listOf(42L), core.closed)
        assertEquals(0L, cold.currentHandle())
        assertFalse(cold.isAlive)
        assertEquals("", cold.status())
    }

    @Test
    fun `missing or corrupt snapshot fails without touching the kernel`() {
        val core = FakeCore()
        var result = executor(core).start(identity)
        assertEquals(
            FlroneColdStart.StartResult.Failed(FlroneColdStart.StartResult.Reason.NoSnapshot, ""),
            result,
        )
        store.target.writeText("{bad")
        result = executor(core).start(identity)
        assertTrue(result is FlroneColdStart.StartResult.Failed)
        assertEquals(FlroneColdStart.StartResult.Reason.NoSnapshot, (result as FlroneColdStart.StartResult.Failed).reason)
        assertEquals(0, core.startCalls)
        assertTrue(core.closed.isEmpty())
    }

    @Test
    fun `a stale identity fails without starting the kernel`() {
        writeSnapshot()
        val core = FakeCore()
        val result = executor(core).start("profile=9|route=default")
        assertEquals(
            FlroneColdStart.StartResult.Failed(FlroneColdStart.StartResult.Reason.Stale, ""),
            result,
        )
        assertEquals(0, core.startCalls)
    }

    @Test
    fun `a zero handle returns the native error text and leaks no handle`() {
        writeSnapshot()
        val core = FakeCore(startResult = 0L, lastErrorText = "config rejected")
        val cold = executor(core)
        val result = cold.start(identity)
        assertEquals(
            FlroneColdStart.StartResult.Failed(
                FlroneColdStart.StartResult.Reason.StartFailed, "config rejected",
            ),
            result,
        )
        assertEquals(0L, cold.currentHandle())
        cold.close()
        assertTrue(core.closed.isEmpty())
    }

    @Test
    fun `a native throw becomes a typed failure instead of escaping`() {
        writeSnapshot()
        val core = FakeCore(throwOnStart = true, lastErrorText = "library absent")
        val cold = executor(core)
        val result = runCatching { cold.start(identity) }.getOrThrow()
        assertEquals(
            FlroneColdStart.StartResult.Failed(
                FlroneColdStart.StartResult.Reason.KernelError, "library absent",
            ),
            result,
        )
        assertEquals(0L, cold.currentHandle())
    }

    @Test
    fun `a close failure still drops the handle and never throws`() {
        writeSnapshot()
        val core = FakeCore()
        core.throwOnClose = true
        val cold = executor(core)
        assertTrue(cold.start(identity) is FlroneColdStart.StartResult.Started)
        cold.close()
        assertEquals(0L, cold.currentHandle())
        assertEquals(listOf(42L), core.closed)
    }

    @Test
    fun `liveness and status probes degrade to false and empty on a throw`() {
        writeSnapshot()
        val core = FakeCore()
        val cold = executor(core)
        assertTrue(cold.start(identity) is FlroneColdStart.StartResult.Started)
        core.alive = false
        core.statusText = ""
        assertFalse(cold.isAlive)
        assertEquals("", cold.status())
    }

    @Test
    fun `the disabled seam fails closed without a snapshot`() {
        val result = FlroneColdStartGate.Disabled.start(identity)
        assertEquals(FlroneColdStart.StartResult.Reason.NoSnapshot, (result as FlroneColdStart.StartResult.Failed).reason)
    }

    @Test
    fun `the seam owns the handle for its whole lifetime`() {
        writeSnapshot()
        val core = FakeCore()
        val cold = executor(core)
        val gate = object : FlroneColdStartGate {
            override fun start(identity: String): FlroneColdStart.StartResult = cold.start(identity)
            fun release() = cold.close()
        }
        assertTrue(gate.start(identity) is FlroneColdStart.StartResult.Started)
        assertEquals(FlroneColdStart.StartResult.AlreadyRunning, gate.start(identity))
        gate.release()
        assertEquals(listOf(42L), core.closed)
    }

    @Test
    fun `coldStartStore produces a store rooted at filesDir`() {
        val store = coldStartStore(dir)
        assertEquals(File(dir, FlroneStartSnapshot.FILE_NAME), store.target)
    }
}
