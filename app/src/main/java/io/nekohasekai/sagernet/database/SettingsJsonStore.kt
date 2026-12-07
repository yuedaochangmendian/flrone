package io.nekohasekai.sagernet.database

import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The settings documents — `settings.json` and `markers.json` — the pure-file
 * store behind [io.nekohasekai.sagernet.database.preference.SettingsStore]
 * (ADR 0006 stage C1). One file, one writer: this process owns the settings,
 * Dart reads them over the channel, and a backup restore funnels through the
 * host op, so the writer stays singular.
 *
 * The documents are the only store once the host has named the directory (ADR 0006
 * stages C2b/C2c2b2 retired the settings/markers tables and every Room type). [ensure]
 * writes empty documents on first access, so correctness does not depend on call order
 * at start-up. Upgrades from installs that predate the documents are no longer supported.
 *
 * ADR 0006 stage C2: the directory is mounted by
 * [io.nekohasekai.sagernet.SagerNet.onCreate], i.e. in every process that runs
 * before it can read [io.nekohasekai.sagernet.database.DataStore] — not by the
 * UI bridge once Dart attaches. A service launched from a tile or at boot (no
 * Flutter engine, no `data.path` call) therefore reads and writes the same
 * document the UI does, instead of Room's frozen copy.
 *
 * File discipline mirrors Go's `writeDocument`: temp file, flush, rename.
 * Parsed rows are cached by file mtime+length (like `RouteJsonStore`), so the
 * host's own writes and a restore from Dart both invalidate by construction.
 * Read-modify-write is a whole-file cycle, so every mutation runs under a
 * process monitor **and** an OS file lock ([DocumentWriteLock]) — two processes
 * writing the settings would otherwise each rewrite the file from its own
 * snapshot and one of them would lose its key.
 */
object SettingsJsonStore {

    private const val SETTINGS = "settings"
    private const val MARKERS = "markers"

    /** The outbound mode key, read by [io.flrone.bridge.FlroneMode] and by the Go config builder. */
    const val OUTBOUND_MODE_KEY = "flrone_outbound_mode"

    /** The pre-rename key; [ensure] moves it to [OUTBOUND_MODE_KEY] once. */
    private const val LEGACY_OUTBOUND_MODE_KEY = "bbox_outbound_mode"
    private const val USE_DNS_OBJECT_KEY = "use_dns_object"
    private const val DNS_OBJECT_KEY = "dns_object"
    private val LEGACY_SETTINGS_KEYS =
        setOf(LEGACY_OUTBOUND_MODE_KEY, USE_DNS_OBJECT_KEY, DNS_OBJECT_KEY)

    /**
     * Set on every document this object writes. An empty `rows` array without it
     * is not authoritative — it is what a truncated/half-written or a foreign
     * file looks like — so [ensure] rewrites it as an empty document instead of
     * letting the next write treat it as valid. A deliberate [reset]/[resetMarkers]
     * keeps the marker, so an intentional empty document stays empty.
     */
    private const val WRITTEN = "written"

    private class Parsed(val modified: Long, val length: Long, val rows: Map<String, String>?)

    private val lock = Any()
    private var settingsCache: Parsed? = null
    private var markersCache: Parsed? = null

    /** Where the documents live; `SagerNet.onCreate` sets it for every process. */
    @Volatile
    var directory: File? = null
        set(value) {
            field = value
            synchronized(lock) {
                settingsCache = null
                markersCache = null
            }
        }

    /** True once the host has named a directory: the documents are then the store. */
    val mounted: Boolean get() = directory != null

    /** Diagnostics seam for JVM tests (RouteJsonStore's pattern). */
    @Volatile
    var logger: (String, Throwable?) -> Unit = { message, error ->
        if (error != null) {
            io.nekohasekai.sagernet.ktx.Logs.w(message, error)
        } else {
            io.nekohasekai.sagernet.ktx.Logs.w(message)
        }
    }

    /**
     * How many document writes this process performed, counted (see [writeRows]).
     *
     * A test seam for the "one write per fact" contract the batching callers rely on
     * (KB-07/T7-07): [resetWriteCount] then the call under test, then this. Counts both documents
     * ([SETTINGS] and [MARKERS]), so a test that seeds a document first resets after the seed.
     */
    private val writeCounter = java.util.concurrent.atomic.AtomicLong()

    /** Document writes since [resetWriteCount]. Test seam (the unit-test source set is a friend). */
    internal val writes: Long get() = writeCounter.get()

    /** Test seam: zeroes the write counter; production has no reader. */
    internal fun resetWriteCount() {
        writeCounter.set(0L)
    }

    // ------------------------------------------------------------------------------------------------ documents

    /**
     * Runs [block] as the process's only settings read-modify-write: the object monitor keeps
     * the threads of this process apart, [DocumentWriteLock] keeps the processes apart.
     */
    private fun <T> withWriteLock(block: () -> T): T = synchronized(lock) {
        val dir = directory ?: return block()
        DocumentWriteLock.withLock(dir, logger) { block() }
    }

    private fun fileOf(name: String): File? = directory?.let { File(it, "$name.json") }

    /**
     * mtime+length of `settings.json`, null when the document is not mounted or absent.
     *
     * Deliberately the same two facts [readRows] caches by, and deliberately nothing more:
     * two stats, no lock, no parse, no cache. `lastModified` doubles as the existence check —
     * a missing file reports mtime 0, and every document this object writes has a real one —
     * so the call is exactly the two stats a watcher needs. They can straddle an atomic rename
     * and pair the new mtime with the old length (or the reverse); either way the stamp differs
     * from the last one, so a watcher sees a change it would have seen anyway.
     * [SettingsDocumentWatch] rates the calls down, so a reader that polls costs one pair of
     * stats per interval, not one per read.
     */
    fun settingsStamp(): SettingsStamp? {
        val file = fileOf(SETTINGS) ?: return null
        val modified = file.lastModified()
        if (modified == 0L) return null
        return SettingsStamp(modified, file.length())
    }

    private fun readRows(name: String): Map<String, String>? {
        val file = fileOf(name) ?: return null
        if (!file.isFile) return null
        val meta = Parsed(file.lastModified(), file.length(), null)
        val cached = if (name == SETTINGS) settingsCache else markersCache
        if (cached != null && cached.modified == meta.modified && cached.length == meta.length) {
            return cached.rows
        }
        val rows = try {
            val document = JSONObject(file.readText())
            val array = document.optJSONArray("rows") ?: JSONArray()
            val parsed = LinkedHashMap<String, String>()
            for (i in 0 until array.length()) {
                val row = array.optJSONObject(i) ?: continue
                val key = row.optString("key")
                if (key.isNotEmpty()) parsed[key] = row.opt("value")?.toString() ?: ""
            }
            if (parsed.isEmpty() && !document.optBoolean(WRITTEN)) {
                // Empty and not written by this object: a truncated/half-written or
                // foreign file. Treat it as missing so [ensure] rewrites it as an
                // empty, marked document rather than trusting it as an empty store.
                logger("settings: ${file.name} is empty and unmarked, rewriting as an empty document", null)
                null
            } else {
                parsed
            }
        } catch (error: Throwable) {
            logger("settings: ${file.name} is unreadable, rewriting as an empty document", error)
            null
        }
        val entry = Parsed(meta.modified, meta.length, rows)
        synchronized(lock) {
            if (name == SETTINGS) settingsCache = entry else markersCache = entry
        }
        return rows
    }

    private fun writeRows(name: String, rows: Map<String, String>) {
        val file = fileOf(name) ?: error("settings document directory is not set")
        val normalized = if (name == SETTINGS) migrateSettings(rows) else rows
        val document = JSONObject()
        document.put("version", 1)
        document.put("name", name)
        document.put(WRITTEN, true)
        val array = JSONArray()
        for ((key, value) in normalized) {
            array.put(JSONObject().put("key", key).put("value", value))
        }
        document.put("rows", array)
        io.flrone.bridge.DocumentAtomicWrite.write(file, document.toString())
        writeCounter.incrementAndGet()
        synchronized(lock) {
            if (name == SETTINGS) {
                settingsCache = Parsed(file.lastModified(), file.length(), LinkedHashMap(normalized))
            } else {
                markersCache = Parsed(file.lastModified(), file.length(), LinkedHashMap(normalized))
            }
        }
    }

    /**
     * Renames the legacy outbound-mode row on every settings write, so a backup
     * restore or a direct put cannot reintroduce it. An existing new value wins;
     * the legacy row is removed either way.
     */
    private fun migrateSettings(rows: Map<String, String>): Map<String, String> {
        var migrated: LinkedHashMap<String, String>? = null
        if (rows.containsKey(LEGACY_OUTBOUND_MODE_KEY)) {
            migrated = LinkedHashMap(rows)
            val value = migrated.remove(LEGACY_OUTBOUND_MODE_KEY)
            if (value != null && !migrated.containsKey(OUTBOUND_MODE_KEY)) {
                migrated[OUTBOUND_MODE_KEY] = value
            }
        }
        // The DNS object is retired: its editor is gone and the structured DNS settings are
        // authoritative. Dropping both rows (rather than writing false) also removes a custom
        // object from an old document instead of leaving it honoured invisibly.
        if (rows.containsKey(USE_DNS_OBJECT_KEY) || rows.containsKey(DNS_OBJECT_KEY)) {
            val target = migrated ?: LinkedHashMap(rows).also { migrated = it }
            target.remove(USE_DNS_OBJECT_KEY)
            target.remove(DNS_OBJECT_KEY)
        }
        return migrated ?: rows
    }

    /**
     * Creates empty documents on a fresh install for any missing or corrupt
     * document; no-op when healthy.
     *
     * The healthy path stays lock-free: reads are safe because every write lands by rename,
     * and taking the write lock on every preference read would put a file lock in front of
     * each of them. Only the write for a missing/corrupt document takes it.
     */
    fun ensure() {
        if (!mounted) return
        val settings = readRows(SETTINGS)
        val legacyPending = settings?.keys?.any { it in LEGACY_SETTINGS_KEYS } == true
        if (settings != null && readRows(MARKERS) != null && !legacyPending) return
        withWriteLock { ensureLocked() }
    }

    /** [ensure] with the monitor and the file lock already held. */
    private fun ensureLocked() {
        if (readRows(SETTINGS) == null) writeRows(SETTINGS, LinkedHashMap())
        val rows = readRows(SETTINGS)
        if (rows?.keys?.any { it in LEGACY_SETTINGS_KEYS } == true) {
            writeRows(SETTINGS, migrateSettings(rows))
        }
        if (readRows(MARKERS) == null) writeRows(MARKERS, LinkedHashMap())
    }

    // ------------------------------------------------------------------------------------------------ settings

    fun get(key: String): String? {
        ensure()
        return readRows(SETTINGS)?.get(key)
    }

    fun all(): Map<String, String> {
        ensure()
        return LinkedHashMap(readRows(SETTINGS) ?: emptyMap())
    }

    fun put(key: String, value: String) = withWriteLock {
        ensureLocked()
        val rows = LinkedHashMap(readRows(SETTINGS) ?: emptyMap())
        rows[key] = value
        writeRows(SETTINGS, rows)
    }

    fun putAll(values: Map<String, String>) {
        if (values.isEmpty()) return
        withWriteLock {
            ensureLocked()
            val rows = LinkedHashMap(readRows(SETTINGS) ?: emptyMap())
            rows.putAll(values)
            writeRows(SETTINGS, rows)
        }
    }

    fun remove(key: String) {
        withWriteLock {
            ensureLocked()
            val rows = LinkedHashMap(readRows(SETTINGS) ?: emptyMap())
            if (rows.remove(key) == null) return@withWriteLock
            writeRows(SETTINGS, rows)
        }
    }

    fun reset() {
        if (!mounted) return
        withWriteLock { writeRows(SETTINGS, LinkedHashMap()) }
    }

    /**
     * Replaces the whole settings set in one write. A backup restore is a full
     * replacement (the merge rules run before it, in `FlroneRoomSnapshot`), and
     * [reset] + [putAll] would leave the settings empty if the process died
     * between the two cycles — the same reason [replaceMarkers] exists.
     */
    fun replaceAll(values: Map<String, String>) {
        if (!mounted) return
        withWriteLock { writeRows(SETTINGS, LinkedHashMap(values)) }
    }

    /**
     * Read-transform-write as one critical section (WS-P2-09 / D-07).
     *
     * A backup restore has to read the live rows, decide what to keep and write
     * the result back. [replaceAll] cannot do that safely: its caller reads
     * through [all] outside the write lock, so a settings write that lands while
     * the merge runs (the user toggling a switch, a service status going up) is
     * reverted by the whole-set replace. Here [transform] receives the rows read
     * under the same monitor and `$path.lock` the write takes, so such a write
     * either lands before the merge — and [transform] sees it — or after it, and
     * survives.
     *
     * [transform] gets a mutable copy of the current rows and returns the rows to
     * store; whatever it wants to report is its own business (the restore fills a
     * captured list of warnings). An unmounted store runs the transform over an
     * empty document and writes nothing, the same view [all] gives it.
     */
    fun rewriteSettings(transform: (Map<String, String>) -> Map<String, String>) {
        withWriteLock {
            if (!mounted) {
                transform(LinkedHashMap())
                return@withWriteLock
            }
            ensureLocked()
            val current = LinkedHashMap(readRows(SETTINGS) ?: emptyMap())
            writeRows(SETTINGS, LinkedHashMap(transform(current)))
        }
    }

    // ------------------------------------------------------------------------------------------------ markers

    fun markers(): Map<String, Long> {
        ensure()
        return stringToMarkers(readRows(MARKERS))
    }

    fun resetMarkers() {
        if (!mounted) return
        withWriteLock { writeRows(MARKERS, LinkedHashMap()) }
    }

    fun putMarkers(values: Map<String, Long>) {
        if (values.isEmpty()) return
        withWriteLock {
            ensureLocked()
            val rows = LinkedHashMap(readRows(MARKERS) ?: emptyMap())
            rows.putAll(markersToStrings(values))
            writeRows(MARKERS, rows)
        }
    }

    /**
     * Replaces the whole marker set in one write: a restore is a full
     * replacement, and [resetMarkers] + [putMarkers] would leave the markers
     * empty if the process died between the two cycles.
     */
    fun replaceMarkers(values: Map<String, Long>) {
        if (!mounted) return
        withWriteLock { writeRows(MARKERS, markersToStrings(values)) }
    }

    private fun markersToStrings(values: Map<String, Long>): Map<String, String> =
        values.mapValues { it.value.toString() }

    private fun stringToMarkers(rows: Map<String, String>?): Map<String, Long> =
        (rows ?: emptyMap()).mapNotNull { (key, value) ->
            value.toLongOrNull()?.let { key to it }
        }.toMap(LinkedHashMap())

    // ------------------------------------------------------------------------------------------------ backup rollback

    /**
     * The raw bytes of both documents under the write monitor and file lock, so
     * a backup rollback captures one consistent pair even when a concurrent
     * [put] is in flight. Null means the document was absent.
     */
    fun snapshotRaw(): Map<String, ByteArray?> = withWriteLock {
        mapOf(SETTINGS to rawBytes(SETTINGS), MARKERS to rawBytes(MARKERS))
    }

    private fun rawBytes(name: String): ByteArray? =
        fileOf(name)?.takeIf { it.isFile }?.readBytes()

    /**
     * Puts a [snapshotRaw] capture back byte-for-byte, or deletes the document
     * when [raw] is null ("absent before"). Runs under the same monitor and file
     * lock as every other mutation, so a concurrent [put] cannot interleave its
     * read-modify-write with the rollback; `DocumentAtomicWrite.writeBytes`
     * keeps the replaced file whole if the move fails.
     *
     * A failed write is logged and reported as false rather than thrown: the
     * rollback's other document still gets its chance, and the caller's note
     * says which document could not be restored.
     */
    fun restoreRaw(name: String, raw: ByteArray?): Boolean {
        require(name == SETTINGS || name == MARKERS) { "unknown settings document: $name" }
        val file = fileOf(name) ?: return false
        return try {
            withWriteLock {
                if (raw != null) {
                    io.flrone.bridge.DocumentAtomicWrite.writeBytes(file, raw)
                } else if (file.exists() && !file.delete()) {
                    return@withWriteLock false
                }
                // The cache is keyed by mtime+length; a byte-exact rollback can
                // land on the same pair (coarse mtime, same length), so drop the
                // entry instead of trusting it.
                synchronized(lock) {
                    if (name == SETTINGS) settingsCache = null else markersCache = null
                }
                true
            }
        } catch (error: Throwable) {
            logger("$name: rollback write failed", error)
            false
        }
    }
}