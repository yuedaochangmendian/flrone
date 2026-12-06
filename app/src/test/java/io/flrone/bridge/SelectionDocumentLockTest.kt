package io.flrone.bridge

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Before
import org.junit.Test
import java.io.File

/**
 * The `$path.lock` protocol's stale reclaim (ATOM-2) and its retry/degrade
 * edges. No Android prefs, no libcore: the whole protocol is file operations.
 */
class SelectionDocumentLockTest {

    private lateinit var dir: File
    private lateinit var document: File
    private lateinit var lock: File
    private lateinit var originalSleep: (Long) -> Unit
    private lateinit var originalTake: (File, File) -> Boolean

    @Before
    fun setUp() {
        dir = File.createTempFile("selection-lock", "").let { probe ->
            probe.delete()
            probe.mkdirs()
            probe
        }
        document = File(dir, "profile_selection.json")
        lock = File(dir, "profile_selection.json.lock")
        originalSleep = SelectionDocumentLock.sleep
        originalTake = SelectionDocumentLock.takeForReap
    }

    @After
    fun tearDown() {
        SelectionDocumentLock.sleep = originalSleep
        SelectionDocumentLock.takeForReap = originalTake
        dir.deleteRecursively()
    }

    private fun staleLock() {
        assertTrue(lock.createNewFile())
        // Comfortably older than the production staleAgeMs (10 s, private to the object);
        // a coarse-mtime filesystem that refuses the timestamp skips rather than fails.
        assumeTrue(lock.setLastModified(System.currentTimeMillis() - 60_000L))
    }

    @Test
    fun `a lock older than the stale threshold is reclaimed and the action runs`() {
        staleLock()
        val ran = SelectionDocumentLock.withLock(document) { "ran" }
        assertEquals("ran", ran)
        assertFalse("the reaper's take is cleaned up", lock.exists())
    }

    @Test
    fun `a lock re-created between the stale decision and the take is not stolen`() {
        staleLock()
        var takes = 0
        // The dead holder's lock is released and ANOTHER owner acquires it in the
        // one window the reaper cannot observe: the take then moves a freshly
        // created lock. A bare delete() (the pre-ATOM-2 code) removed it and let
        // two writers into the document; the take must notice and put it back.
        SelectionDocumentLock.takeForReap = { from, to ->
            takes++
            from.delete()
            from.createNewFile()
            from.renameTo(to)
        }
        var liveLockSurvivedTheTake: Boolean? = null
        SelectionDocumentLock.sleep = {
            if (liveLockSurvivedTheTake == null) {
                // The reap attempt is over but the retry loop has not re-created
                // the lock yet: a live owner's file must still be here.
                liveLockSurvivedTheTake = lock.exists()
                // That owner releases; this writer may now acquire.
                lock.delete()
            }
        }
        val ran = SelectionDocumentLock.withLock(document) { "ran" }
        assertEquals("ran", ran)
        assertEquals(1, takes)
        assertEquals("the live lock must not be removed by the reaper", true, liveLockSurvivedTheTake)
        assertFalse(lock.exists())
    }

    @Test
    fun `the reaper leaves no renamed copy behind`() {
        staleLock()
        assertEquals("ran", SelectionDocumentLock.withLock(document) { "ran" })
        val residues = dir.listFiles().orEmpty().filter { it.name.contains(".stale-") }
        assertTrue("leftover stale copies: $residues", residues.isEmpty())
    }

    @Test
    fun `a lock that disappears mid-take does not wedge the writer`() {
        staleLock()
        // The holder released the lock itself between the retry's create attempt
        // and the take: the take fails, and the next retry acquires the free
        // path instead of spinning to the deadline.
        SelectionDocumentLock.takeForReap = { from, to ->
            from.delete()
            false
        }
        SelectionDocumentLock.sleep = {}
        assertEquals("ran", SelectionDocumentLock.withLock(document) { "ran" })
        assertFalse(lock.exists())
    }

    @Test
    fun `a fresh lock is waited on, never reaped`() {
        assertTrue(lock.createNewFile())
        var waited = 0
        SelectionDocumentLock.sleep = {
            waited++
            if (waited == 1) lock.delete()
        }
        assertEquals("ran", SelectionDocumentLock.withLock(document) { "ran" })
        assertEquals(1, waited)
        assertFalse(lock.exists())
    }
}