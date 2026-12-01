package io.nekohasekai.sagernet.update

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * [UpdateManager.onAppStart] clears the update directory, but the Dart updater's resume
 * pair (`<name>.part` + `<name>.part.json`) must survive a restart. These cases pin the
 * keep rule; the directory scan itself is trivial glue over [UpdateManager.keepUpdateLeftover].
 */
class UpdateManagerLeftoverTest {

    private val now = 1_800_000_000_000L
    private val day = 24L * 60 * 60 * 1000

    @Test
    fun recentResumePairIsKept() {
        assertTrue(UpdateManager.keepUpdateLeftover("update.apk.part", now - day, now))
        assertTrue(UpdateManager.keepUpdateLeftover("update.apk.part.json", now - day, now))
    }

    @Test
    fun resumePairAtTheAgeLimitIsKept() {
        assertTrue(UpdateManager.keepUpdateLeftover("update.apk.part", now - 7 * day, now))
    }

    @Test
    fun staleResumePairIsCleared() {
        assertFalse(UpdateManager.keepUpdateLeftover("update.apk.part", now - 7 * day - 1, now))
        assertFalse(
            UpdateManager.keepUpdateLeftover("update.apk.part.json", now - 8 * day, now),
        )
    }

    @Test
    fun clockSkewDoesNotMakeAResumeArtifactPermanent() {
        assertTrue(UpdateManager.keepUpdateLeftover("update.apk.part", now + day, now))
    }

    @Test
    fun verifiedApksAndUnrelatedFilesAreAlwaysCleared() {
        assertFalse(UpdateManager.keepUpdateLeftover("update.apk", now, now))
        assertFalse(UpdateManager.keepUpdateLeftover("update.apk.part.bak", now, now))
        assertFalse(UpdateManager.keepUpdateLeftover("notes.txt", now, now))
        assertFalse(UpdateManager.keepUpdateLeftover("", now, now))
    }
}
