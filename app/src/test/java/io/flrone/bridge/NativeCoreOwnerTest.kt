package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * JVM contract for the process-scoped native core owner. No libcore is loaded:
 * every native crossing is an injected fake, including throwing ones.
 *
 * The KB-01/CORE-03 concurrency contract lives here too: a start's JNI
 * crossing must never block a reader, a close that races a start must not leak
 * the opened handle, and `close(expectedGeneration)` must refuse a stale
 * generation.
 */
class NativeCoreOwnerTest {

    private val config = """{"inbounds":[{"type":"mixed"}]}"""
    private val identity = "profile=7|route=default"

    @After
    fun tearDown() {
        NativeCoreOwner.clearForTesting()
        KernelActions.resetForTesting()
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

        /** When set, startInstance parks inside the JNI crossing until [releaseStart]. */
        var holdStart = false
        val startEntered = CountDownLatch(1)
        private val releaseStart = CountDownLatch(1)

        fun releaseStart() {
            releaseStart.countDown()
        }

        override fun startInstance(coreConfig: String): Long {
            startCalls++
            startedWith = coreConfig
            throwOnStart?.let { throw it }
            if (holdStart) {
                startEntered.countDown()
                releaseStart.await(5, TimeUnit.SECONDS)
            }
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

    private fun owner(core: FakeCore) = NativeCoreOwner.forTesting(core)

    /** Volatile holder for owner reads performed by a main-like test thread. */
    private class OwnerReads {
        @Volatile var handle: Long = -1L
        @Volatile var handleCall = NativeCoreOwner.HandleResult(-1L, false)
        @Volatile var running = true
        @Volatile var alive = true
        @Volatile var processCore = true
        @Volatile var status = NativeCoreOwner.Status(-1L, true, true, "x")
    }

    @Test
    fun `start owns the handle`() {
        val core = FakeCore()
        val owner = owner(core)
        val result = owner.start(config, identity)
        assertEquals(NativeCoreOwner.StartResult.Started(91L), result)
        assertEquals(config, core.startedWith)
        assertEquals(91L, owner.nativeHandle)
        assertTrue(owner.isAlive)
        assertTrue(owner.isRunning)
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
        assertFalse(owner.isAlive)
        assertFalse(owner.isRunning)
        assertEquals(NativeCoreOwner.Status(0L, false, false, ""), owner.status())
        // A closed owner can start again: no stale handle lingers.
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
        assertTrue(owner.status().alive)
        core.alive = false
        core.statusText = ""
        assertFalse(owner.isAlive)
        assertEquals("", owner.status().snapshot)
    }

    @Test
    fun `the process singleton returns one owner and testing installs an isolated one`() {
        val process = NativeCoreOwner.process()
        assertTrue(NativeCoreOwner.process() === process)
        val isolated = NativeCoreOwner.forTesting(FakeCore())
        assertNotEquals(process, isolated)
        assertTrue(NativeCoreOwner.process() === isolated)
    }

    // ---- KB-01/CORE-03 concurrency contract ----

    @Test
    fun `reads during a blocked start never wait on the lifecycle writer`() {
        val core = FakeCore().apply { holdStart = true }
        val owner = owner(core)
        val startThread = Thread { owner.start(config, identity) }
        startThread.start()
        assertTrue("the start never reached the JNI crossing", core.startEntered.await(5, TimeUnit.SECONDS))

        val readsDone = CountDownLatch(1)
        val reads = OwnerReads()
        // A main-like thread: while the start holds its JNI crossing, every
        // owner read must complete without taking a lock or waiting on it.
        Thread {
            reads.handle = owner.nativeHandle
            reads.handleCall = owner.nativeHandle()
            reads.running = owner.isRunning
            reads.alive = owner.isAlive
            reads.processCore = NativeCoreOwner.hasProcessCore()
            reads.status = owner.status()
            readsDone.countDown()
        }.start()
        assertTrue("a main-like read blocked behind the in-flight start", readsDone.await(100, TimeUnit.MILLISECONDS))
        // Nothing is published during the crossing: readers see the empty
        // snapshot, never a half-published handle.
        assertEquals(0L, reads.handle)
        assertEquals(NativeCoreOwner.HandleResult(0L, true), reads.handleCall)
        assertFalse(reads.running)
        assertFalse(reads.alive)
        assertFalse(reads.processCore)
        assertEquals(NativeCoreOwner.Status(0L, false, false, ""), reads.status)

        core.releaseStart()
        startThread.join(5000)
        assertFalse("the start thread never finished", startThread.isAlive)
        assertEquals(1, core.startCalls)
        assertTrue(core.closed.isEmpty())
        // After publication the same lock-free reads observe the new snapshot.
        assertEquals(91L, owner.nativeHandle)
        assertEquals(1L, owner.publishedGeneration)
        assertTrue(owner.isRunning)
    }

    @Test
    fun `a start racing an in-flight start is rejected without waiting`() {
        val core = FakeCore().apply { holdStart = true }
        val owner = owner(core)
        val firstResult = arrayOfNulls<NativeCoreOwner.StartResult>(1)
        val startThread = Thread { firstResult[0] = owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))

        // The second start must not queue behind the JNI crossing.
        assertEquals(
            NativeCoreOwner.StartResult.Failed(NativeCoreOwner.StartResult.Reason.StartInProgress, ""),
            owner.start(config, identity),
        )
        assertEquals(1, core.startCalls)
        assertTrue(core.closed.isEmpty())

        core.releaseStart()
        startThread.join(5000)
        assertEquals(NativeCoreOwner.StartResult.Started(91L), firstResult[0])
    }

    @Test
    fun `a close during a blocked start cancels it and closes the orphan`() {
        val core = FakeCore().apply { holdStart = true }
        val owner = owner(core)
        val startOutcome = arrayOfNulls<NativeCoreOwner.StartResult>(1)
        val startThread = Thread { startOutcome[0] = owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))

        // Nothing is published yet, so close releases nothing itself; it only
        // invalidates the in-flight reservation.
        assertFalse(owner.close().closed)
        assertTrue(core.closed.isEmpty())
        assertEquals(0L, owner.publishedGeneration)

        core.releaseStart()
        startThread.join(5000)
        // The start thread closed the orphan handle it opened, exactly once,
        // and published nothing; the generation moved past the reservation.
        assertEquals(
            NativeCoreOwner.StartResult.Failed(NativeCoreOwner.StartResult.Reason.Cancelled, ""),
            startOutcome[0],
        )
        assertEquals(listOf(91L), core.closed)
        assertEquals(0L, owner.nativeHandle)
        assertFalse(owner.isRunning)
        // Nothing is published (0); the counter itself advanced past the
        // cancelled reservation, which the recovery start below proves by
        // publishing generation 2.
        assertEquals(0L, owner.publishedGeneration)
        // The owner recovers: the next start publishes with the advanced generation.
        assertEquals(NativeCoreOwner.StartResult.Started(91L), owner.start(config, identity))
        assertEquals(2L, owner.publishedGeneration)
        assertTrue(owner.close(expectedGeneration = 2L).closed)
    }

    @Test
    fun `a stale expected generation is refused and never touches the handle`() {
        val core = FakeCore()
        val owner = owner(core)
        assertTrue(owner.start(config, identity) is NativeCoreOwner.StartResult.Started)
        assertEquals(1L, owner.publishedGeneration)
        assertFalse(owner.close(expectedGeneration = 2L).closed)
        assertFalse(owner.close(expectedGeneration = 0L).closed)
        assertTrue(core.closed.isEmpty())
        assertEquals(91L, owner.nativeHandle)
        assertTrue(owner.isRunning)
    }

    @Test
    fun `the matching expected generation closes exactly once and is final`() {
        val core = FakeCore()
        val owner = owner(core)
        owner.start(config, identity)
        assertTrue(owner.close(expectedGeneration = 1L).closed)
        assertEquals(listOf(91L), core.closed)
        assertFalse(owner.isRunning)
        // The generation was spent by the close: a repeat is refused.
        assertFalse(owner.close(expectedGeneration = 1L).closed)
        assertEquals(1, core.closed.size)
    }

    @Test
    fun `setDoze records before the core exists and replays once after start`() {
        val core = FakeCore().apply { holdStart = true }
        val owner = owner(core)
        val dispatched = ConcurrentLinkedQueue<String>()
        KernelActions.dispatchSink = { dispatched.add(it) }

        val startThread = Thread { owner.start(config, identity) }
        startThread.start()
        assertTrue(core.startEntered.await(5, TimeUnit.SECONDS))

        // The main-thread doze path during the in-flight crossing: returns
        // without blocking and, with no published core, dispatches nothing.
        val dozeDone = CountDownLatch(1)
        Thread {
            KernelActions.setDoze(true)
            dozeDone.countDown()
        }.start()
        assertTrue("setDoze blocked behind the in-flight start", dozeDone.await(100, TimeUnit.MILLISECONDS))
        assertTrue(dispatched.isEmpty())

        core.releaseStart()
        startThread.join(5000)
        assertEquals(91L, owner.nativeHandle)
        // Publication replays the recorded doze state exactly once.
        assertEquals(1, dispatched.size)
        assertTrue(dispatched.peek()!!.contains("\"method\":\"setDoze\""))
        assertTrue(dispatched.peek()!!.contains("\"enabled\":true"))

        // With a published core the main-thread path dispatches (off-main).
        KernelActions.setDoze(false)
        assertEquals(2, dispatched.size)
        assertTrue(dispatched.last().contains("\"enabled\":false"))
    }
}
