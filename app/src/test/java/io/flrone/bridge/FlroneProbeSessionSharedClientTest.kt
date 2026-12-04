package io.flrone.bridge

import kotlinx.coroutines.CancellationException
import okhttp3.Call
import okhttp3.Callback
import okhttp3.EventListener
import okhttp3.MediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.ForwardingSource
import okio.Timeout
import okio.buffer
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.reflect.KClass

/**
 * The shared probe-client contract (P0-1).
 *
 * Before this change every `dashboard.probe.open` built a private `OkHttpClient`, and `FlroneProbeSession.close()`
 * shut down that client's dispatcher and evicted its pool. Two consequences: no connection/DNS/TLS could ever be
 * reused across sessions, and closing one session made the client unusable for anything else on the same route.
 *
 * These cases pin the fix: one client/pool per route, a session close cancels only its own call, the shared executor
 * survives a session close, and a route move retires the old client while keeping the new one alive.
 */
class FlroneProbeSessionSharedClientTest {

    @After
    fun reset() {
        // Process-wide caches; a shutdown returns them to a clean slate for the next case.
        FlroneEgress.invalidate()
        FlroneEgress.shutdown()
    }

    @Test
    fun `same route hands two sessions one shared client and connection pool`() {
        val first = FlroneEgress.clientFor(direct = false, route = tunnel())!!
        val second = FlroneEgress.clientFor(direct = false, route = tunnel())!!
        assertSame("An unchanged route must reuse one client", first, second)

        val a = FlroneProbeSession(first)
        val b = FlroneProbeSession(second)
        assertSame("Two sessions on one route share the base client", first, a.baseClient)
        assertSame(first, b.baseClient)
        assertSame(
            "Sessions draw their calls from one connection pool",
            a.baseClient.connectionPool,
            b.baseClient.connectionPool,
        )
        assertSame(a.baseClient.dispatcher, b.baseClient.dispatcher)

        // A per-call callTimeout narrows a derived client that still shares the pool and dispatcher.
        val perCall = first.newBuilder().callTimeout(1_234, TimeUnit.MILLISECONDS).build()
        assertSame("A per-call timeout must not clone the pool", first.connectionPool, perCall.connectionPool)
        assertSame(first.dispatcher, perCall.dispatcher)
    }

    @Test
    fun `closing one session cancels only its own call and leaves the shared executor running`() {
        val shared = OkHttpClient()
        val a = FlroneProbeSession(shared)
        val b = FlroneProbeSession(shared)

        val blocking = BlockingCall()
        val worker = Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "shared-probe-close-test").apply { isDaemon = true }
        }
        try {
            val result = worker.submit<Result<String>> {
                runCatching { a.execute(blocking) { it.body!!.string() } }
            }
            blocking.awaitExecuting()
            a.close()

            val failure = result.get(5, TimeUnit.SECONDS).exceptionOrNull()
            assertTrue("Closed session must surface a cancellation, got $failure", failure is CancellationException)
            assertEquals("Only this session's call is cancelled", 1, blocking.cancellations.get())
            assertFalse(
                "Closing one session must not shut the shared dispatcher",
                shared.dispatcher.executorService.isShutdown,
            )

            // The sibling session still runs on the same shared client.
            val body = TrackingBody()
            val siblingCall = ScriptedCall { call -> response(call, body) }
            assertEquals("probe body", b.execute(siblingCall) { it.body!!.string() })
            assertFalse(shared.dispatcher.executorService.isShutdown)
            assertTrue(body.closed.get())
        } finally {
            worker.shutdownNow()
        }
    }

    @Test
    fun `a route switch closes the old client but not the new one`() {
        val old = FlroneEgress.clientFor(direct = false, route = tunnel(port = 2130))!!
        val moved = FlroneEgress.clientFor(direct = false, route = tunnel(port = 2131))!!
        assertTrue("A moved route must rebuild the client", old !== moved)
        assertTrue("The superseded client's dispatcher is released", old.dispatcher.executorService.isShutdown)
        assertFalse("The new client must stay usable", moved.dispatcher.executorService.isShutdown)

        val session = FlroneProbeSession(moved)
        val body = TrackingBody()
        val call = ScriptedCall { c -> response(c, body) }
        assertEquals("probe body", session.execute(call) { it.body!!.string() })
        assertFalse(moved.dispatcher.executorService.isShutdown)
    }

    // ---- fixtures ----------------------------------------------------------------------------

    private fun tunnel(port: Int = 2080, host: String = "127.0.0.1") =
        FlroneEgress.TunnelRoute(port = port, host = host)

    private fun response(call: Call, body: ResponseBody): Response = Response.Builder()
        .request(call.request())
        .protocol(Protocol.HTTP_1_1)
        .code(200)
        .message("OK")
        .body(body)
        .build()

    /** Uses Okio's real buffered reading/closing so a consumed body is observably closed. */
    private class TrackingBody : ResponseBody() {
        val closed = AtomicBoolean()
        private val input = object : ForwardingSource(Buffer().writeUtf8("probe body")) {
            override fun close() {
                closed.set(true)
                super.close()
            }
        }.buffer()

        override fun contentType(): MediaType? = null
        override fun contentLength(): Long = -1
        override fun source(): BufferedSource = input
    }

    /** A call whose execute() blocks until it is cancelled, then fails like a real cancelled transport. */
    private class BlockingCall : Call {
        private val originalRequest = Request.Builder().url("https://probe.invalid/").build()
        private val tags = ConcurrentHashMap<KClass<*>, Any>()
        private val executing = CountDownLatch(1)
        private val cancelled = CountDownLatch(1)
        val cancellations = AtomicInteger()

        override fun request(): Request = originalRequest
        override fun addEventListener(eventListener: EventListener) = Unit
        override fun <T : Any> tag(type: KClass<T>): T? = tags[type] as? T
        override fun <T> tag(type: Class<out T>): T? = tags[type.kotlin] as? T
        override fun <T : Any> tag(type: KClass<T>, computeIfAbsent: () -> T): T =
            tags.computeIfAbsent(type) { computeIfAbsent() } as T
        override fun <T : Any> tag(type: Class<T>, computeIfAbsent: () -> T): T =
            tag(type.kotlin, computeIfAbsent)
        override fun execute(): Response {
            executing.countDown()
            if (!cancelled.await(5, TimeUnit.SECONDS)) throw IllegalStateException("call was never cancelled")
            throw IOException("cancelled during execute")
        }
        override fun enqueue(responseCallback: Callback): Unit = error("Synchronous probes must not enqueue")
        override fun cancel() {
            cancellations.incrementAndGet()
            cancelled.countDown()
        }
        override fun isExecuted(): Boolean = true
        override fun isCanceled(): Boolean = cancelled.count == 0L
        override fun timeout(): Timeout = Timeout.NONE
        override fun clone(): Call = BlockingCall()

        fun awaitExecuting() {
            assertTrue("The blocking call never started executing", executing.await(5, TimeUnit.SECONDS))
        }
    }

    /** A call that immediately returns whatever response the block builds. */
    private class ScriptedCall(private val block: (ScriptedCall) -> Response) : Call {
        private val originalRequest = Request.Builder().url("https://probe.invalid/").build()
        private val tags = ConcurrentHashMap<KClass<*>, Any>()

        override fun request(): Request = originalRequest
        override fun addEventListener(eventListener: EventListener) = Unit
        override fun <T : Any> tag(type: KClass<T>): T? = tags[type] as? T
        override fun <T> tag(type: Class<out T>): T? = tags[type.kotlin] as? T
        override fun <T : Any> tag(type: KClass<T>, computeIfAbsent: () -> T): T =
            tags.computeIfAbsent(type) { computeIfAbsent() } as T
        override fun <T : Any> tag(type: Class<T>, computeIfAbsent: () -> T): T =
            tag(type.kotlin, computeIfAbsent)
        override fun execute(): Response = block(this)
        override fun enqueue(responseCallback: Callback): Unit = error("Synchronous probes must not enqueue")
        override fun cancel() = Unit
        override fun isExecuted(): Boolean = true
        override fun isCanceled(): Boolean = false
        override fun timeout(): Timeout = Timeout.NONE
        override fun clone(): Call = ScriptedCall(block)
    }
}
