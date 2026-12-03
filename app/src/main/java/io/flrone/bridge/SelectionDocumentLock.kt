package io.flrone.bridge

import java.io.File
import java.io.IOException
import java.util.UUID

/**
 * Kotlin's half of the ADR 0008 selection-document lock protocol (D-04).
 *
 * The headless first-run path is the one documented exception to "Dart is the
 * only writer" of `profile_selection.json`. It must never race Dart's
 * `ProfileSelectionDocument.writeObserved`: both sides acquire `$path.lock` by
 * atomic exclusive creation, hold it for the whole read-compare-write, and
 * release it by deleting the file. The parameters below are deliberately the
 * same as `IoConfigurationStoreFs.withExclusiveLock` in Dart (5 s retry,
 * 10 ms step, 10 s stale reaper) so the two implementations cannot drift.
 *
 * A filesystem that cannot create locks degrades to an unlocked action, just
 * like the Dart side: losing a lock is a degraded but usable path, while
 * failing a document write is not.
 */
internal object SelectionDocumentLock {
    private const val retryLimitMs = 5_000L
    private const val retryStepMs = 10L
    private const val staleAgeMs = 10_000L

    /** Test seam: avoids a real 10 ms sleep when a test releases the lock. */
    internal var sleep: (Long) -> Unit = Thread::sleep

    /**
     * Test seam: the stale-lock take (see [reapIfStale]). The default renames
     * the lock file to a name only this call can pick; a JVM test overrides it
     * to place a freshly re-created lock in the window between the stale
     * decision and the take (ATOM-2).
     */
    internal var takeForReap: (File, File) -> Boolean = { from, to -> from.renameTo(to) }

    fun <T> withLock(file: File, action: () -> T): T {
        val lock = File(file.path + ".lock")
        var acquired = false
        try {
            val parent = lock.parentFile
            if (parent != null && !parent.isDirectory && !parent.mkdirs()) {
                return action()
            }
            val deadline = System.currentTimeMillis() + retryLimitMs
            while (true) {
                try {
                    acquired = lock.createNewFile()
                    if (acquired) break
                } catch (error: IOException) {
                    // No exclusive-create support here: degrade rather than
                    // spin forever on an error the Dart side also degrades on.
                    if (!lock.exists()) return action()
                }
                reapIfStale(lock)
                if (System.currentTimeMillis() >= deadline) {
                    return action()
                }
                sleep(retryStepMs)
            }
        } catch (error: IOException) {
            return action()
        }
        try {
            return action()
        } finally {
            if (acquired) {
                runCatching { lock.delete() }
            }
        }
    }

    /**
     * Reclaims a lock whose holder died without releasing it (a lock older than
     * [staleAgeMs]).
     *
     * A bare `delete()` here is a check-then-delete race (ATOM-2): the holder
     * may release the lock (delete) and another process acquire it (create)
     * between the mtime check and the delete, and the delete would then remove
     * the LIVE owner's lock file — two writers, one document. The stale file is
     * therefore TAKEN by renaming it to a name only this call can pick: rename
     * is atomic, so it either moves the very file that was just stat'ed, or the
     * path was already gone and nothing is reaped. The taken file is re-checked
     * once more: a fresh mtime there means a holder re-created the lock in that
     * window, so the lock is put back with the same atomic exclusive create the
     * acquirers use (`createNewFile`, API 1 — no NIO), never over a third
     * writer's lock, and this attempt's own copy is dropped.
     *
     * Dart's `IoConfigurationStoreFs.withExclusiveLock` implements the same
     * take-and-put-back protocol (`create(exclusive: true)` there is this
     * `createNewFile`); `docs/atomic-write-protocol.md` §2 carries the shared
     * wording.
     */
    private fun reapIfStale(lock: File) {
        val modified = lock.lastModified()
        if (modified <= 0L || System.currentTimeMillis() - modified <= staleAgeMs) return
        val parent = lock.parentFile ?: return
        val taken = File(parent, "${lock.name}.stale-${UUID.randomUUID()}")
        if (!takeForReap(lock, taken)) return
        val takenModified = taken.lastModified()
        if (takenModified > 0L && System.currentTimeMillis() - takenModified <= staleAgeMs) {
            // The file this call moved is a LIVE lock: put a lock back at the
            // path. `createNewFile` is the acquirers' own atomic exclusive
            // create (API 1): a third writer that won the path in the window
            // keeps its lock — nothing is overwritten — and this attempt only
            // drops its duplicate. A lock's identity is its existence on the
            // path (both sides create it empty and nobody reads its bytes), so
            // re-creating it is the same lock as moving the old inode back.
            runCatching { lock.createNewFile() }
            runCatching { taken.delete() }
            return
        }
        runCatching { taken.delete() }
    }
}
