package io.flrone.bridge

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * CORE-07/T7-12: the one-shot, off-main cold-start bootstrap of the native core.
 *
 * `Application.onCreate` used to register the platform duties and run the Go
 * setup on the platform thread. The first `System.loadLibrary("core")` dlopens
 * `libcore.so` and the Go runtime it links, then `CoreRuntime.setup` makes
 * several blocking `throne_host_call` crossings — all of it inside the cold
 * start the user is waiting on. [start] moves exactly that sequence to a
 * worker; [awaitReady] is the bounded gate the first native caller passes
 * through, so no crossing can reach the kernel before the platform object is
 * registered and the Go side knows its base/working/temp paths.
 *
 * Availability rules (a failed or slow bootstrap must not brick or hang the
 * app):
 *  - [start] runs the two steps once and never rethrows: a failure is recorded
 *    in [failureText] and logged, and the gate still opens.
 *  - [awaitReady] returns after [timeoutMs] at the latest. A stuck bootstrap
 *    therefore degrades to "the crossing proceeds and fails on its own" — the
 *    same surface as a build without the kernel library.
 *  - A crossing made by the bootstrap thread itself does not wait: it would be
 *    waiting for the setup it is currently running.
 *  - Before [start] the gate is open (a JVM unit test or a host that never
 *    schedules a bootstrap keeps the pre-CORE-07 behaviour).
 *
 * The class is Android-free on purpose: the platform registration and the app
 * paths arrive as lambdas, so the ordering/timeout/failure contract is pinned by
 * a plain JVM test instead of a device.
 */
internal class CoreStartup(
    private val installPlatform: () -> Unit,
    private val setup: () -> Unit,
    private val logInfo: (String) -> Unit = {},
    private val logWarning: (String) -> Unit = {},
    private val clockMs: () -> Long = { System.nanoTime() / 1_000_000L },
) {

    private val ready = CountDownLatch(1)
    private val startupThread = ThreadLocal<Boolean>()
    private val lock = Any()

    @Volatile
    private var dispatched = false

    @Volatile
    private var finished = false

    @Volatile
    private var failure: String? = null

    @Volatile
    private var elapsedMs = -1L

    /** True once the bootstrap ran, successfully or not; never waits. Diagnostics only. */
    val isReady: Boolean get() = finished

    /** The bootstrap failure as `Type: message`, or null. Diagnostics only. */
    val failureText: String? get() = failure

    /** How long the bootstrap took in milliseconds, or -1 before it finished. */
    val elapsed: Long get() = elapsedMs

    /**
     * Runs [installPlatform] then [setup] once on [executor] (the default is a
     * dedicated daemon thread). Idempotent and non-blocking: the caller returns
     * immediately. Must be called before any thread may cross into the kernel.
     */
    fun start(executor: (block: () -> Unit) -> Unit = ::spawnWorker) {
        synchronized(lock) {
            if (dispatched) return
            dispatched = true
        }
        executor(::run)
    }

    /**
     * Bounded wait for the bootstrap. Returns true when it finished within
     * [timeoutMs] — a failed bootstrap counts as finished, so the caller still
     * attempts its crossing and reads the native error — and false when it is
     * still running. Before [start] the answer is true. Callers must not hold a
     * lock across this call.
     */
    fun awaitReady(timeoutMs: Long = DEFAULT_TIMEOUT_MS): Boolean {
        if (startupThread.get() == true) return true
        synchronized(lock) {
            if (!dispatched) return true
        }
        return try {
            ready.await(timeoutMs, TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) {
            // A cancelled caller must keep its interrupt status and must not
            // spin on a bootstrap it no longer needs.
            Thread.currentThread().interrupt()
            false
        }
    }

    private fun run() {
        startupThread.set(true)
        val began = clockMs()
        try {
            installPlatform()
            setup()
        } catch (t: Throwable) {
            // Keep the type and the message: for a dlopen failure the message
            // names the missing library, which is the whole diagnostic.
            failure = "${t.javaClass.simpleName}: ${t.message.orEmpty()}"
            logWarning("core: cold-start bootstrap failed: $failure")
        } finally {
            elapsedMs = clockMs() - began
            finished = true
            startupThread.set(false)
            // Open the gate before logging: a log write touches the settings
            // document and must not extend the window the first native caller
            // is waiting on.
            ready.countDown()
            if (failure == null) {
                logInfo("core: cold-start bootstrap finished in ${elapsedMs}ms on ${Thread.currentThread().name}")
            }
        }
    }

    private companion object {
        /** The longest a background native caller waits before it proceeds on its own. */
        const val DEFAULT_TIMEOUT_MS = 10_000L

        fun spawnWorker(block: () -> Unit) {
            Thread(block, "flrone-core-startup").apply { isDaemon = true }.start()
        }
    }
}
