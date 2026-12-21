package io.flrone.flutter

import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.bridge.NativeCoreOwner
import io.nekohasekai.sagernet.ktx.Logs

/**
 * The dedicated `io.flrone/native_core` channel: the UI's window onto the
 * process-scoped [NativeCoreOwner]. Kept separate from `io.flrone/box` so a
 * bridge that owns no core never has to answer kernel-handle methods, and the
 * two contracts can merge independently. The attach site lives beside the
 * other channel attachments in `FlroneActivity.configureFlutterEngine` (see
 * the integration note at the bottom of NativeCoreOwner.kt); this file has no
 * Activity dependency and can be attached to any engine's messenger.
 *
 * The config is an opaque secret-bearing string: it is validated as a String,
 * never logged, and never echoed in an error. Only typed status/handle fields
 * are returned to Dart.
 */
internal class NativeCoreChannel(
    messenger: BinaryMessenger,
    private val owner: NativeCoreOwner = NativeCoreOwner.process(),
) : MethodChannel.MethodCallHandler {

    companion object {
        const val CHANNEL = "io.flrone/native_core"

        /**
         * S-12: JNI `GetStringUTFChars` / `GoString` stop at the first NUL and
         * copy the whole Java string otherwise. Bound both inputs at the
         * channel boundary; the reasons are fixed and never echo the payload.
         */
        const val MAX_CONFIG_CHARS = 4_000_000
        const val MAX_IDENTITY_CHARS = 256

        /**
         * Native start/close are blocking JNI calls (a start can establish the
         * tun and take seconds). The MethodChannel handler runs on the platform
         * main thread, so every owner crossing is serialized here instead. One
         * thread also keeps start/status/close ordered by call arrival.
         */
        private val executor = java.util.concurrent.Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "flrone-native-core").apply { isDaemon = true }
        }
    }

    private fun runAsync(block: () -> Unit) {
        executor.execute {
            runCatching {
                // The engine that queued this may be gone; the executor outlives
                // it, and a new engine may already have adopted the same process
                // handle. Refuse to touch the owner on a dead engine's behalf.
                if (closed) {
                    Logs.w("nativeCore: dropped a queued call from a closed engine")
                    return@runCatching
                }
                block()
            }.onFailure {
                Logs.w("nativeCore: async channel block failed: ${it.javaClass.simpleName}")
            }
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    /**
     * Set by [close]. The executor is a process-scoped singleton, so a task
     * queued by this engine can still run after the engine is destroyed — and a
     * new engine may already have adopted the same process handle. Without this
     * gate a queued `core.nativeClose` from the dead engine closed the core the
     * new engine was using, and a queued `core.nativeStart` started a core with
     * no UI attached. A task that finds this set answers the (dead) caller with
     * an error instead of touching the owner.
     */
    @Volatile
    private var closed = false

    fun attach() {
        closed = false
        channel.setMethodCallHandler(this)
    }

    fun close() {
        closed = true
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (val parsed = parseNativeCoreCall(call.method, call.arguments)) {
            is ParsedCall.Unknown -> result.notImplemented()
            is ParsedCall.Invalid -> result.error("invalid_arguments", parsed.reason, null)
            is ParsedCall.Start -> runAsync {
                val outcome = try {
                    owner.start(parsed.coreConfig, parsed.identity)
                } catch (t: Throwable) {
                    // The owner never throws, but a service boundary must not
                    // trust that promise blindly. The message may quote config.
                    Logs.w("nativeCore: start failed: ${t.javaClass.simpleName}")
                    result.error("core_error", "start failed", null)
                    return@runAsync
                }
                when (outcome) {
                    is NativeCoreOwner.StartResult.Started -> result.success(
                        mapOf("handle" to outcome.handle, "alreadyRunning" to false),
                    )
                    is NativeCoreOwner.StartResult.AlreadyRunning -> result.success(
                        mapOf("handle" to outcome.handle, "alreadyRunning" to true),
                    )
                    is NativeCoreOwner.StartResult.Failed -> {
                        // detail is native error text for the UI, never the config.
                        result.error(
                            when {
                                outcome.reason == NativeCoreOwner.StartResult.Reason.InvalidArgument -> "invalid_arguments"
                                else -> "core_start_failed"
                            },
                            outcome.reason.name,
                            outcome.detail.ifEmpty { null },
                        )
                    }
                }
            }
            is ParsedCall.Status -> runAsync {
                respond(result) {
                    val status = owner.status()
                    mapOf(
                        "handle" to status.handle,
                        "alive" to status.alive,
                        "running" to status.running,
                        "snapshot" to status.snapshot,
                    )
                }
            }
            is ParsedCall.Handle -> respond(result) {
                // Lock-free (KB-01/CORE-03): a @Volatile snapshot read on the
                // platform main thread — it never takes the owner's writer
                // lock or waits on an in-flight JNI start/close.
                val read = owner.nativeHandle()
                mapOf("handle" to read.handle, "ok" to read.ok)
            }
            is ParsedCall.OwnerKind -> respond(result) {
                // Single-engine runtime: there is no service engine to report.
                // The UI asks this before a start; "native" means a process
                // handle is already adoptable, "none" means this engine starts
                // one through the same owner. Lock-free (KB-01/CORE-03): a
                // @Volatile snapshot read, answered synchronously even while a
                // start's JNI crossing is in flight.
                if (owner.hasNativeCore) "native" else "none"
            }
            is ParsedCall.SetUiMode -> respond(result) {
                owner.uiKernelActive = parsed.active
                mapOf("active" to owner.uiKernelActive)
            }
            is ParsedCall.Close -> runAsync {
                respond(result) {
                    // T7-01/t9: the stop names the instance it means (the handle Dart adopted).
                    // A stale handle is refused by the owner instead of closing a newer core; a
                    // tokenless close (an older UI build) keeps the old "close what is current".
                    val closed = owner.close(expectedHandle = parsed.expectedHandle).closed
                    if (!closed && parsed.expectedHandle != 0L) {
                        Logs.i("nativeCore: close refused; handle ${parsed.expectedHandle} is not the owned core")
                    }
                    mapOf("closed" to closed)
                }
            }
        }
    }

    private fun respond(result: MethodChannel.Result, block: () -> Any?) {
        val answer = runCatching(block)
        answer.fold(
            onSuccess = { result.success(it) },
            onFailure = {
                // Never carry a throwable message: it may quote the config.
                Logs.w("nativeCore: channel failed: ${it.javaClass.simpleName}")
                result.error("core_error", it.javaClass.simpleName, null)
            },
        )
    }
}

/** Pure parse result, so argument validation is JVM-testable without a messenger. */
internal sealed class ParsedCall {
    data class Start(val coreConfig: String, val identity: String) : ParsedCall()
    object Status : ParsedCall()
    object Handle : ParsedCall()
    /** Read which owner currently holds the kernel: native / service / none. */
    object OwnerKind : ParsedCall()
    /** Declare whether the UI engine drives the kernel natively. */
    data class SetUiMode(val active: Boolean) : ParsedCall()

    /** The stop; [expectedHandle] names the instance (0 = an older caller's tokenless stop). */
    data class Close(val expectedHandle: Long = 0L) : ParsedCall()
    data class Invalid(val reason: String) : ParsedCall()
    object Unknown : ParsedCall()
}

/**
 * Validates one `io.flrone/native_core` call. [arguments] must be a map with
 * `coreConfig: String` and `identity: String` for `core.nativeStart`, and a
 * map with `active: Boolean` for `core.uiMode`. `core.ownerKind`,
 * `core.nativeStatus` and `core.nativeHandle` take no arguments;
 * `core.nativeClose` takes an optional `handle: Long` naming the instance it
 * stops (T7-01/t9 — absent means an older caller, which the owner answers as
 * "close what is current"). The config is checked only as a type — its content
 * is not parsed, logged, or included in a reason. S-12 additionally bounds the
 * length and rejects NUL so a C-string boundary cannot truncate or magnify the
 * input.
 */
internal fun parseNativeCoreCall(method: String, arguments: Any?): ParsedCall {
    if (method !in setOf(
            "core.nativeStart", "core.nativeStatus", "core.nativeClose", "core.nativeHandle",
            "core.ownerKind", "core.uiMode",
        )
    ) {
        return ParsedCall.Unknown
    }
    if (method == "core.uiMode") {
        val args = arguments as? Map<*, *> ?: return ParsedCall.Invalid("arguments must be a map")
        val active = args["active"] as? Boolean
            ?: return ParsedCall.Invalid("active must be a boolean")
        if (args.size != 1) return ParsedCall.Invalid("unexpected arguments")
        return ParsedCall.SetUiMode(active)
    }
    if (method == "core.nativeClose") {
        if (arguments == null) return ParsedCall.Close()
        val args = arguments as? Map<*, *> ?: return ParsedCall.Invalid("arguments must be a map")
        if (args.isEmpty()) return ParsedCall.Close()
        if (args.size != 1 || !args.containsKey("handle")) {
            return ParsedCall.Invalid("unexpected arguments")
        }
        val raw = args["handle"] as? Number
            ?: return ParsedCall.Invalid("handle must be a number")
        val handle = raw.toLong()
        if (raw.toDouble() != handle.toDouble()) {
            return ParsedCall.Invalid("handle must be an integer")
        }
        if (handle <= 0L) return ParsedCall.Invalid("handle must be a positive handle")
        return ParsedCall.Close(handle)
    }
    if (method != "core.nativeStart") {
        if (arguments != null && arguments !is Map<*, *>) return ParsedCall.Invalid("arguments must be a map")
        if (arguments is Map<*, *> && arguments.isNotEmpty()) return ParsedCall.Invalid("unexpected arguments")
        return when (method) {
            "core.nativeStatus" -> ParsedCall.Status
            "core.nativeHandle" -> ParsedCall.Handle
            "core.ownerKind" -> ParsedCall.OwnerKind
            else -> ParsedCall.Close()
        }
    }
    val args = arguments as? Map<*, *> ?: return ParsedCall.Invalid("arguments must be a map")
    val config = args["coreConfig"] as? String
    val identity = args["identity"] as? String
    if (config == null) return ParsedCall.Invalid("coreConfig must be a string")
    if (identity == null) return ParsedCall.Invalid("identity must be a string")
    if (config.isEmpty() || identity.isEmpty()) return ParsedCall.Invalid("coreConfig and identity must not be empty")
    if (config.length > NativeCoreChannel.MAX_CONFIG_CHARS) return ParsedCall.Invalid("coreConfig is too large")
    if (identity.length > NativeCoreChannel.MAX_IDENTITY_CHARS) return ParsedCall.Invalid("identity is too large")
    if ('\u0000' in config || '\u0000' in identity) return ParsedCall.Invalid("strings must not contain NUL")
    return ParsedCall.Start(config, identity)
}
