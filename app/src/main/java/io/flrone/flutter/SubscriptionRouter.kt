package io.flrone.flutter

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flrone.bridge.ReplyGate
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.sagernet.ktx.Logs
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * The subscription command surface for the single engine: the UI engine owns
 * `documents/profiles.json` and hosts the Dart subscription queue.
 *
 * There is no second engine to own a queue. Dispatch fails loudly when the UI
 * engine is not attached — there is no service-engine fallback to silently
 * route to. The WorkManager poller checks the document owner itself and
 * returns success without dispatching when the UI is gone; the UI catches up
 * on resume via `subscription.due`. This router is the dispatch
 * half on the Kotlin side:
 *
 *   * **UI attached** → the command rides the `io.flrone/ui_subscriptions`
 *     channel to the UI engine's queue (`ui_engine.dart` installs the Dart
 *     handler for exactly these methods). NOT the `io.flrone/box` channel:
 *     that one is Dart→Kotlin only — its Dart side never installs a handler,
 *     so a command sent there would come back `notImplemented` forever.
 *   * **no UI engine** → the reply fails loudly; the editor shows the error
 *     and there is no other owner to take the command.
 *
 * There is deliberately no business logic here: routing + delivery only. The
 * queue state machine, the reports and the document edits live in Dart.
 */
internal object SubscriptionRouter {

    /** Delivers the router's async replies without a second engine. */
    private val scope = kotlinx.coroutines.CoroutineScope(
        kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.Default,
    )

    /** The bounded wait for the UI engine's Dart handler to install itself. */
    @Volatile
    internal var uiAttachTimeoutMs: Long = 2_000L

    /**
     * The UI engine's subscription command channel, built on the messenger
     * `FlronePlatformBridge.attach` registered. Null before attach or after
     * close, so a closing UI never receives a new command and dispatch fails
     * loudly. The channel carries ONLY the `subscription.*` commands pinned by
     * `channel_audit.py`; the Dart handler refuses anything else.
     */
    @Volatile
    internal var uiChannel: MethodChannel? = null

    /** True while a UI bridge is attached and may take commands. */
    internal fun uiAttached(): Boolean = uiChannel != null

    /**
     * Delivers one subscription command to the owning engine's Dart queue.
     * [awaitReply] marks the request/reply commands (`subscription.refreshMany`,
     * `subscription.create`) whose caller must not report success before the
     * queue idled; the others are fire-and-forget — their success reply means
     * "delivered and enqueued", NOT "refresh finished" (the outcome arrives
     * later as `subscriptionReport` events, exactly like the old service path).
     *
     * Fails [result] when no engine can take the command — the same
     * fail-closed contract the document writes follow.
     */
    fun dispatch(
        result: MethodChannel.Result,
        action: String,
        args: Map<String, Any?>,
        awaitReply: Boolean,
    ) {
        if (uiAttached()) {
            Logs.i("subscription: $action routed to the UI engine queue")
            dispatchToUi(result, action, args, awaitReply)
            return
        }
        // Single-engine: there is no service engine to fall back to. Fail the
        // command so WorkManager retries / the editor shows the error instead
        // of reporting a delivery that never happened.
        Logs.w("subscription: $action has no UI engine to receive it")
        result.error("failed", "$action needs the UI engine, which is not attached", null)
    }

    /**
     * Test seam: one invocation of the UI channel. Production is
     * `MethodChannel.invokeMethod`; the JVM tests drive the delivery callbacks
     * directly because decoding a real reply envelope needs the Flutter
     * engine's native codec.
     */
    @Volatile
    internal var invokeChannel: (MethodChannel, String, Any?, MethodChannel.Result) -> Unit =
        { channel, action, args, callback -> channel.invokeMethod(action, args, callback) }

    /**
     * The UI-attached delivery. The Dart handler is installed a moment after
     * the bridge attaches; a command in that window retries briefly rather
     * than surfacing "handler is not installed" (the same bounded wait the
     * document writes give the owner election).
     *
     * KB-11: every caller's [result] settles exactly once — the fire-and-forget
     * commands included. An attempt that comes back `notImplemented` delivered
     * nothing, so it must not spend the one answer: the wait either delivers on
     * a later attempt or reports the bounded timeout. The old code claimed the
     * reply gate on the first `notImplemented`, so a fire-and-forget command
     * whose handler came up during the retry window answered nothing at all
     * (and an `awaitReply` command was told "not installed" even though the
     * retry delivered it).
     */
    private fun dispatchToUi(
        result: MethodChannel.Result,
        action: String,
        args: Map<String, Any?>,
        awaitReply: Boolean,
    ) {
        scope.launch {
            val gate = ReplyGate()
            fun answer(block: () -> Unit) {
                if (gate.claim()) block()
            }
            val deadline = System.currentTimeMillis() + uiAttachTimeoutMs
            try {
                while (true) {
                    val channel = uiChannel
                    if (channel == null) {
                        // The UI detached mid-dispatch: no document owner is
                        // attached now, so fail this reply. The UI's resume
                        // catch-up (`subscription.due`) covers work that was
                        // due while it was gone.
                        answer {
                            result.error("failed", "$action was never delivered: the UI engine detached", null)
                        }
                        return@launch
                    }
                    var handlerMissing = false
                    val attempted = CompletableDeferred<Unit>()
                    onMain {
                        if (channel !== uiChannel) {
                            // KB-11: an engine change between the channel read
                            // and this post delivered nothing; the caller's
                            // Result still settles instead of hanging forever.
                            answer {
                                result.error("failed", "$action was never delivered: the UI engine changed", null)
                            }
                            attempted.complete(Unit)
                            return@onMain
                        }
                        runCatching {
                            invokeChannel(channel, action, args, object : MethodChannel.Result {
                                override fun success(reply: Any?) {
                                    answer { result.success(if (awaitReply) reply else null) }
                                    attempted.complete(Unit)
                                }

                                override fun error(
                                    code: String,
                                    message: String?,
                                    details: Any?,
                                ) {
                                    answer { result.error(code, message, details) }
                                    attempted.complete(Unit)
                                }

                                override fun notImplemented() {
                                    // The handler raced this delivery: retry
                                    // below, but leave the one answer for the
                                    // attempt that actually delivers (KB-11).
                                    handlerMissing = true
                                    attempted.complete(Unit)
                                }
                            })
                        }.onFailure { failure ->
                            answer { result.error("failed", failure.message ?: "$action failed", null) }
                            attempted.complete(Unit)
                        }
                    }
                    attempted.await()
                    if (!handlerMissing) return@launch
                    // The Dart handler raced this command's delivery. Retry
                    // within the bounded window instead of failing a command
                    // the UI engine WILL be able to run in a moment.
                    if (System.currentTimeMillis() >= deadline) {
                        answer {
                            result.error(
                                "failed",
                                "$action was never delivered: the UI subscription handler did not come up",
                                null,
                            )
                        }
                        return@launch
                    }
                    delay(100)
                }
            } catch (e: Throwable) {
                if (e is CancellationException) throw e
                answer { result.error("failed", e.message ?: "$action failed", null) }
            }
        }
    }

    /**
     * Test seam for the main-looper hop (KB-11): production runs [block] inline
     * when already on the main looper and posts it otherwise; the JVM tests have
     * no looper, so they run it inline and drive the delivery contract with a
     * fake messenger.
     */
    @Volatile
    internal var runOnMain: (() -> Unit) -> Unit = { block ->
        if (Looper.myLooper() == Looper.getMainLooper()) block()
        else Handler(Looper.getMainLooper()).post { block() }
    }

    /** Avoid a redundant main-looper hop when the caller already runs there. */
    private fun onMain(block: () -> Unit) {
        runOnMain(block)
    }

    // ------------------------------------------------------------------
    // The Kotlin callers (the poller, the editor, the tile-boot paths) speak
    // suspending functions, not MethodChannel.Result. These two are their
    // routing front ends: the same engine preference, the same fail-closed
    // contract, one reply shape.
    // ------------------------------------------------------------------

    /**
     * Fire-and-forget [dispatch] for Kotlin callers. Fails with
     * [IllegalStateException] when no engine can take the command (the caller
     * decides whether that is a retry, an error dialog or a log line).
     */
    suspend fun dispatchSuspend(action: String, args: Map<String, Any?> = emptyMap()) {
        val channel = uiChannel
        if (channel != null) {
            Logs.i("subscription: $action routed to the UI engine queue")
            awaitUi(channel, action, args, awaitReply = false)
            return
        }
        // Single-engine: no second queue exists. The caller (WorkManager /
        // editor) owns the retry or error surface.
        throw IllegalStateException("$action needs the UI engine, which is not attached")
    }

    /**
     * Awaitable [dispatch] for Kotlin callers (the poller's refreshMany, the
     * editor's create): the reply settles only after the owning queue idled.
     */
    suspend fun dispatchSuspendAwait(action: String, args: Map<String, Any?>): Any? {
        val channel = uiChannel
        if (channel != null) {
            Logs.i("subscription: $action routed to the UI engine queue")
            return awaitUi(channel, action, args, awaitReply = true)
        }
        throw IllegalStateException("$action needs the UI engine, which is not attached")
    }

    /**
     * One UI-channel invoke with the bounded handler-install wait. The engine
     * preference is captured at entry: a UI detach mid-command fails the
     * command (the next one routes to whichever engine owns the document
     * then), never silently re-targets.
     */
    private suspend fun awaitUi(
        startChannel: MethodChannel,
        action: String,
        args: Map<String, Any?>,
        awaitReply: Boolean,
    ): Any? {
        var attempt = 0
        while (true) {
            try {
                return awaitUiOnce(startChannel, action, args, awaitReply)
            } catch (error: IllegalStateException) {
                val transient =
                    error.message?.contains("handler is not installed") == true
                if (!transient || ++attempt >= 20) throw error
                delay(100)
            }
        }
    }

    private suspend fun awaitUiOnce(
        channel: MethodChannel,
        action: String,
        args: Map<String, Any?>,
        awaitReply: Boolean,
    ): Any? = kotlinx.coroutines.suspendCancellableCoroutine { cont ->
        val gate = ReplyGate()
        fun settle(block: () -> Unit) {
            if (gate.claim()) block()
        }
        cont.invokeOnCancellation { settle { /* cancelled: ignore a late reply */ } }
        onMain {
            if (!cont.isActive) {
                settle { /* cancelled before the post ran */ }
                return@onMain
            }
            // A detach between the channel read and the post means this
            // messenger is gone; fail instead of waiting on a dead handler.
            if (channel !== uiChannel) {
                settle { cont.resumeWithException(IllegalStateException("$action owner changed")) }
                return@onMain
            }
            runCatching {
                channel.invokeMethod(action, args, object : MethodChannel.Result {
                    override fun success(reply: Any?) = settle {
                        if (awaitReply) cont.resume(reply) else cont.resume(null)
                    }

                    override fun error(code: String, message: String?, details: Any?) = settle {
                        cont.resumeWithException(
                            IllegalStateException("$action: $code ${message.orEmpty()}"),
                        )
                    }

                    override fun notImplemented() = settle {
                        cont.resumeWithException(
                            IllegalStateException("$action handler is not installed"),
                        )
                    }
                })
            }.onFailure { failure ->
                settle { cont.resumeWithException(failure) }
            }
        }
    }
}
