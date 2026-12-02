package io.flrone.bridge

import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers

/**
 * The bridge's bounded background workers for UI payload production (WS-P2-05).
 *
 * [uiWire] builds the dashboard/profiles/groups snapshots that the 1 Hz tick and
 * the state collector used to assemble on the platform thread — each snapshot
 * reads settings documents from disk. [bulkWire] runs `StandardMessageCodec`
 * for feeds produced on Main. Both are single-threaded so a burst of samples
 * keeps its arrival order; neither is a general-purpose dispatcher.
 *
 * Centralised here so JVM tests can assert "this is not the caller/Main thread"
 * against the same objects production uses, instead of duplicated constants.
 */
internal object BridgeThreads {
    val uiWire: CoroutineDispatcher = Dispatchers.Default.limitedParallelism(1)
    val bulkWire: CoroutineDispatcher = Dispatchers.Default.limitedParallelism(1)
}
