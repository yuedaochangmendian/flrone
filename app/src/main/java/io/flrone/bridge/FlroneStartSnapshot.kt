package io.flrone.bridge

import org.json.JSONObject
import java.io.File

/**
 * The restart-only record of a config the kernel accepted, kept by Kotlin in
 * `<filesDir>/flrone_start_snapshot.json`.
 *
 * The single writer is the running service: after a successful build/start it
 * stores the exact `coreConfig` string from the Go `configBuild` reply together
 * with the identity of the configuration it was built from. The next cold
 * start (a tile, boot or always-on start arriving before any Dart engine) can
 * start the native kernel from this file without building a FlutterEngine.
 *
 * [identity] names the Dart-owned `documents/profile_selection.json` and the
 * settings/route documents the build reads. It is a caller-supplied,
 * canonicalized set of facts: Kotlin does not interpret Dart's documents and
 * does not write any of them, so ADR 0005/0006 ownership is unchanged. The
 * canonical form is compared as a whole; a single changed field invalidates
 * the snapshot. [createdAt] is epoch milliseconds; it is diagnostic only —
 * staleness is decided by [identity] and [schemaVersion], not by age, so a
 * user who starts the app after a month with the same configuration still
 * gets the warm path.
 *
 * [coreConfig] is the Go-built kernel config and may therefore contain
 * outbound credentials (UUIDs, passwords, subscription-derived values). The
 * file is app-private (`filesDir`), but it is still a secret-bearing document:
 * no method here logs it, and callers must never export it, attach it to
 * diagnostics, or copy it into a backup. Reads tolerate a missing,
 * half-written or corrupt file (null); writes go through
 * [DocumentAtomicWrite] (temp + NIO replace), never in place.
 */
internal data class FlroneStartSnapshot(
    val coreConfig: String,
    val identity: String,
    val createdAt: Long,
    val schemaVersion: Int = SCHEMA_VERSION,
) {
    companion object {
        const val FILE_NAME = "flrone_start_snapshot.json"
        const val SCHEMA_VERSION = 1

        /**
         * Serializes a record. An empty [coreConfig] or [identity] is not a
         * usable start input, so it is rejected instead of poisoning the file.
         */
        fun serialize(
            coreConfig: String,
            identity: String,
            createdAt: Long,
            schemaVersion: Int = SCHEMA_VERSION,
        ): String? {
            if (coreConfig.isEmpty() || identity.isEmpty()) return null
            return runCatching {
                JSONObject()
                    .put("schemaVersion", schemaVersion)
                    .put("coreConfig", coreConfig)
                    .put("identity", identity)
                    .put("createdAt", createdAt)
                    .toString()
            }.getOrNull()
        }

        /** Parses one record; null for malformed JSON, wrong version or missing fields. */
        fun parse(raw: String?): FlroneStartSnapshot? {
            if (raw.isNullOrBlank()) return null
            return runCatching {
                val json = JSONObject(raw)
                if (json.optInt("schemaVersion", -1) != SCHEMA_VERSION) return null
                val config = json.optString("coreConfig", "")
                val identity = json.optString("identity", "")
                if (config.isEmpty() || identity.isEmpty()) return null
                FlroneStartSnapshot(
                    coreConfig = config,
                    identity = identity,
                    createdAt = json.optLong("createdAt", 0L),
                )
            }.getOrNull()
        }
    }
}

/**
 * File storage for [FlroneStartSnapshot]. [directory] is injectable so the
 * serializer, corruption handling and atomic replace are JVM-testable without
 * Android globals; production uses the application's `filesDir`.
 */
internal class FlroneStartSnapshotStore(private val directory: File) {

    private val file = File(directory, FlroneStartSnapshot.FILE_NAME)

    /** The snapshot file, exposed for tests that inspect the atomic replace. */
    internal val target: File get() = file

    /** Null when the file is missing, corrupt, truncated or of an unknown schema. */
    fun read(): FlroneStartSnapshot? = runCatching {
        if (!file.isFile) return null
        FlroneStartSnapshot.parse(file.readText(Charsets.UTF_8))
    }.getOrNull()

    /** False when the record is unusable or the atomic write failed. */
    fun write(snapshot: FlroneStartSnapshot): Boolean {
        val payload = FlroneStartSnapshot.serialize(
            snapshot.coreConfig, snapshot.identity, snapshot.createdAt, snapshot.schemaVersion,
        ) ?: return false
        return runCatching {
            DocumentAtomicWrite.write(file, payload)
            true
        }.getOrDefault(false)
    }

    /** Removes the record; a missing file is already the desired state. */
    fun clear() {
        runCatching { if (file.isFile && !file.delete()) file.deleteOnExit() }
    }

    /**
     * Whether [expected] still describes the configuration recorded on disk.
     * The comparison is exact and case-sensitive: the caller builds the same
     * canonical string from the current state, and any drift takes the cold
     * start back to the full Dart path.
     */
    fun isCurrent(expectedIdentity: String): Boolean = read()?.identity == expectedIdentity
}
