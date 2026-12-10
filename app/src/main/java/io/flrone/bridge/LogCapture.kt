package io.flrone.bridge

import org.json.JSONObject

/**
 * The log-capture gate (`openLogs`, the Logs screen's toolbar toggle).
 *
 * Capture is opt-in and off by default, the FlClash contract the preference was
 * written for: while it is off nothing is recorded — the core's lines are not
 * written to `core.log`, and no logcat reader runs. The preference itself lives
 * in the Dart-owned `flrone_ui` document; this object only holds the process-wide
 * verdict every writer and reader consults, so a tile/boot start that has no
 * Flutter engine still captures what the last UI session asked for.
 */
object LogCapture {

    const val PREFERENCE_KEY = "openLogs"

    /** Off until a stored preference or the bridge says otherwise. */
    @Volatile
    var enabled: Boolean = false
        private set

    /** Applies a preference write; an absent or non-boolean value means off. */
    fun set(value: Any?) {
        enabled = value == true
    }

    /**
     * Reads the verdict from the stored preferences document (the JSON text
     * under [FlronePreferences.DOCUMENT_KEY]). A missing or unparsable document
     * means off — capture never starts on a guess.
     */
    fun fromStoredDocument(stored: String?): Boolean {
        if (stored.isNullOrBlank()) return false
        return runCatching { JSONObject(stored).optBoolean(PREFERENCE_KEY, false) }.getOrDefault(false)
    }
}
