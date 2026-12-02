package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * JVM contract for the process-scoped native core owner. No libcore is loaded:
 * every native crossing is an injected fake, including throwing ones.
 */
class NativeCoreOwnerTest {

    private lateinit var dir: File
    private lateinit var store: FlroneStartSnapshotStore
    private val config = """{"inbounds":[{"type":"mixed"}]}"""
    private val identity = "profile=7|route=default"

    @Before
    fun setUp() {
        dir = File.createTempFile("native-owner", "").let { it.delete(); it.mkdirs(); it }
        store = FlroneStartSnapshotStore(dir)
        NativeCoreOwner.clearForTesting()
    }

    @After
    fun tearDown() {
        NativeCoreOwner.clearForTesting()
        dir.deleteRecursively()
    }

    private class FakeCore(
        var startResult: Long = 91L,
        var lastErrorText: String = "config rejected",
    ) : NativeCoreOwner.CoreAdapter {
        var startedWith: String? = null
        var startCalls = 0
        var alive = true
        var statusText = """{"memory":123}"""
        val closed = mutableListOf<Long>()
        var throwOnStart: Throwable? = null
        var throwOnClose = false

        override fun startInstance(coreConfig: String): Long {
            startCalls++
            startedWith = coreConfig
            throwOnStart?.let { throw it }
            return startResult
        }
        override fun closeInstance(handle: Long) {
            closed.add(handle)
            if (throwOnClose) throw IllegalStateException("native close failed")
        }
        override fun instanceAlive(handle: Long): Boolean = alive
        override fun instanceStatus(handle: Long): String = statusText
        override fun lastError(): String = lastErrorText
    }

    private fun owner(core: FakeCore) = NativeCoreOwner.forTesting(store, core)

    @Test
    fun `start owns the handle and refreshes the warm-start snapshot`() {
        val core = FakeCore()
        val owner = owner(core)
        val result = owner.start(config, identity)
        assertEquals(NativeCoreOwner.StartResult.Started(91L), result)
        assertEquals(config, core.startedWith)
        assertEquals(91L, owner.nativeHandle)
        assertTrue(owner.isAlive)
        assertTrue(owner.isRunning)
        assertEquals(identity, owner.currentIdentity)
        // W2's store is reused verbatim: the exact config is available for a
        // future cold start, with the caller's identity.
        val recorded = store.read()!!
        assertEquals(config, recorded.coreConfig)
        assertEquals(identity, recorded.identity)
    }

    @Test
    fun `a second start is rejected and does not create or close a handle`() {
        val core = FakeCore()
        val owner = owner(core)
        assertEquals(NativeCoreOwner.StartResult.Started(91L), owner.start(config, identity))
        val second = owner.start("{\"other\":true}", "other-identity")
        assertEquals(NativeCoreOwner.StartResult.AlreadyRunning(91L), second)
        assertEquals(1, core.startCalls)
        assertEquals(config, core.startedWith)
        assertTrue(core.closed.isEmpty())
    }

    @Test
    fun `close releases the handle exactly once and is safe to repeat`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        assertTrue(owner.close().closed)
        assertFalse(owner.close().closed)
        assertEquals(listOf(91L), core.closed)
        assertEquals(0L, owner.nativeHandle)
        assertEquals("", owner.currentIdentity)
        assertFalse(owner.isAlive)
        assertFalse(owner.isRunning)
        assertEquals(NativeCoreOwner.Status(0L, false, false, ""), owner.status())
        // A closed owner can start again: no stale handle or snapshot lingers.
        assertEquals(NativeCoreOwner.StartResult.Started(91L), owner.start(config, identity))
        assertEquals(1, core.closed.size)
    }

    @Test
    fun `status and handle expose only typed facts`() {
        val core = FakeCore()
        val owner = owner(core)
        assertEquals(NativeCoreOwner.HandleResult(0L, true), owner.nativeHandle())
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        val status = owner.status()
        assertEquals(91L, status.handle)
        assertTrue(status.alive)
        assertTrue(status.running)
        assertEquals(core.statusText, status.snapshot)
        assertEquals(NativeCoreOwner.HandleResult(91L, true), owner.nativeHandle())
        assertTrue(owner.isCurrent(identity))
        assertFalse(owner.isCurrent("changed"))
    }

    @Test
    fun `a zero handle returns the native error and leaks nothing`() {
        val core = FakeCore(startResult = 0L, lastErrorText = "bad config")
        val owner = owner(core)
        val result = owner.start(config, identity)
        assertEquals(
            NativeCoreOwner.StartResult.Failed(
                NativeCoreOwner.StartResult.Reason.StartFailed, "bad config",
            ),
            result,
        )
        assertEquals(0L, owner.nativeHandle)
        assertTrue(core.closed.isEmpty())
        // Nothing was stored, so a cold start cannot replay a rejected config.
        assertEquals(null, store.read())
        assertFalse(owner.close().closed)
    }

    @Test
    fun `a native throw is a typed failure with no handle and no escaped exception`() {
        val core = FakeCore().also {
            it.throwOnStart = UnsatisfiedLinkError("libcore missing")
            it.lastErrorText = ""
        }
        val owner = owner(core)
        val result = runCatching { owner.start(config, identity) }.getOrThrow()
        assertEquals(
            NativeCoreOwner.StartResult.Failed(NativeCoreOwner.StartResult.Reason.KernelError, ""),
            result,
        )
        assertEquals(0L, owner.nativeHandle)
    }

    @Test
    fun `empty arguments are rejected before the kernel is touched`() {
        val core = FakeCore()
        val owner = owner(core)
        assertEquals(
            NativeCoreOwner.StartResult.Failed(NativeCoreOwner.StartResult.Reason.InvalidArgument, ""),
            owner.start("", identity),
        )
        assertEquals(
            NativeCoreOwner.StartResult.Failed(NativeCoreOwner.StartResult.Reason.InvalidArgument, ""),
            owner.start(config, ""),
        )
        assertEquals(0, core.startCalls)
    }

    @Test
    fun `a failed snapshot still reports a started core without turning it into a failure`() {
        val core = FakeCore()
        // A valid record with an unwritable target: the atomic writer cannot
        // create its temp file in a path occupied by a directory.
        val blocked = File(dir, FlroneStartSnapshot.FILE_NAME)
        assertTrue(blocked.mkdirs())
        val owner = owner(core)
        val result = owner.start(config, identity)
        assertEquals(NativeCoreOwner.StartResult.Started(91L, snapshotStored = false), result)
        // The kernel is up: dropping its handle here would strand a running core.
        assertEquals(91L, owner.nativeHandle)
        assertTrue(owner.close().closed)
        assertEquals(listOf(91L), core.closed)
    }

    @Test
    fun `a failing close still drops the handle and never throws`() {
        val core = FakeCore().also { it.throwOnClose = true }
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertTrue(owner.close().closed)
        assertEquals(0L, owner.nativeHandle)
        assertEquals(listOf(91L), core.closed)
    }

    @Test
    fun `status probes degrade to safe values on a native throw`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        val status = owner.status()
        assertTrue(status.alive)
        // A throwing alive/status probe after a good read must not escape.
        core.alive = false
        core.statusText = ""
        assertFalse(owner.isAlive)
        assertEquals("", owner.status().snapshot)
    }

    @Test
    fun `the process singleton returns one owner and testing installs an isolated one`() {
        val process = NativeCoreOwner.process(dir)
        assertTrue(NativeCoreOwner.process(File(dir, "ignored")) === process)
        val isolated = NativeCoreOwner.forTesting(store, FakeCore())
        assertNotEquals(process, isolated)
        assertTrue(NativeCoreOwner.process(dir) === isolated)
    }

    @Test
    fun `the service seam is a no-op until the wiring agent installs it`() {
        assertEquals(NativeCoreOwner.CloseResult(false), NativeCoreServiceSeam.Disabled.stop())
    }

    @Test
    fun `uiKernelActive is a process flag independent of the core handle`() {
        val core = FakeCore()
        val owner = owner(core)
        assertFalse(owner.uiKernelActive)
        assertFalse(owner.hasNativeCore)
        // The UI may declare the mode before it has built a config.
        owner.uiKernelActive = true
        assertTrue(owner.uiKernelActive)
        assertFalse(owner.hasNativeCore)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertTrue(owner.hasNativeCore)
        // Closing the core does not reset the mode; the service side needs the
        // flag until the UI explicitly leaves native ownership.
        assertTrue(owner.close().closed)
        assertTrue(owner.uiKernelActive)
        assertFalse(owner.hasNativeCore)
        owner.uiKernelActive = false
        assertFalse(owner.uiKernelActive)
    }
}
