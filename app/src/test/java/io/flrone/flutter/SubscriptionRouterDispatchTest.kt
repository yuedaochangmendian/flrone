package io.flrone.flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.nio.ByteBuffer
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * KB-11: one dispatch always settles the caller's [MethodChannel.Result].
 *
 * The router's fire-and-forget commands (the ones whose success only means
 * "delivered and enqueued") used to claim the reply gate on the first
 * `notImplemented` and never answer: a handler that installed a moment later
 * left the caller waiting forever (and an `awaitReply` command was failed even
 * though the retry delivered it). The router's channel invocation is injected
 * here — a real reply envelope needs the Flutter engine's native codec — so the
 * delivery/retry/timeout contract runs without an engine or a device.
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

    private class RecordingResult : MethodChannel.Result {
        private val settled = CountDownLatch(1)

        @Volatile
        var successValue: Any? = null

        @Volatile
        var errorCode: String? = null

        @Volatile
        var errorMessage: String? = null

        @Volatile
        var answers = 0

        override fun success(result: Any?) {
            successValue = result
            answers++
            settled.countDown()
        }

        override fun error(code: String, message: String?, details: Any?) {
            errorCode = code
            errorMessage = message
            answers++
            settled.countDown()
        }

        override fun notImplemented() {
            answers++
            settled.countDown()
        }

        fun await(): Boolean = settled.await(5, TimeUnit.SECONDS)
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
        SubscriptionRouter.uiAttachTimeoutMs = 500
        attempts.set(0)
    }

    @After
    fun tearDown() {
        SubscriptionRouter.uiChannel = null
        SubscriptionRouter.runOnMain = originalRunOnMain
        SubscriptionRouter.invokeChannel = originalInvokeChannel
        SubscriptionRouter.uiAttachTimeoutMs = 2_000
    }

    /**
     * Attaches the router to a fake channel whose attempts answer from
     * [answers] in order; once the script is exhausted every attempt answers
     * `notImplemented` (the Dart handler has not been installed).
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
    fun `a fire-and-forget command whose handler never installs still answers its result`() {
        script() // every attempt comes back notImplemented
        val result = RecordingResult()

        SubscriptionRouter.dispatch(result, "subscription.refresh", mapOf("gid" to 1L), awaitReply = false)

        assertTrue("the caller's Result was never answered (KB-11)", result.await())
        assertEquals("failed", result.errorCode)
        assertTrue(
            "the timeout must name the delivery failure: ${result.errorMessage}",
            result.errorMessage.orEmpty().contains("did not come up"),
        )
        assertEquals("the Result must settle exactly once", 1, result.answers)
        assertTrue("the bounded window must actually retry: ${attempts.get()}", attempts.get() > 1)
    }

    @Test
    fun `a fire-and-forget command delivered on a retry answers success`() {
        script({ it.notImplemented() }, { it.success(null) })
        val result = RecordingResult()

        SubscriptionRouter.dispatch(result, "subscription.refresh", emptyMap(), awaitReply = false)

        assertTrue("the late delivery did not answer the caller", result.await())
        assertNull(
            "a delivered command must not report the handler miss: ${result.errorMessage}",
            result.errorCode,
        )
        assertEquals(1, result.answers)
    }

    @Test
    fun `an awaitReply command delivered on a retry waits for the reply`() {
        script({ it.notImplemented() }, { it.success(mapOf("ok" to true, "gids" to listOf(1L))) })
        val result = RecordingResult()

        SubscriptionRouter.dispatch(result, "subscription.refreshMany", emptyMap(), awaitReply = true)

        assertTrue("the reply did not settle the caller", result.await())
        assertNull(
            "awaitReply must not fail on the first handler miss: ${result.errorMessage}",
            result.errorCode,
        )
        assertEquals(mapOf("ok" to true, "gids" to listOf(1L)), result.successValue)
    }

    @Test
    fun `an engine change between the channel read and the delivery answers an error`() {
        script({ it.success(null) })
        // The seam simulates the UI engine being replaced after `dispatch`
        // read the channel but before the main-thread post ran.
        SubscriptionRouter.runOnMain = { block ->
            SubscriptionRouter.uiChannel = null
            block()
        }
        val result = RecordingResult()

        SubscriptionRouter.dispatch(result, "subscription.refresh", emptyMap(), awaitReply = false)

        assertTrue("the stale-channel Result was never answered", result.await())
        assertEquals("failed", result.errorCode)
        assertTrue(
            "the error must name the owner change: ${result.errorMessage}",
            result.errorMessage.orEmpty().contains("UI engine changed"),
        )
        assertEquals("nothing may be delivered to a stale engine", 0, attempts.get())
    }
}
