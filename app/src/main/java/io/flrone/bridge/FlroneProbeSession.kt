package io.flrone.bridge

import kotlinx.coroutines.CancellationException
import okhttp3.Call
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.util.concurrent.TimeUnit

/** Owns the calls of one IP lookup so a closed session cannot start another request. */
internal class FlroneProbeSession(private val client: OkHttpClient) {

    /**
     * The shared client this session runs on. Every session on one route receives the same
     * instance from `FlroneEgress.probeClient()`, so its calls share one dispatcher and
     * connection pool instead of each session building (and throwing away) its own.
     */
    internal val baseClient: OkHttpClient get() = client

    private var closed = false
    private val calls = mutableSetOf<Call>()

    fun get(url: String, timeoutMillis: Long): Map<String, Any?> {
        val request = Request.Builder().url(url).build()
        val call = client.newBuilder().callTimeout(timeoutMillis, TimeUnit.MILLISECONDS).build().newCall(request)
        return execute(call) { response ->
            mapOf("status" to response.code, "body" to response.body?.string().orEmpty())
        }
    }

    internal fun <T> execute(call: Call, read: (Response) -> T): T {
        synchronized(this) {
            if (closed) throw CancellationException("IP probe session closed")
            calls.add(call)
        }
        try {
            val result = call.execute().use(read)
            synchronized(this) {
                if (closed) throw CancellationException("IP probe session closed")
            }
            return result
        } catch (e: Exception) {
            if (synchronized(this) { closed }) throw CancellationException("IP probe session closed")
            throw e
        } finally {
            synchronized(this) { calls.remove(call) }
        }
    }

    /**
     * Ends this session: cancels only the calls it started.
     *
     * The client is shared across sessions on the same route, so shutting its dispatcher or
     * evicting its connection pool here would kill every other session on that client (and
     * the egress probe's pooled sockets). Only the owner, `FlroneEgress`, closes a client.
     */
    fun close() {
        synchronized(this) {
            if (closed) return
            closed = true
            calls.forEach { it.cancel() }
            calls.clear()
        }
    }
}
