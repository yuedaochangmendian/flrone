package io.flrone.flutter

import android.content.Context
import io.flrone.bridge.BootGate
import io.flrone.bridge.FlroneBackup
import io.flrone.bridge.FlronePreferences
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs
import org.json.JSONArray
import org.json.JSONObject

/**
 * The Flrone interface documents (preferences, settings, quality) behind one store.
 *
 * The bridge keeps the payload/business rules (settings overlays, wire shaping, event pushes);
 * this class owns only the `flrone_ui` SharedPreferences document and the mirrors that must be
 * replayed whenever the preference document is rewritten. Both mirroring sites (a normal write
 * and a rollback) are kept here so they cannot drift apart.
 */
internal class FlroneUiStore(private val appContext: Context) {

    private val preferences = FlronePreferences.open(appContext)

    /** Preferences are one JSON document so bool, number, list and nested map types survive the round trip. */
    fun writePreferences(values: Map<String, Any?>): Map<String, Any?> =
        writePreferences(values, synchronous = false)

    /**
     * D-09: the restore path writes through [commit], not [apply]. The restore
     * emits "Restore complete" right after these writes; an `apply` only
     * guarantees the in-memory update, so a crash right after "Restore
     * complete" could leave half of the three UI documents on disk. The
     * rollback path always used `commit` for the same reason.
     */
    fun writePreferencesSync(values: Map<String, Any?>): Map<String, Any?> =
        writePreferences(values, synchronous = true)

    private fun writePreferences(
        values: Map<String, Any?>,
        synchronous: Boolean,
    ): Map<String, Any?> {
        val merged = readPreferences().toMutableMap()
        values.forEach { (key, value) ->
            if (value == null) merged.remove(key) else merged[key] = value
        }
        writeJsonMap(PREFERENCES_KEY, merged, synchronous = synchronous)
        // Boot guard (wave 4): the engine's 300 ms automatic start is gated on the launch marker,
        // and a tile/boot start holds no Flutter engine to read this document from. Mirror the one
        // preference to documents/boot_guard.json for BaseService (`BootGate.PREFERENCE_KEY` is
        // Dart's `BootGuard.preferenceKey`). Best effort: without the mirror the gate stays open,
        // which is exactly the pre-gate behaviour.
        if (!BootGate.mirror(BootGate.mirrorFile(appContext.filesDir), merged[BootGate.PREFERENCE_KEY])) {
            Logs.w("preferences: could not mirror the boot marker")
        }
        // The app's light/dark choice lives in these prefs, but the native screens
        // that outlive Flutter (UpdateActivity, the notification's SwitchActivity)
        // are themed from DataStore.nightTheme, which nothing else writes. Mirror
        // the choice so those screens stop ignoring it.
        (values["theme"] as? String)?.let { theme ->
            val mode = when (theme) {
                "light" -> 2   // MODE_NIGHT_NO
                "dark" -> 1    // MODE_NIGHT_YES
                else -> 0      // MODE_NIGHT_FOLLOW_SYSTEM
            }
            if (DataStore.nightTheme != mode) DataStore.nightTheme = mode
        }
        return merged
    }

    fun readPreferences(): Map<String, Any?> = readMap(PREFERENCES_KEY)

    /**
     * Preferences embedded in a backup's `flrone_ui` meta. The account carries a
     * password and is device-local (SettingsRegistry.DEVICE_LOCAL_KEYS): it must not
     * travel in a .thrbackup or a local JSON export, and a restore must not overwrite
     * this device's account. The legacy Room fold/tombstone that needed a second
     * device-local key was retired with the Room chain.
     */
    fun readPreferencesForBackup(): Map<String, Any?> =
        readPreferences().filterKeys { it != WEBDAV_ACCOUNT_KEY }

    /** The raw JSON strings behind the three documents a full-scope restore rewrites. */
    fun uiDocSnapshot(): Map<String, String?> = mapOf(
        "uiPreferences" to preferences.getString(PREFERENCES_KEY, null),
        "uiSettings" to preferences.getString(SETTINGS_KEY, null),
        "uiQuality" to preferences.getString(QUALITY_KEY, null),
    )

    /**
     * Outcome of a rollback: [restored] is the preference wire captured immediately after
     * the commit (null when nothing was written or the write failed), so the bridge can emit
     * the same state events at the same point without a second, racy read.
     */
    data class RestoreResult(val note: String, val restored: Map<String, Any?>?)

    /**
     * Puts the three UI documents back after a later restore step failed, then
     * re-runs the mirrors `writePreferences` maintains (the boot marker and
     * the night theme are derived from these documents). A commit (not apply)
     * makes the rollback synchronous, so the note the caller appends describes
     * what actually landed. No events are emitted here: the bridge publishes
     * them once the caller has this result.
     */
    fun restoreUiDocSet(args: Map<String, Any?>): RestoreResult {
        val documents = listOf(
            "uiPreferences" to PREFERENCES_KEY,
            "uiSettings" to SETTINGS_KEY,
            "uiQuality" to QUALITY_KEY,
        )
        if (documents.none { args.containsKey(it.first) }) {
            // A caller that predates the UI capture: leave the UI documents
            // alone rather than reading every key as "absent before".
            return RestoreResult("", null)
        }
        val edit = preferences.edit()
        for ((argument, key) in documents) {
            when (val raw = args[argument]) {
                is String -> edit.putString(key, raw)
                null -> edit.remove(key)
                else -> return RestoreResult(
                    "The previous UI documents could not be restored " +
                        "(unexpected $argument payload); the restored ones are still in place.",
                    null,
                )
            }
        }
        if (!edit.commit()) {
            return RestoreResult(
                "The previous UI documents could not be restored; " +
                    "the restored ones are still in place.",
                null,
            )
        }
        val restored = readPreferences()
        if (!BootGate.mirror(BootGate.mirrorFile(appContext.filesDir), restored[BootGate.PREFERENCE_KEY])) {
            Logs.w("preferences: could not mirror the boot marker during rollback")
        }
        (restored["theme"] as? String)?.let { theme ->
            val mode = when (theme) {
                "light" -> 2   // MODE_NIGHT_NO
                "dark" -> 1    // MODE_NIGHT_YES
                else -> 0      // MODE_NIGHT_FOLLOW_SYSTEM
            }
            if (DataStore.nightTheme != mode) DataStore.nightTheme = mode
        }
        return RestoreResult("The previous UI documents were restored.", restored)
    }

    /** Public read of one JSON document; the business layer never sees SharedPreferences directly. */
    fun readMap(key: String): Map<String, Any?> = readJsonMap(key)

    /** Public write of one JSON document; merge semantics belong to the caller. */
    fun writeMap(key: String, values: Map<String, Any?>) =
        writeJsonMap(key, values)

    /** D-09: the synchronous (commit) write the restore path uses. */
    fun writeMapSync(key: String, values: Map<String, Any?>) =
        writeJsonMap(key, values, synchronous = true)

    private fun readJsonMap(key: String): Map<String, Any?> {
        val stored = preferences.getString(key, null) ?: return emptyMap()
        return runCatching {
            when (val parsed = FlroneBackup.jsonToWire(JSONObject(stored))) {
                is Map<*, *> -> parsed.entries.associate { it.key.toString() to it.value }
                else -> emptyMap()
            }
        }.getOrDefault(emptyMap())
    }

    private fun writeJsonMap(
        key: String,
        values: Map<String, Any?>,
        synchronous: Boolean = false,
    ) {
        val json = JSONObject()
        values.forEach { (name, value) -> json.put(name, wireToJson(value)) }
        val editor = preferences.edit().putString(key, json.toString())
        if (synchronous) editor.commit() else editor.apply()
    }

    private fun wireToJson(value: Any?): Any = when (value) {
        null -> JSONObject.NULL
        JSONObject.NULL, is JSONObject, is JSONArray -> value
        is Boolean, is Number, is String -> value
        is Map<*, *> -> JSONObject(value.entries.associate { it.key.toString() to wireToJson(it.value) })
        is Collection<*> -> JSONArray(value.map(::wireToJson))
        is Array<*> -> JSONArray(value.map(::wireToJson))
        else -> value.toString()
    }

    companion object {
        const val PREFERENCES_KEY = "value"
        const val SETTINGS_KEY = "settings"
        const val QUALITY_KEY = "ipQuality"
        // The WebDAV account lives under this key in the preferences document;
        // it is device-local and never goes into a backup. Dart is its only writer.
        const val WEBDAV_ACCOUNT_KEY = "webdavAccount"
    }
}
