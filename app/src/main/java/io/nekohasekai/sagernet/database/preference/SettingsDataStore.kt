package io.nekohasekai.sagernet.database.preference

/**
 * The typed key/value surface the app's settings and transient stores share.
 *
 * This is the first-party replacement for the AndroidX preference data-store type: the app no
 * longer ships a preference screen, but the two-argument getters, the typed setters, and the
 * [ktx/Preferences.kt] delegates are still the storage contract used by [SettingsStore] and
 * [MemoryPreferenceDataStore]. Only members actually implemented or called by this app are
 * declared here.
 */
abstract class SettingsDataStore {

    abstract fun getString(key: String, defValue: String?): String?
    abstract fun getBoolean(key: String, defValue: Boolean): Boolean
    abstract fun getInt(key: String, defValue: Int): Int
    abstract fun getLong(key: String, defValue: Long): Long
    abstract fun getFloat(key: String, defValue: Float): Float
    abstract fun getStringSet(key: String, defValues: MutableSet<String>?): MutableSet<String>?

    abstract fun putString(key: String, value: String?)
    abstract fun putBoolean(key: String, value: Boolean)
    abstract fun putInt(key: String, value: Int)
    abstract fun putLong(key: String, value: Long)
    abstract fun putFloat(key: String, value: Float)
    abstract fun putStringSet(key: String, values: MutableSet<String>?)
}
