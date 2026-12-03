package io.flrone.bridge

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.Call

/**
 * One egress probe per route at a time.
 *
 * `FlroneEgress.probe` used to cancel every active OkHttp call whenever its mutex
 * was locked and start a fresh five-source race. Two taps on the IP card — or a
 * tap while the Connected prewarm was still running — therefore threw away a
 * probe that was about to answer and paid the primary budget all over again.
 *
 * Here a request for the same route joins the answer already in flight. A forced
 * tap upgrades that answer to a refresh instead of restarting it: the probe it
 * joins is by construction a network check (cache hits never enter this gate),
 * so the tap gets the fresh answer it asked for without a second race. A route
 * flip is the only case that cancels, because the old answer cannot describe the
 * new exit — and it cancels only the calls of that superseded probe, never the
 * calls of a probe that replaced it in the meantime.
 *
 * Pure Kotlin so the coalescing contract is exercised on the JVM with no
 * DataStore and no network.
 */
internal class EgressProbeGate {

    private class Entry(
        val direct: Boolean,
        var force: Boolean,
        val result: CompletableDeferred<FlroneEgress.Info>,
        val calls: MutableList<Call>,
    )

    private val mutex = Mutex()

    @Volatile
    private var current: Entry? = null

    /** Probes that actually ran the body; repeated taps on one route do not move it. */
    @Volatile
    var starts: Int = 0
        private set

    /** Times a forced request joined and upgraded an already-running probe. */
    @Volatile
    var upgrades: Int = 0
        private set

    val inFlight: Boolean get() = current != null

    suspend fun run(
        direct: Boolean,
        force: Boolean,
        body: suspend (calls: MutableList<Call>) -> FlroneEgress.Info,
    ): FlroneEgress.Info {
        val active = current
        if (active != null && active.direct == direct) return join(active, force)

        return mutex.withLock {
            val held = current
            if (held != null && held.direct == direct) {
                join(held, force)
            } else {
                if (held != null) {
                    // The route moved: drop the calls of that superseded probe so it
                    // releases the gate quickly, and make its answer unobservable.
                    cancel(held)
                    held.result.cancel()
                }
                val entry = Entry(direct, force, CompletableDeferred(), mutableListOf())
                current = entry
                starts++
                try {
                    val answer = body(entry.calls)
                    entry.result.complete(answer)
                    answer
                } catch (t: Throwable) {
                    entry.result.completeExceptionally(t)
                    throw t
                } finally {
                    cancel(entry)
                    if (current === entry) current = null
                }
            }
        }
    }

    private suspend fun join(entry: Entry, force: Boolean): FlroneEgress.Info {
        if (force && !entry.force) {
            entry.force = true
            upgrades++
        }
        return entry.result.await()
    }

    /** Cancels the calls of the probe currently in flight; the probe returns on its own. */
    fun cancelActive() {
        current?.let(::cancel)
    }

    private fun cancel(entry: Entry) {
        entry.calls.forEach { runCatching { it.cancel() } }
        entry.calls.clear()
    }
}
