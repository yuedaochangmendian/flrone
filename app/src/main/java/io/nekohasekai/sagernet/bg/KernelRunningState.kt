package io.nekohasekai.sagernet.bg

import android.os.Handler
import android.os.Looper
import io.flrone.bridge.FlroneKernel
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs

/**
 * The one place that turns a kernel running fact into a service state transition.
 *
 * Both bridges (the UI's `io.flrone/box` and the headless `io.flrone/service`)
 * report `state.markRunning` / `state.clearRunning`, and the native tile path
 * does the same after a successful `NativeCoreOwner.start`. The fact and the
 * state rule used to be written twice in ServiceBridge; a third writer would
 * drift sooner or later, so [markRunning] and [clearRunning] own the combined
 * step now.
 *
 * The kernel fact is written on the caller's thread (an IO/settings write),
 * while the state transition is posted to the main looper — the same thread
 * every other state transition uses, so the read-then-promote cannot interleave
 * with a stop. Both halves are injectable so a JVM test can pin the promote /
 * clear / no-service cases without a notification, a tile or an Android looper.
 */
object KernelRunningState {

    /** Posts the state half to the main thread. Replaced in JVM tests. */
    internal var postState: (() -> Unit) -> Unit = { block ->
        val looper = Looper.getMainLooper()
        if (looper != null && Looper.myLooper() != looper) Handler(looper).post(block)
        else block()
    }

    /** Writes the kernel's running fact and promotes a start waiting for it. */
    fun markRunning(ids: List<Long>) {
        FlroneKernel.markRunning(ids)
        postState { apply(true) }
    }

    /** Writes the kernel's stopped fact and applies the same stop rule. */
    fun clearRunning() {
        FlroneKernel.clearRunning()
        postState { apply(false) }
    }

    /**
     * Applies the state half. Reads [DataStore.baseService] at the time the
     * posted block runs, not when the kernel fact was written — a stop could
     * have landed in between, and the rule then correctly does nothing.
     */
    fun apply(running: Boolean): Boolean = apply(running, DataStore.baseService)

    /** Pure state step, separated for a JVM test with a fake service. */
    internal fun apply(running: Boolean, service: BaseService.Interface?): Boolean {
        if (service == null) return false
        val data = service.data
        return apply(
            running,
            { data.kernelRunning = it },
            { data.state },
            { data.changeState(it) },
            { service.stopRunner() },
        )
    }

    /**
     * The rule in its purest form: the current state, plus the three effects
     * (kernel fact, state write, stop). Kept internal so a JVM test can pin
     * promote / clear / no-service without a real Service or Context.
     */
    internal fun apply(
        running: Boolean,
        writeKernelRunning: (Boolean) -> Unit,
        readState: () -> BaseService.State,
        changeState: (BaseService.State) -> Unit,
        stop: () -> Unit,
    ): Boolean {
        writeKernelRunning(running)
        val state = readState()
        return if (running) {
            if (ServiceStateRules.canPromoteToConnected(state)) {
                changeState(BaseService.State.Connected)
                true
            } else {
                // The report is still recorded for startProxyBody's tail (it may not have run
                // yet); an already-connected or already-stopped service has nothing to promote.
                Logs.i("kernelState: kernel reported running in state $state")
                false
            }
        } else {
            if (ServiceStateRules.shouldStopAfterKernelStopped(state)) {
                Logs.i("kernelState: the core never came up; stopping the service")
                stop()
                true
            } else {
                false
            }
        }
    }
}
