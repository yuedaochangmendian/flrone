package io.nekohasekai.sagernet.route

import java.io.File
import java.util.regex.Pattern

/** The name → .srs URL map parsed from the bundled `routeprofiles/srslist.h` catalog. */
class RuleSetCatalog(entries: List<Pair<String, String>>) {
    private val map = LinkedHashMap<String, String>()

    init {
        for ((name, url) in entries) if (!map.containsKey(name)) map[name] = url
    }

    private val nameList: List<String> = ArrayList(map.keys)

    val size: Int get() = map.size

    fun urlOf(name: String): String? = map[name]

    fun names(): List<String> = nameList

    /** Case-insensitive: exact match, then prefix matches, then substring matches, each in list order. */
    fun search(query: String, limit: Int): List<Pair<String, String>> {
        if (limit <= 0) return emptyList()
        val q = query.trim()
        if (q.isEmpty()) return map.entries.take(limit).map { it.key to it.value }
        val exact = ArrayList<Pair<String, String>>()
        val prefix = ArrayList<Pair<String, String>>()
        val contains = ArrayList<Pair<String, String>>()
        for ((name, url) in map) {
            when {
                name.equals(q, ignoreCase = true) -> exact.add(name to url)
                name.startsWith(q, ignoreCase = true) -> prefix.add(name to url)
                name.contains(q, ignoreCase = true) -> contains.add(name to url)
            }
        }
        return (exact + prefix + contains).take(limit)
    }

    companion object {
        private val ENTRY = Pattern.compile("\\{\\s*\"([^\"]+)\"\\s*,\\s*\"([^\"]+)\"\\s*\\}")

        /**
         * Makes the APK's [bundled] catalog the runtime one at [file].
         *
         * The runtime `filesDir/routeprofiles/srslist.h` is a cache read by the pure-Dart picker
         * (ADR 0005 phase 3) and the Go config builder. A fresh install has no file; an app update
         * has the previous release's file and must not keep resolving the old URLs forever. The
         * bundled asset is therefore authoritative: write it when the file is missing, empty, or
         * different. An identical file is left untouched.
         *
         * Returns whether the file was written.
         */
        fun seedIfChanged(file: File, bundled: String?): Boolean {
            if (bundled.isNullOrBlank()) return false
            val existing = if (file.isFile && file.length() > 0L) {
                runCatching { file.readText() }.getOrNull()
            } else {
                null
            }
            if (existing == bundled) return false
            if (parseSrsList(bundled).size == 0) return false
            file.parentFile?.mkdirs()
            val temp = File(file.parentFile, "${file.name}.tmp")
            temp.writeText(bundled)
            // renameTo replaces an existing file atomically on POSIX but fails when the target exists on Windows, so
            // fall back to a direct write (the same pattern the UI document seeds use). Android keeps the atomic path.
            if (!temp.renameTo(file)) {
                temp.delete()
                file.writeText(bundled)
            }
            return true
        }

        /**
         * One matcher for the whole text: Regex.findAll makes a new matcher per match, and each one copies the
         * whole text natively on Android, about a gigabyte for the ~2000 entries (fatal on 32-bit devices).
         */
        fun parseSrsList(text: String): RuleSetCatalog {
            val matcher = ENTRY.matcher(text)
            val entries = ArrayList<Pair<String, String>>()
            while (matcher.find()) entries.add(matcher.group(1)!! to matcher.group(2)!!)
            return RuleSetCatalog(entries)
        }
    }
}
