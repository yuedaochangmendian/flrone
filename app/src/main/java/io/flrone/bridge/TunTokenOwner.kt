package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.ktx.Logs

/**
 * Process-scoped ownership of the tun descriptor cached by the Go kernel
 * (CORE-02 / T7-01). The Go ABI keeps `throne_start_tun(fd, tun)` and
 * `throne_stop_tun()` because the Dart FFI driver binds the same symbols in
 * this PR; therefore the generation gate lives here, immediately before the
 * JNI crossing. An old VpnService destroy thread carries the generation it
 * captured before a new core was reserved, and its `stopTun` is a no-op once
 * the tun has been republished by the newer generation.
 *
 * The kernel side still owns the fd: this class only decides whether the
 * crossing is allowed, and never closes a descriptor itself.
 */
internal object TunTokenOwner {

    /** The generation that published the tun currently cached by the kernel. */
    @Volatile
    private var generation: Long = 0L

    /** Whether that generation's stopTun has already been consumed. */
    @Volatile
    private var released: Boolean = true

    private val lock = Any()

    /** The one JNI crossing this gate protects; injectable for JVM tests. */
    @Volatile
    internal var stopTun: () -> Unit = { Core.stopTun() }

    /** The generation of the tun the kernel currently caches, or 0 for none. */
    fun currentGeneration(): Long = synchronized(lock) { if (released) 0L else generation }

    /**
     * Marks [generation] as the owner of the tun after a successful
     * `Core.startTun`. A non-positive generation (no core reserved yet) leaves
     * the gate untouched so a legacy stop still behaves as before.
     */
    fun publish(generation: Long) {
        if (generation <= 0L) return
        synchronized(lock) {
            this.generation = generation
            released = false
        }
    }

    /**
     * Decides whether [expectedGeneration] may drop the kernel's cached fd.
     * Returns true (and crosses JNI) when no generation was ever published —
     * the legacy proxy-only path still gets its one-shot stop — or when the
     * expected token still owns the tun. A stale/mismatched or already
     * consumed token returns false without touching the kernel.
     */
    fun release(expectedGeneration: Long): Boolean {
        val allowed = synchronized(lock) {
            if (released && generation == 0L) {
                true // no token ever published: legacy one-shot stop
            } else if (released || expectedGeneration <= 0L || expectedGeneration != generation) {
                false
            } else {
                released = true
                true
            }
        }
        if (allowed) {
            runCatching { stopTun() }
                .onFailure { Logs.w("bridge: stopTun failed: ${it.message}") }
        }
        return allowed
    }

    /** JVM test seam: restores the pristine "no tun published" state. */
    internal fun resetForTesting() {
        synchronized(lock) {
            generation = 0L
            released = true
        }
        stopTun = { Core.stopTun() }
    }
}
