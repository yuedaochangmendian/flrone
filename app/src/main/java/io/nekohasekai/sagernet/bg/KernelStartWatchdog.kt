package io.nekohasekai.sagernet.bg

import kotlinx.coroutines.delay

/**
 * T7-02 / T7-06: the bounded wait between "the service announced `Connecting`" and "somebody
 * actually starts the core".
 *
 * A start can legitimately be waiting for another owner:
 *
 *  * a **START_STICKY restart** (T7-02): the system resumed a run nobody asked for at that
 *    moment, so the service itself must rebuild the core. Before this object existed a sticky
 *    restart with no remembered engine args was classified as a user start, took no start branch
 *    at all and sat in `Connecting` for good — `START_STICKY` promised the system a service that
 *    never came back;
 *  * a **UI hand-off** (T7-06): an automatic start (tile/boot/always-on) that found a UI engine
 *    attached cannot build a config natively — that engine owns the selection document — so the
 *    core can only come from the UI's own start. Failing closed there used to tear the service
 *    down under a start that was already in flight. The request itself travels over the dedicated
 *    start channel ([HandoffChannel.START]); [HandoffChannel.RELOAD] is the older UI build's only
 *    hook and cannot start a stopped core, so that wait normally expires.
 *
 * [await] is the one bounded wait both paths use: it answers as soon as the kernel reports
 * running, as soon as the service stops, as soon as another owner takes the wait over, or when
 * the window expires — which is when the caller fails the start with a visible error instead of
 * leaving a notification that claims a tunnel which does not exist.
 *
 * Pure except for [kotlinx.coroutines.delay]: [now] and [sleep] are seams so a JVM test drives
 * the whole wait with a fake clock instead of blocking for the real window.
 */
internal object KernelStartWatchdog {

    /**
     * A start with no UI engine attached and no native build of its own has nobody left to
     * produce a core: the window only has to cover the process finishing what it already began.
     */
    const val NO_UI_WINDOW_MS = 15_000L

    /**
     * An attached UI engine owns the config and the core, and its start (config build + core
     * start) is the thing being waited for. The UI's own host calls are bounded by a 30 s op
     * timeout, so the hand-off window covers a full start with a slow first build.
     */
    const val UI_HANDOFF_WINDOW_MS = 60_000L

    /** How often the facts are re-read; small enough that the promotion is not visibly delayed. */
    internal const val POLL_MS = 200L

    enum class Outcome {
        /** The kernel reported running (`state.markRunning` landed). */
        RUNNING,

        /** The service started stopping/stopped while waiting; the stop owns the outcome now. */
        STOPPED,

        /** Another owner took the wait over (a UI engine attached to, or detached from, it). */
        SUPERSEDED,

        /** Nothing started the core inside the window; the caller fails the start. */
        TIMED_OUT,
    }

    /**
     * Whether an automatic start whose native build was refused should hand the start to the
     * attached UI engine (T7-06) instead of failing closed. Without an attached engine there is
     * nothing to hand it to, and the honest answer stays "fail closed".
     */
    fun handsOffToUi(uiOwnerAttached: Boolean): Boolean = uiOwnerAttached

    /** Which Kotlin→Dart hook a hand-off asks (t13). */
    enum class HandoffChannel {
        /** The dedicated "please start the core" channel: the UI runs its own start. */
        START,

        /**
         * Only the older reload hook is bound (a UI build before t13): it cannot start a stopped
         * core, so the wait simply expires — exactly the pre-t13 behaviour.
         */
        RELOAD,

        /** Nothing is bound: the UI is gone, so waiting has no point. */
        NONE,
    }

    /**
     * The channel a hand-off uses. The start hook wins because it is the one that can answer the
     * situation: a reload needs a running core, and the hand-off exists precisely because there is
     * none. A `NONE` answer must not wait out the window.
     */
    fun handoffChannel(hasStartChannel: Boolean, hasReloadChannel: Boolean): HandoffChannel =
        when {
            hasStartChannel -> HandoffChannel.START
            hasReloadChannel -> HandoffChannel.RELOAD
            else -> HandoffChannel.NONE
        }

    /**
     * Waits until one of the facts in [Outcome] holds or [windowMs] passes.
     *
     * The order of the checks is the contract: a kernel that reported running wins over a stop
     * that has not been observed yet (the report can land while the stop is being prepared), and
     * a stop wins over the deadline so a stopping service is never failed a second time.
     */
    suspend fun await(
        isRunning: () -> Boolean,
        isStopped: () -> Boolean,
        windowMs: Long,
        isSuperseded: () -> Boolean = { false },
        now: () -> Long = System::currentTimeMillis,
        sleep: suspend (Long) -> Unit = { delay(it) },
        pollMs: Long = POLL_MS,
    ): Outcome {
        val deadline = now() + windowMs
        while (true) {
            if (isRunning()) return Outcome.RUNNING
            if (isStopped()) return Outcome.STOPPED
            if (isSuperseded()) return Outcome.SUPERSEDED
            if (now() >= deadline) return Outcome.TIMED_OUT
            sleep(pollMs)
        }
    }
}
