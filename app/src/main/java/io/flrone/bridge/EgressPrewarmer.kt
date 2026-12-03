package io.flrone.bridge

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Coalesces the three egress prewarm triggers — service Connected, route version
 * moved, UI foreground — into one bounded, silent cache fill.
 *
 * A single config reload bumps the route version several times, and a foreground
 * resume usually follows a Connected transition. Firing a probe for each of them
 * used to open a race per event. Triggers arriving while a prewarm is running are
 * dropped; once it finishes, the next trigger may schedule a new one.
 *
 * The coroutine runs on the caller-supplied scope (the host uses Dispatchers.IO),
 * is bounded by [budgetMs], and swallows failures: warming a cache must never
 * surface an error on the card or block a main-thread lifecycle callback.
 */
internal class EgressPrewarmer(
    private val scope: CoroutineScope,
    private val budgetMs: Long,
    private val probe: suspend (direct: Boolean) -> Unit,
) {
    @Volatile
    private var job: Job? = null

    /** Launches started; one per burst of triggers. */
    @Volatile
    var starts: Int = 0
        private set

    fun trigger(direct: Boolean) {
        synchronized(this) {
            val active = job
            if (active != null && !active.isCompleted) return@synchronized
            starts++
            val launched = scope.launch {
                runCatching { withTimeoutOrNull(budgetMs) { probe(direct) } }
            }
            job = launched
            launched.invokeOnCompletion { if (job === launched) job = null }
        }
    }

    /** Stops an outstanding prewarm (host shutdown); never throws. */
    fun cancel() {
        synchronized(this) {
            job?.cancel()
            job = null
        }
    }
}
