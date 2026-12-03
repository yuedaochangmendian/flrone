package io.flrone.bridge

import android.app.ActivityManager
import android.content.Context

/**
 * `ActivityManager.isLowRamDevice`: Android's own low-memory class for this device.
 *
 * Cached for the life of the process — the flag cannot change at runtime — because the
 * bridge cadence and the widget speed gate both consult it up to once a second. A device
 * that cannot answer (a JVM unit test, a stub context) is treated as a normal-RAM device:
 * the slower cadence is an optimization, never a correctness gate.
 */
object LowRamDevice {

    @Volatile
    private var cached: Boolean? = null

    fun of(context: Context): Boolean {
        cached?.let { return it }
        val low = runCatching {
            (context.applicationContext.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager)
                .isLowRamDevice
        }.getOrDefault(false)
        cached = low
        return low
    }
}
