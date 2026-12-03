package io.flrone.core

import org.json.JSONObject

/**
 * The kernel's process-wide test control that needs no instance handle.
 *
 * `stop_tests` resolves the Go side's current test run by itself, so the old
 * per-instance handle wrapper (`start`/`close`/`updateRuleSets`/`localDNSFailure`/
 * `queryOutboundStats`/`querySpeedTest` and the `handle` field) is gone: after
 * the service engine was removed nothing constructed a `CoreInstance`, and the
 * FFI driver crosses the C ABI directly instead. The companion below is the one
 * live entry point; [querySpeedTest] stays as the host's process-wide snapshot
 * call.
 */
class CoreInstance private constructor() {

    companion object {
        fun stopTests() {
            CoreHost.call("stop_tests")
        }
    }
}

/** The kernel's current speed-test snapshot, independent of any instance handle. */
fun querySpeedTest(): SpeedTest {
    val data = CoreHost.call("query_speed_test") as? JSONObject ?: return SpeedTest()
    return SpeedTest(
        tag = data.optString("tag"),
        dlSpeed = data.optString("dlSpeed"),
        ulSpeed = data.optString("ulSpeed"),
        latency = data.optInt("latency"),
        serverName = data.optString("serverName"),
        serverCountry = data.optString("serverCountry"),
        error = data.optString("error"),
        cancelled = data.optBoolean("cancelled"),
        dlBytes = data.optLong("dlBytes"),
        ulBytes = data.optLong("ulBytes"),
        running = data.optBoolean("running"),
    )
}

data class SpeedTest(
    val tag: String = "",
    val dlSpeed: String = "",
    val ulSpeed: String = "",
    val latency: Int = 0,
    val serverName: String = "",
    val serverCountry: String = "",
    val error: String = "",
    val cancelled: Boolean = false,
    val dlBytes: Long = 0L,
    val ulBytes: Long = 0L,
    val running: Boolean = false,
)
