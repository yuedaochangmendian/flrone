package io.flrone.flutter

import android.annotation.SuppressLint
import android.content.Context
import android.content.SharedPreferences
import io.flrone.bridge.BootGate
import io.flrone.bridge.FlroneBackup
import io.flrone.bridge.FlronePreferences
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.ktx.Logs
import org.json.JSONArray
import org.json.JSONObject

/**
 * The one-document storage behind [FlroneUiStore].
 *
 * Structured as a seam (KB-09): the store's read-modify-write serialisation is
 * what the JVM tests drive, without an Android Context or SharedPreferences.
 * Production is [SharedPreferencesDocumentStore].
 */
internal interface UiDocumentStore {

    /** The raw JSON text stored under [key], or null. */
    fun get(key: String): String?

    /**
     * Applies [edits] as ONE transaction (null removes the key) and answers
     * whether the write landed: `commit` is synchronous, `apply` only orders the
     * in-memory change and flushes later.
     */
    fun apply(edits: Map<String, String?>, synchronous: Boolean): Boolean
}

/** The production [UiDocumentStore]: the `flrone_ui` SharedPreferences document. */
private class SharedPreferencesDocumentStore(
    private val preferences: SharedPreferences,
) : UiDocumentStore {

    override fun get(key: String): String? = preferences.getString(key, null)

    @SuppressLint("ApplySharedPref") // D-09: the restore path must be on disk, not queued.
    override fun apply(edits: Map<String, String?>, synchronous: Boolean): Boolean {
        val editor = preferences.edit()
        for ((key, value) in edits) {
            if (value == null) editor.remove(key) else editor.putString(key, value)
        }
        return if (synchronous) {
            editor.commit()
        } else {
            editor.apply()
            true
        }
    }
}

/**
 * Serialises every read-modify-write of the three JSON documents (KB-09). One object for the whole
 * process, not one per store: the backing `flrone_ui` SharedPreferences document is process-wide,
 * so a second store (a bridge re-attached to a cached engine) must serialise on the same lock or
 * the lost-update race KB-09 fixed comes back.
 */
private val documentLock = Any()

/**
 * The Flrone interface documents (preferences, settings, quality) behind one store.
 *
 * The bridge keeps the payload/business rules (settings overlays, wire shaping, event pushes);
 * this class owns only the `flrone_ui` document store and the mirrors that must be replayed
 * whenever the preference document is rewritten. Both mirroring sites (a normal write and a
 * rollback) are kept here so they cannot drift apart.
 *
 * KB-09: every read-modify-write sequence runs under [documentLock]. The callers are spread over
 * the platform thread and IO workers (`preferences.set`, `settings.patch`, the quality probe), and
 * two merges that both read the old document would otherwise drop one update. The mirror side
 * effects stay inside the same critical section so the derived boot marker/theme always describe
 * the document that was just written.
 */
internal class FlroneUiStore(
    private val documents: UiDocumentStore,
    private val mirrorBootMarker: (Any?) -> Unit = {},
    private val applyNightTheme: (String) -> Unit = {},
    private val applyLogCapture: (Any?) -> Unit = {},
) {

    constructor(appContext: Context) : this(
        documents = SharedPreferencesDocumentStore(FlronePreferences.open(appContext)),
        mirrorBootMarker = { value ->
            if (!BootGate.mirror(BootGate.mirrorFile(appContext.filesDir), value)) {
                Logs.w("preferences: could not mirror the boot marker")
            }
        },
        applyNightTheme = ::applyNightThemeToDataStore,
        applyLogCapture = io.flrone.bridge.LogCapture::set,
    )

    /** Preferences are one JSON document so bool, number, list and nested map types survive the round trip. */
    fun writePreferences(values: Map<String, Any?>): Map<String, Any?> =
        synchronized(documentLock) { writePreferencesLocked(values, synchronous = false) }

    /**
     * D-09: the restore path writes through [commit], not [apply]. The restore
     * emits "Restore complete" right after these writes; an `apply` only
     * guarantees the in-memory update, so a crash right after "Restore
     * complete" could leave half of the three UI documents on disk. The
     * rollback path always used `commit` for the same reason.
     */
    fun writePreferencesSync(values: Map<String, Any?>): Map<String, Any?> =
        synchronized(documentLock) { writePreferencesLocked(values, synchronous = true) }

    private fun writePreferencesLocked(
        values: Map<String, Any?>,
        synchronous: Boolean,
    ): Map<String, Any?> {
        val merged = readJsonMap(PREFERENCES_KEY).toMutableMap()
        values.forEach { (key, value) ->
            if (value == null) merged.remove(key) else merged[key] = value
        }
        writeJsonMap(PREFERENCES_KEY, merged, synchronous = synchronous)
        // Boot guard (wave 4): the engine's 300 ms automatic start is gated on the launch marker,
        // and a tile/boot start holds no Flutter engine to read this document from. Mirror the one
        // preference to documents/boot_guard.json for BaseService (`BootGate.PREFERENCE_KEY` is
        // Dart's `BootGuard.preferenceKey`). Best effort: without the mirror the gate stays open,
        // which is exactly the pre-gate behaviour.
        mirrorBootMarker(merged[BootGate.PREFERENCE_KEY])
        // The app's light/dark choice lives in these prefs, but the native screens
        // that outlive Flutter (UpdateActivity, the notification's SwitchActivity)
        // are themed from DataStore.nightTheme, which nothing else writes. Mirror
        // the choice so those screens stop ignoring it.
        (values["theme"] as? String)?.let(applyNightTheme)
        // The capture verdict every core-log writer consults. Read from the MERGED
        // document, not the patch: a restore that omits the key removes it, and
        // capture must fall back to off rather than keep the previous session's on.
        applyLogCapture(merged[io.flrone.bridge.LogCapture.PREFERENCE_KEY])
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

    /** The raw JSON string behind the preferences document a full-scope restore rewrites. */
    fun uiDocSnapshot(): Map<String, String?> = synchronized(documentLock) {
        mapOf("uiPreferences" to documents.get(PREFERENCES_KEY))
    }

    /**
     * Outcome of a rollback: [restored] is the preference wire captured immediately after
     * the commit (null when nothing was written or the write failed), so the bridge can emit
     * the same state events at the same point without a second, racy read.
     */
    data class RestoreResult(val note: String, val restored: Map<String, Any?>?)

    /**
     * Puts the preferences document back after a later restore step failed, then
     * re-runs the mirrors `writePreferences` maintains (the boot marker and
     * the night theme are derived from this document). A commit (not apply)
     * makes the rollback synchronous, so the note the caller appends describes
     * what actually landed. No events are emitted here: the bridge publishes
     * them once the caller has this result.
     *
     * The settings document is not part of this: its rollback is the host
     * document snapshot (`settings.documents.snapshot`/`.restore`), and the old
     * `uiSettings` overlay no longer exists.
     */
    fun restoreUiDocSet(args: Map<String, Any?>): RestoreResult = synchronized(documentLock) {
        val documentsByArgument = listOf(
            "uiPreferences" to PREFERENCES_KEY,
        )
        if (documentsByArgument.none { args.containsKey(it.first) }) {
            // A caller that predates the UI capture: leave the UI documents
            // alone rather than reading every key as "absent before".
            return@synchronized RestoreResult("", null)
        }
        val edits = LinkedHashMap<String, String?>()
        for ((argument, key) in documentsByArgument) {
            when (val raw = args[argument]) {
                is String -> edits[key] = raw
                null -> edits[key] = null
                else -> return@synchronized RestoreResult(
                    "The previous UI documents could not be restored " +
                        "(unexpected $argument payload); the restored ones are still in place.",
                    null,
                )
            }
        }
        // KB-09: one editor transaction for the document: a concurrent write
        // cannot interleave with a half-applied rollback.
        if (!documents.apply(edits, synchronous = true)) {
            return@synchronized RestoreResult(
                "The previous UI documents could not be restored; " +
                    "the restored ones are still in place.",
                null,
            )
        }
        val restored = readJsonMap(PREFERENCES_KEY)
        mirrorBootMarker(restored[BootGate.PREFERENCE_KEY])
        (restored["theme"] as? String)?.let(applyNightTheme)
        RestoreResult("The previous UI documents were restored.", restored)
    }

    /**
     * Read-modify-write one document under the store's lock (KB-09).
     * [transform] mutates the wire map; the result is written back and returned.
     * Callers that used to read and write on their own thread (`settings.patch`,
     * the quality cache) go through here so their merge cannot be lost against a
     * concurrent writer.
     */
    fun updateMap(key: String, transform: (MutableMap<String, Any?>) -> Unit): Map<String, Any?> =
        synchronized(documentLock) {
            val merged = readJsonMap(key).toMutableMap()
            transform(merged)
            writeJsonMap(key, merged)
            merged
        }

    /** Public read of one JSON document; the business layer never sees SharedPreferences directly. */
    fun readMap(key: String): Map<String, Any?> = synchronized(documentLock) { readJsonMap(key) }

    /**
     * Public write of one JSON document. The caller owns the merge semantics, so
     * a read-merge-write must go through [updateMap] instead (KB-09).
     */
    fun writeMap(key: String, values: Map<String, Any?>) =
        synchronized(documentLock) { writeJsonMap(key, values) }

    /** D-09: the synchronous (commit) write the restore path uses. */
    fun writeMapSync(key: String, values: Map<String, Any?>) =
        synchronized(documentLock) { writeJsonMap(key, values, synchronous = true) }

    /** Callers must hold [documentLock]. */
    private fun readJsonMap(key: String): Map<String, Any?> {
        val stored = documents.get(key) ?: return emptyMap()
        return runCatching {
            when (val parsed = FlroneBackup.jsonToWire(JSONObject(stored))) {
                is Map<*, *> -> parsed.entries.associate { it.key.toString() to it.value }
                else -> emptyMap()
            }
        }.getOrDefault(emptyMap())
    }

    /** Callers must hold [documentLock]. */
    private fun writeJsonMap(
        key: String,
        values: Map<String, Any?>,
        synchronous: Boolean = false,
    ) {
        val json = JSONObject()
        values.forEach { (name, value) -> json.put(name, wireToJson(value)) }
        documents.apply(mapOf(key to json.toString()), synchronous)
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

        /**
         * The retirement-time overlay document. `settingsWire` no longer reads
         * it and nothing writes it any more; it survives only so
         * [io.flrone.flutter.FlronePlatformBridge]'s one-time fold can migrate
         * the keys an older install left there into `settings.json`.
         */
        const val SETTINGS_KEY = "settings"

        // The WebDAV account lives under this key in the preferences document;
        // it is device-local and never goes into a backup. Dart is its only writer.
        const val WEBDAV_ACCOUNT_KEY = "webdavAccount"
    }
}

/** The production theme mirror: the native screens read `DataStore.nightTheme`. */
private fun applyNightThemeToDataStore(theme: String) {
    val mode = when (theme) {
        "light" -> 2   // MODE_NIGHT_NO
        "dark" -> 1    // MODE_NIGHT_YES
        else -> 0      // MODE_NIGHT_FOLLOW_SYSTEM
    }
    if (DataStore.nightTheme != mode) DataStore.nightTheme = mode
}
