package io.nekohasekai.sagernet.bg.test

import io.nekohasekai.sagernet.bg.proto.CoreConfig
import io.nekohasekai.sagernet.document.json.JsonInput
import io.nekohasekai.sagernet.document.json.JsonObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.update

/**
 * The tags the core tests in flight report, process-wide. The core's result buffers are global and a running test
 * claims every buffered result whose tag it asked for (testReporter, core/mobile/test.go), so two tests reporting one
 * tag at once could report each other's results; the desktop never streams two of them at once. A test holds its tags
 * while it runs and waits while another test holds any of them.
 */
internal object TestTags {

    // testenv.Current uses "proxy" if present, or the live box's (unknown) default outbound.
    // Reserve the common tag against probe boxes as well as serializing live URL tests.
    val liveUrl = setOf("\u0000current", CoreConfig.TAG_PROXY)

    private val held = MutableStateFlow<Set<String>>(emptySet())

    private suspend fun acquire(wanted: Set<String>) {
        while (true) {
            val taken = held.first { current -> wanted.none { it in current } }
            if (held.compareAndSet(taken, taken + wanted)) return
        }
    }

    suspend fun <T> holding(tags: Collection<String>, block: suspend () -> T): T {
        val wanted = tags.toSet()
        acquire(wanted)
        try {
            return block()
        } finally {
            held.update { it - wanted }
        }
    }

    /**
     * An automatic test can stop waiting, but cannot call the process-wide StopTests. Once
     * started, its bounded core probe owns the tags until CoreTest.watch calls onDone, not
     * until the UI times out. A cancelled waiter must neither start a probe nor drop another's tags.
     */
    suspend fun awaitDisplay(start: (done: () -> Unit) -> Unit) {
        acquire(liveUrl)
        val done = CompletableDeferred<Unit>()
        done.invokeOnCompletion { held.update { it - liveUrl } }
        try {
            currentCoroutineContext().ensureActive()
            start { done.complete(Unit) }
        } catch (t: Throwable) {
            done.complete(Unit)
            throw t
        }
        done.await()
    }

    /**
     * The tag a test of a box built from [coreConfig] reports with UseDefaultOutbound, picked the way sing-box picks
     * the default outbound (adapter/outbound/manager.go, box.go): `route.final`, else the first outbound (its index
     * when untagged), else the `direct` outbound it falls back to.
     */
    fun defaultOutbound(coreConfig: String): String = defaultOutbound(JsonInput.parseObject(coreConfig))

    private fun defaultOutbound(config: JsonObject): String {
        val routeFinal = config.obj("route").string("final")
        if (routeFinal.isNotEmpty()) return routeFinal
        val first = config.array("outbounds").firstOrNull() as? JsonObject ?: return "direct"
        return first.string("tag").ifEmpty { "0" }
    }
}
