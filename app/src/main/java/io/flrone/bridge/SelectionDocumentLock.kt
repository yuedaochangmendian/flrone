package io.flrone.bridge

import java.io.File
import java.io.IOException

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
                val modified = lock.lastModified()
                if (modified > 0 && System.currentTimeMillis() - modified > staleAgeMs) {
                    runCatching { lock.delete() }
                }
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
}
