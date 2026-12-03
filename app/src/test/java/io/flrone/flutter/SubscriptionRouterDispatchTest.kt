package io.flrone.flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.runBlocking
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger

/**
 * The router's live entry points: `dispatchSuspend` / `dispatchSuspendAwait`.
 *
 * KB-11 used to be pinned through the now-deleted `dispatch(result, …)` API (the
 * old service engine's MethodChannel entry, which had no production caller). The
 * Kotlin callers speak the suspending pair instead, so the delivery contract is
 * pinned here: no engine fails loudly, a late handler install is retried rather
 * than surfaced as "not installed", each attempt settles its continuation at
 * most once, and an engine swap between the channel read and the invoke is an
 * error — never a silent retarget onto a dead messenger.
 *
 * The channel invocation is injected ([SubscriptionRouter.invokeChannel]): a real
 * reply envelope would run through the Flutter codec's `android.util.Log`, which
 * a JVM unit test does not mock. The scripted callbacks drive the same `Result`
 * shape the codec would.
 */
class SubscriptionRouterDispatchTest {

    private class NoopMessenger : BinaryMessenger {
        override fun send(channel: String, message: ByteBuffer?) = Unit

        override fun send(
            channel: String,
            message: ByteBuffer?,
            callback: BinaryMessenger.BinaryReply?,
        ) = Unit

        override fun setMessageHandler(
            channel: String,
            handler: BinaryMessenger.BinaryMessageHandler?,
        ) = Unit
    }

    private val channel = MethodChannel(NoopMessenger(), "test-subscriptions")
    private val attempts = AtomicInteger()
    private lateinit var originalRunOnMain: (() -> Unit) -> Unit
    private lateinit var originalInvokeChannel: (MethodChannel, String, Any?, MethodChannel.Result) -> Unit

    @Before
    fun setUp() {
        originalRunOnMain = SubscriptionRouter.runOnMain
        originalInvokeChannel = SubscriptionRouter.invokeChannel
        // JVM tests have no main looper: run the hop inline.
        SubscriptionRouter.runOnMain = { it() }
        SubscriptionRouter.uiChannel = null
        attempts.set(0)
    }

    @After
    fun tearDown() {
        SubscriptionRouter.uiChannel = null
        SubscriptionRouter.runOnMain = originalRunOnMain
        SubscriptionRouter.invokeChannel = originalInvokeChannel
    }

    /**
     * Attaches the router to a fake channel whose attempts answer from [answers]
     * in order; once the script is exhausted every attempt answers `notImplemented`
     * (the Dart handler has not been installed).
     */
    private fun script(vararg answers: (MethodChannel.Result) -> Unit) {
        val queue = ArrayDeque(answers.toList())
        SubscriptionRouter.invokeChannel = { _, _, _, callback ->
            attempts.incrementAndGet()
            val answer = queue.removeFirstOrNull() ?: { callback.notImplemented() }
            answer(callback)
        }
        SubscriptionRouter.uiChannel = channel
    }

    @Test
    fun `a fire-and-forget command with no UI engine fails loudly`() {
        val failure = runCatching {
            runBlocking { SubscriptionRouter.dispatchSuspend("subscription.refresh") }
        }.exceptionOrNull()

        assertNotNull("a command with no owner must fail, not report delivery", failure)
        assertTrue(
            "the failure must name the missing engine: ${failure?.message}",
            failure?.message.orEmpty().contains("needs the UI engine, which is not attached"),
        )
    }

    @Test
    fun `an awaitable command with no UI engine fails loudly`() {
        val failure = runCatching {
            runBlocking { SubscriptionRouter.dispatchSuspendAwait("subscription.create", emptyMap()) }
        }.exceptionOrNull()

        assertNotNull("a command with no owner must fail, not report delivery", failure)
        assertTrue(
            "the failure must name the missing engine: ${failure?.message}",
            failure?.message.orEmpty().contains("needs the UI engine, which is not attached"),
        )
    }

    @Test
    fun `a fire-and-forget command delivered through the UI channel returns`() = runBlocking {
        script({ it.success(null) })

        SubscriptionRouter.dispatchSuspend("subscription.refresh", mapOf("gid" to 1L))

        assertEquals("the command must be delivered exactly once", 1, attempts.get())
    }

    @Test
    fun `an awaitable command returns the queue's reply`() = runBlocking {
        val reply = mapOf("ok" to true, "gids" to listOf(1L, 2L))
        script({ it.success(reply) })

        val answer = SubscriptionRouter.dispatchSuspendAwait(
            "subscription.refreshMany",
            mapOf("gids" to listOf(1L, 2L)),
        )

        assertEquals("the queue's reply is the caller's answer", reply, answer)
    }

    @Test
    fun `a handler that installs on a retry is delivered once`() = runBlocking {
        script({ it.notImplemented() }, { it.success(null) })

        SubscriptionRouter.dispatchSuspend("subscription.refresh")

        // First attempt answers `notImplemented`; the retry delivers and returns.
        assertEquals("a late handler install costs one retry", 2, attempts.get())
    }

    @Test
    fun `a delivered error reply fails the suspend call`() {
        script({ it.error("failed", "the queue refused it", null) })

        val failure = runCatching {
            runBlocking { SubscriptionRouter.dispatchSuspend("subscription.refresh") }
        }.exceptionOrNull()

        assertNotNull("an error reply must not be reported as delivery", failure)
        assertTrue(
            "the failure must carry the queue's code and message: ${failure?.message}",
            failure?.message.orEmpty().contains("failed") &&
                failure?.message.orEmpty().contains("the queue refused it"),
        )
    }

    @Test
    fun `a late second callback cannot settle the continuation twice`() = runBlocking {
        script({ result ->
            result.success(null)
            // A misbehaving engine answering twice must not resume the continuation again.
            result.error("late", "late", null)
        })

        SubscriptionRouter.dispatchSuspend("subscription.refresh")

        assertEquals("the command must be delivered exactly once", 1, attempts.get())
    }

    @Test
    fun `an engine change between the channel read and the invoke fails the call`() {
        script({ it.success(null) })
        // The seam simulates the UI engine being replaced after `dispatchSuspend`
        // read the channel but before the main-thread hop ran.
        SubscriptionRouter.runOnMain = { block ->
            SubscriptionRouter.uiChannel = null
            block()
        }

        val failure = runCatching {
            runBlocking { SubscriptionRouter.dispatchSuspend("subscription.refresh") }
        }.exceptionOrNull()

        assertNotNull("the stale-channel call must fail instead of waiting on a dead handler", failure)
        assertTrue(
            "the failure must name the owner change: ${failure?.message}",
            failure?.message.orEmpty().contains("owner changed"),
        )
        assertEquals("nothing may be delivered to a stale engine", 0, attempts.get())
    }
}
