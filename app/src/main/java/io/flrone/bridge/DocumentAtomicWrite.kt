package io.flrone.bridge

import java.io.File
import java.io.IOException
import java.nio.channels.FileChannel
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.nio.file.StandardOpenOption

/**
 * The one temp-file + rename discipline for the JSON documents Kotlin owns
 * (`host_facts.json`, `settings.json`, `markers.json`).
 *
 * A failed rename must never fall back to writing the target in place: the
 * target may be the only authoritative copy, and a partial write truncates it.
 * Instead the temp file is moved with NIO `REPLACE_EXISTING` (MoveFileEx on
 * Windows, which replaces an existing target atomically; `File.renameTo` does
 * not and was the reason the old code had an in-place fallback at all). A
 * transient failure is retried once with a fresh temp name; if that still
 * fails the error is surfaced and the old target is left byte-for-byte intact.
 *
 * [move] is injectable so a JVM test can force a failing rename without
 * depending on OS-specific file locking semantics. [syncFile] and
 * [syncDirectory] are the durable-write seams: the call order is
 * `payload -> syncFile(temp) -> move -> syncDirectory(parent)`, matching Go's
 * `temp.Sync() -> os.Rename -> dir.Sync()` and Dart's `flush: true -> rename`.
 * A JVM test injects no-op recorders to assert that order (D-01 / GO-09).
 *
 * The directory fsync is best effort: some Android filesystems reject
 * `FileChannel.force` on a directory, and the payload is already durable by
 * then, so a refusal must not fail an otherwise complete write.
 */
internal object DocumentAtomicWrite {

    /** Same contract as the atomic move below, injectable for tests. */
    fun interface Move {
        fun invoke(from: File, to: File)
    }

    /** Fsync seam for the temp file's bytes, injectable for tests. */
    fun interface Sync {
        fun invoke(file: File)
    }

    @Volatile
    var move: Move = Move { from, to ->
        Files.move(
            from.toPath(), to.toPath(),
            StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING,
        )
    }

    @Volatile
    var syncFile: Sync = Sync { file ->
        // WRITE without TRUNCATE: FileOutputStream(file) truncates, which
        // would turn the payload into an empty file before the sync.
        FileChannel.open(file.toPath(), StandardOpenOption.WRITE).use { it.force(true) }
    }

    @Volatile
    var syncDirectory: Sync = Sync { directory ->
        runCatching {
            FileChannel.open(directory.toPath(), StandardOpenOption.READ).use { it.force(true) }
        }
    }

    /** Number of attempts: the first plus one retry with a fresh temp name. */
    private const val ATTEMPTS = 2

    /**
     * Atomically replaces [target] with [payload] (UTF-8). Throws [IOException] when no
     * move succeeds; the previous [target] is left byte-for-byte intact in that case.
     */
    fun write(target: File, payload: String) {
        writePayload(target) { it.writeText(payload, Charsets.UTF_8) }
    }

    /**
     * [write] for a caller that must preserve the exact bytes it read (a backup
     * rollback): invalid UTF-8 in the old document would otherwise round-trip
     * through U+FFFD and no longer be the same document.
     */
    fun writeBytes(target: File, payload: ByteArray) {
        writePayload(target) { it.writeBytes(payload) }
    }

    private fun writePayload(target: File, payload: (File) -> Unit) {
        val directory = target.parentFile ?: throw IOException("no parent directory for ${target.name}")
        if (!directory.isDirectory && !directory.mkdirs()) {
            throw IOException("cannot create document directory ${directory.path}")
        }
        val base = target.name
        var lastError: IOException? = null
        repeat(ATTEMPTS) { attempt ->
            val temp = File(directory, "$base.${System.nanoTime()}-$attempt.tmp")
            try {
                payload(temp)
                // Order matters: fsync the bytes before publishing the name,
                // then fsync the parent so the rename survives a power cut.
                syncFile.invoke(temp)
                move.invoke(temp, target)
                syncDirectory.invoke(directory)
                return
            } catch (error: IOException) {
                lastError = error
            } finally {
                runCatching { if (temp.isFile) temp.delete() }
            }
        }
        throw lastError ?: IOException("cannot write $base")
    }
}
