package io.flrone.bridge

import io.flrone.core.CoreHost
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import org.json.JSONObject

/**
 * The native half of `DeferredRuleSets`: fetches the rule-sets a deferred
 * tile/boot/always-on start left empty.
 *
 * The Dart kernel driver owns this retry on the UI path
 * (`kernel_service.dart: _updateRuleSetsAfterStart`). A native start has no
 * Dart isolate, so the same 15 s / 60 s / 300 s schedule runs here against the
 * process-level [NativeCoreOwner] handle. The loop stops as soon as a round
 * reports no failures, or when the handle is no longer the owner's running core
 * (a restart/replacement supersedes this config).
 *
 * The update goes through the existing JSON host call
 * (`instance_update_rule_sets`) — no new JNI export and no Go action.
 */
internal object NativeRuleSetUpdate {

    /** Same pauses as `KernelService._updateRuleSetsAfterStart`. */
    internal val pausesMs = longArrayOf(15_000L, 60_000L, 300_000L)

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    /**
     * Starts one retry loop for [handle]. Idempotence is not required: two loops
     * for the same handle both stop at the first successful round, and the core
     * updater is safe to call again.
     */
    fun schedule(handle: Long) {
        if (handle <= 0L) return
        scope.launch {
            for (pause in pausesMs) {
                delay(pause)
                val owner = NativeCoreOwner.process()
                if (!owned(handle, owner.nativeHandle, owner.isRunning)) return@launch
                val update = try {
                    CoreHost.call(
                        "instance_update_rule_sets",
                        JSONObject().put("handle", handle),
                    ) as? JSONObject
                } catch (error: Throwable) {
                    Logs.w("nativeRuleSets: update stopped: ${error.javaClass.simpleName}")
                    return@launch
                }
                if (update == null) {
                    Logs.w("nativeRuleSets: update answered no result; stopping")
                    return@launch
                }
                val updated = update.optInt("updated")
                val failures = update.optString("error")
                Logs.i(
                    "nativeRuleSets: $updated downloaded; failures: " +
                        failures.ifEmpty { "none" },
                )
                if (failures.isEmpty()) break
            }
            // Upstream `route_auto_update`: keep refreshing every N minutes while
            // this handle stays the owner's running core. Negative or zero means
            // "on start only", which the ladder above already did.
            val minutes = DataStore.routeAutoUpdate
            if (minutes <= 0) return@launch
            val intervalMs = minutes.toLong() * 60_000L
            while (true) {
                delay(intervalMs)
                val owner = NativeCoreOwner.process()
                if (!owned(handle, owner.nativeHandle, owner.isRunning)) return@launch
                val update = try {
                    CoreHost.call(
                        "instance_update_rule_sets",
                        JSONObject().put("handle", handle),
                    ) as? JSONObject
                } catch (error: Throwable) {
                    Logs.w("nativeRuleSets: periodic refresh stopped: ${error.javaClass.simpleName}")
                    return@launch
                }
                if (update == null) return@launch
                Logs.i(
                    "nativeRuleSets: periodic refresh, ${update.optInt("updated")} updated; " +
                        "failures: ${update.optString("error").ifEmpty { "none" }}",
                )
            }
        }
    }

    /**
     * The handle must still be the owner's running core. Pure so the
     * restart/replacement stop rule is JVM-testable.
     */
    internal fun owned(handle: Long, ownerHandle: Long, running: Boolean): Boolean =
        handle > 0L && running && ownerHandle == handle
}
