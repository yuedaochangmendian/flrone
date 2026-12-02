package io.flrone.flutter

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flrone.bridge.ReplyGate
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.sagernet.ktx.Logs
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * One subscription command surface for BOTH engines (W1 follow-up to the
 * single-writer move).
 *
 * W1 made the UI engine the primary owner of `documents/profiles.json` and
 * gated the service engine's own writer (`DocumentOwner.ownerRetired`) — but
 * the queue stayed in the service engine, so every automatic poll, tile-boot
 * refresh and editor create failed loudly while the UI was attached. The queue
 * now lives with the owner (the UI engine hosts the same Dart
 * `SubscriptionRuntime` the service worker ran); this router is the dispatch
 * half on the Kotlin side:
 *
 *   * **UI attached** → the command rides the `io.flrone/ui_subscriptions`
 *     channel to the UI engine's queue (`ui_engine.dart` installs the Dart
 *     handler for exactly these methods). NOT the `io.flrone/box` channel:
 *     that one is Dart→Kotlin only — its Dart side never installs a handler,
 *     so a command sent there would come back `notImplemented` forever.
 *   * **no UI engine** (a tile/boot window with the dormant service engine as
 *     the fallback owner) → the same command rides the `io.flrone/service`
 *     channel exactly as before ([ServiceBridge.requestSubscription]);
 *   * **neither engine attached** → the reply fails loudly (WorkManager's
 *     `Result.retry()` and the editor's error dialog own the retry) — never a
 *     silent no-op.
 *
 * There is deliberately no business logic here: routing + delivery only. The
 * queue state machine, the reports and the document edits live in Dart.
 */
internal object SubscriptionRouter {

    /** The bounded wait for the UI engine's Dart handler to install itself. */
    @Volatile
    internal var uiAttachTimeoutMs: Long = 2_000L

    /**
     * The UI engine's subscription command channel, built on the messenger
     * `FlronePlatformBridge.attach` registered. Null before attach or after
     * close, so a closing UI never receives a new command and the router
     * falls back to the service engine. The channel carries ONLY the five
     * `subscription.*` commands; the Dart handler refuses anything else.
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
        // No UI queue (the engine may not even exist): the service fallback
        // path. ServiceBridge fails the reply itself when its channel is gone.
        Logs.i("subscription: $action routed to the service engine queue")
        if (awaitReply) {
            dispatchAwaitToService(action, args, result)
        } else {
            ServiceBridge.requestSubscription(action, args)
            result.success(null)
        }
    }

    /**
     * The UI-attached delivery. The Dart handler is installed a moment after
     * the bridge attaches; a command in that window retries briefly rather
     * than surfacing "handler is not installed" (the same bounded wait the
     * document writes give the owner election). The reply settles exactly once
     * ([ReplyGate]), on the caller's [result].
     */
    private fun dispatchToUi(
        result: MethodChannel.Result,
        action: String,
        args: Map<String, Any?>,
        awaitReply: Boolean,
    ) {
        ServiceBridgeScope.launch {
            val settled = CompletableDeferred<Unit>()
            val gate = ReplyGate()
            fun settle(block: () -> Unit) {
                if (gate.claim()) {
                    block()
                    settled.complete(Unit)
                }
            }
            val deadline = System.currentTimeMillis() + uiAttachTimeoutMs
            try {
                while (true) {
                    val channel = uiChannel
                    if (channel == null) {
                        // The UI detached mid-dispatch: the service engine (if
                        // any) is the document owner again; fail this reply so
                        // the caller's retry picks the right engine.
                        throw IllegalStateException(
                            "$action was never delivered: the UI engine detached",
                        )
                    }
                    var handlerMissing = false
                    onMain {
                        if (channel !== uiChannel) {
                            settle { /* a stale channel: nothing to deliver */ }
                            return@onMain
                        }
                        runCatching {
                            channel.invokeMethod(action, args, object : MethodChannel.Result {
                                override fun success(reply: Any?) {
                                    if (awaitReply) settle { result.success(reply) }
                                    else settle { result.success(null) }
                                }

                                override fun error(
                                    code: String,
                                    message: String?,
                                    details: Any?,
                                ) = settle { result.error(code, message, details) }

                                override fun notImplemented() = settle {
                                    handlerMissing = true
                                    if (awaitReply) result.error(
                                        "failed",
                                        "$action handler is not installed",
                                        null,
                                    )
                                }
                            })
                        }.onFailure { failure ->
                            settle { result.error("failed", failure.message ?: "$action failed", null) }
                        }
                    }
                    settled.await()
                    if (!handlerMissing) return@launch
                    // The Dart handler raced this command's delivery. Retry
                    // within the bounded window instead of failing a command
                    // the UI engine WILL be able to run in a moment.
                    if (System.currentTimeMillis() >= deadline) {
                        if (awaitReply && gate.claim()) {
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
                if (gate.claim()) {
                    result.error("failed", e.message ?: "$action failed", null)
                }
            }
        }
    }

    /** Avoid a redundant main-looper hop when the caller already runs there. */
    private inline fun onMain(crossinline block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block()
        else Handler(Looper.getMainLooper()).post { block() }
    }

    /** The awaitable service delivery (the poller's reply semantics). */
    private fun dispatchAwaitToService(
        action: String,
        args: Map<String, Any?>,
        result: MethodChannel.Result,
    ) {
        ServiceBridgeScope.launch {
            try {
                result.success(ServiceBridge.requestSubscriptionAwait(action, args))
            } catch (e: Throwable) {
                result.error("failed", e.message ?: "$action failed", null)
            }
        }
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
        Logs.i("subscription: $action routed to the service engine queue")
        ServiceBridge.requestSubscription(action, args)
    }

    /**
     * Awaitable [dispatch] for Kotlin callers (the poller's refreshMany, the
     * editor's create): the reply settles only after the owning queue idled,
     * exactly like the old [ServiceBridge.requestSubscriptionAwait] contract.
     */
    suspend fun dispatchSuspendAwait(action: String, args: Map<String, Any?>): Any? {
        val channel = uiChannel
        if (channel != null) {
            Logs.i("subscription: $action routed to the UI engine queue")
            return awaitUi(channel, action, args, awaitReply = true)
        }
        Logs.i("subscription: $action routed to the service engine queue")
        return ServiceBridge.requestSubscriptionAwait(action, args)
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
