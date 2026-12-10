package io.flrone.bridge

import android.content.Context
import android.content.SharedPreferences
import java.io.File

/**
 * The UI preference document, once named after B-box.
 *
 * The file keeps its data across the rename: [open] copies a legacy `bbox_ui`
 * document into `flrone_ui` before the old file is removed. Both Flutter
 * engines and the bridge's applied-config record read the same document, so
 * the migration lives here rather than in one caller.
 */
object FlronePreferences {

    const val NAME = "flrone_ui"
    private const val LEGACY_NAME = "bbox_ui"

    /**
     * The SharedPreferences key holding the preferences JSON document.
     * `FlroneUiStore.PREFERENCES_KEY` is the writer's name for the same key;
     * readers outside the `io.flrone.flutter` package (the capture gate at
     * process start) use this one.
     */
    const val DOCUMENT_KEY = "value"

    fun open(context: Context): SharedPreferences {
        val current = context.getSharedPreferences(NAME, Context.MODE_PRIVATE)
        // Opening a missing legacy file would create an empty one, so check the
        // backing XML first; after the migration this path never touches it again.
        val legacyFile = File(context.applicationInfo.dataDir, "shared_prefs/$LEGACY_NAME.xml")
        if (legacyFile.isFile) {
            val legacy = context.getSharedPreferences(LEGACY_NAME, Context.MODE_PRIVATE)
            val legacyValues = legacy.all
            val currentValues = current.all
            if (legacyValues.isNotEmpty()) {
                val editor = current.edit()
                legacyValues.forEach { (key, value) ->
                    if (currentValues.containsKey(key)) return@forEach
                    when (value) {
                        is Boolean -> editor.putBoolean(key, value)
                        is Float -> editor.putFloat(key, value)
                        is Int -> editor.putInt(key, value)
                        is Long -> editor.putLong(key, value)
                        is String -> editor.putString(key, value)
                        is Set<*> -> editor.putStringSet(
                            key,
                            value.filterIsInstance<String>().toSet(),
                        )
                    }
                }
                // Keep the legacy file when the copy did not land: a retry next
                // launch is better than dropping the user's preferences.
                if (!editor.commit()) return current
            }
            runCatching { context.deleteSharedPreferences(LEGACY_NAME) }
        }
        return current
    }
}
