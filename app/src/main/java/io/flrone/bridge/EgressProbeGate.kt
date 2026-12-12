package io.flrone.bridge

import kotlinx.coroutines.CompletableDeferred
import okhttp3.Call

/**
 * Coalesce taps and prewarms for the same route. The lock protects only the choice of
 * owner, never the probe or a join: a route flip must not wait behind the old network IO.
 */
internal class EgressProbeGate {
    /** Calls are registered concurrently by the sources, possibly after a route invalidation. */
    internal class Calls {
        private val active = mutableListOf<Call>()
        private var cancelled = false

        fun add(call: Call): Boolean {
            synchronized(this) {
                if (!cancelled) return active.add(call)
            }
            call.cancel()
            return false
        }

        /** A late answer must not repopulate the cache that the route change just cleared. */
        fun publish(store: () -> Unit): Boolean = synchronized(this) {
            if (cancelled) return false
            store()
            true
        }

        fun cancel() {
            val pending = synchronized(this) {
                if (cancelled) return
                cancelled = true
                active.toList().also { active.clear() }
            }
            pending.forEach { runCatching { it.cancel() } }
        }
    }

    private class Entry(val direct: Boolean, var force: Boolean) {
        val result = CompletableDeferred<FlroneEgress.Info>()
        val calls = Calls()
    }

    private val lock = Any()
    @Volatile private var current: Entry? = null
    @Volatile var starts: Int = 0
        private set
    @Volatile var upgrades: Int = 0
        private set

    val inFlight: Boolean get() = current != null

    suspend fun run(
        direct: Boolean,
        force: Boolean,
        body: suspend (calls: Calls) -> FlroneEgress.Info,
    ): FlroneEgress.Info {
        val previous: Entry?
        val entry = synchronized(lock) {
            previous = current
            if (previous != null && previous.direct == direct) {
                if (force && !previous.force) {
                    previous.force = true
                    upgrades++
                }
                previous
            } else {
                starts++
                Entry(direct, force).also { current = it }
            }
        }
        if (entry === previous) return entry.result.await()
        previous?.calls?.cancel()
        try {
            val answer = body(entry.calls)
            entry.result.complete(answer)
            return answer
        } catch (t: Throwable) {
            entry.result.completeExceptionally(t)
            throw t
        } finally {
            synchronized(lock) { if (current === entry) current = null }
            entry.calls.cancel()
        }
    }

    /** Detach first: a new tunnel route must not join the old tunnel's unfinished probe. */
    fun cancelActive() {
        val entry = synchronized(lock) { current.also { current = null } }
        entry?.calls?.cancel()
    }
}
