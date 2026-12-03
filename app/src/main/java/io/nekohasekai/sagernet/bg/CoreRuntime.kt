package io.nekohasekai.sagernet.bg

import android.app.Application
import io.flrone.bridge.CoreStartup
import io.flrone.bridge.FlroneCorePlatform
import io.flrone.core.Core
import io.flrone.core.CoreHost
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.ktx.Logs
import moe.matsuri.nb4a.utils.CoreLog
import java.io.File

// Shares the app process with the Flutter engine (zero cross-process): everything here pulls the
// ThroneCore AAR (libthrone.so) in — the same Go runtime the Dart FFI path drives.
object CoreRuntime {

    /** The core's working dir under filesDir, which relative paths of its config resolve against. */
    const val WORKING_DIR = "core"

    private const val LOG_QUEUE_LINES = 1024

    /**
     * The longest a native caller waits for the cold-start bootstrap. Bounded so
     * a stuck dlopen/setup degrades to the crossing failing on its own instead of
     * parking a worker (or, on a platform-thread caller, an ANR).
     */
    private const val STARTUP_TIMEOUT_MS = 10_000L

    // sing-box log.Level: panic..trace. Kept local so the host no longer imports
    // the gomobile constants.
    private const val LOG_PANIC = 0
    private const val LOG_FATAL = 1
    private const val LOG_ERROR = 2
    private const val LOG_WARN = 3
    private const val LOG_INFO = 4
    private const val LOG_DEBUG = 5
    private const val LOG_TRACE = 6

    /**
     * The sing-box level lines must reach to be written. The main box already drops its own lines above the config's
     * `log.level`, but probe boxes filter by their own config and Go std-log lines arrive at a fixed level, so
     * the sink still applies the running config's `log.level` (unset = trace, like sing-box).
     */
    @Volatile
    private var logLevel = LOG_TRACE

    /**
     * The one-shot cold-start bootstrap (CORE-07/T7-12); null until [start], which
     * keeps a JVM unit test and a host that never schedules it on the pre-existing
     * "no setup to wait for" behaviour.
     */
    @Volatile
    private var startup: CoreStartup? = null

    /**
     * CORE-07/T7-12: schedules the platform registration and the Go setup on a
     * worker thread instead of running them in `Application.onCreate` on the
     * platform thread. The first crossing is the `System.loadLibrary("core")`
     * that dlopens `libcore.so` and the Go runtime it links; [setup] then makes
     * several blocking host calls (working dir, version, log sink) on top of that
     * load.
     *
     * Idempotent and non-blocking. Call it before any thread can use the kernel:
     * every crossing waits on the [CoreStartup] gate, but the first caller should
     * never have to.
     */
    fun start(app: Application) {
        synchronized(this) {
            if (startup != null) return
            // The thread loads the Go AAR first (the previous preload thread's job),
            // then the JNI shim, whose initializer repeats that load as a no-op.
            val gate = CoreStartup(
                installPlatform = {
                    System.loadLibrary("throne")
                    Core.setPlatform(FlroneCorePlatform)
                },
                setup = { setup(app) },
                logInfo = { message -> runCatching { Logs.i(message) } },
                logWarning = { message -> runCatching { Logs.w(message) } },
            )
            // Dispatch before publishing the gate: a caller that observes the
            // non-null gate must never see it as "not started".
            gate.start()
            startup = gate
        }
    }

    /**
     * Bounded wait for [start]: true when the bootstrap finished within
     * [timeoutMs] (a failed bootstrap counts as finished, so the crossing is
     * still attempted and reads its own native error), false when it is still
     * running, and true when this process scheduled no bootstrap.
     *
     * Kotlin-side native writers already run on worker threads; a caller that
     * can be on the platform thread must use a short [timeoutMs].
     */
    fun awaitReady(timeoutMs: Long = STARTUP_TIMEOUT_MS): Boolean =
        startup?.awaitReady(timeoutMs) ?: true

    /** The bootstrap failure as `Type: message`, or null. Diagnostics only. */
    fun startupFailure(): String? = startup?.failureText

    /** How long the cold-start bootstrap took, or -1 before it finished. Diagnostics only. */
    fun startupElapsedMs(): Long = startup?.elapsed ?: -1L

    /**
     * The platform registration (the Go callbacks' duties) and the Go setup (base
     * paths, log sink). Runs on the bootstrap worker, never on the platform
     * thread; [CoreLog.newSession] and the settings read it performs are file
     * work that also used to sit in `Application.onCreate`.
     */
    private fun setup(app: Application) {
        CoreLog.newSession()
        logLevel = CoreLog.logLevel?.let(::levelOf) ?: LOG_WARN
        CoreHost.setup(
            basePath = app.filesDir.absolutePath,
            workingPath = File(app.filesDir, WORKING_DIR).absolutePath,
            tempPath = app.cacheDir.absolutePath,
            logMaxLines = LOG_QUEUE_LINES,
            debug = BuildConfig.DEBUG,
        )
        CoreLog.write("[Info] core: sing-box ${CoreHost.version()}, ${CoreHost.goVersion()}")
        CoreHost.setLogSink()
    }

    private fun levelOf(level: String): Int = when (level.trim().lowercase()) {
        "panic" -> LOG_PANIC
        "fatal" -> LOG_FATAL
        "error" -> LOG_ERROR
        "warn", "warning" -> LOG_WARN
        "info" -> LOG_INFO
        "debug" -> LOG_DEBUG
        else -> LOG_TRACE
    }

    /** Called from FlroneCorePlatform's `log` platform_request. */
    fun appendCoreLog(level: Int, message: String) {
        if (level > logLevel) return
        CoreLog.write("[${levelName(level)}] $message")
    }

    private fun levelName(level: Int): String = when (level) {
        LOG_PANIC -> "Panic"
        LOG_FATAL -> "Fatal"
        LOG_ERROR -> "Error"
        LOG_WARN -> "Warning"
        LOG_INFO -> "Info"
        LOG_DEBUG -> "Debug"
        LOG_TRACE -> "Trace"
        else -> "Info"
    }
}
