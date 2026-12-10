package io.flrone.bridge

import io.flrone.testing.TestSeams
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Rule
import org.junit.Test
import java.io.File

/**
 * Pins the selection decision `config.prepare` makes before the Go build.
 *
 * Two halves, both previously untested while the authority moved from
 * `settings.selectedProxy` to `profile_selection.json`:
 *  * [ConfigPrepare.resolveSelection] — the ordering (document → first profile →
 *    refuse), which decides the node the built config runs;
 *  * [ProfileSelectionStore] — the document contract (version, positive member,
 *    non-negative group, positive stamp), where every invalid shape must read as
 *    "no selection" instead of failing the start.
 */
class ConfigPrepareTest {

    @get:Rule
    val seams = TestSeams()

    // --- the pure ordering ---------------------------------------------------

    @Test
    fun `the document's live member wins`() {
        assertEquals(
            7L,
            ConfigPrepare.resolveSelection(
                documentMemberId = 7L,
                profileExists = { it == 7L },
                firstProfileId = { 1L },
            ),
        )
    }

    @Test
    fun `a document naming a deleted profile falls back to the first profile`() {
        assertEquals(
            1L,
            ConfigPrepare.resolveSelection(
                documentMemberId = 99L,
                profileExists = { it == 1L },
                firstProfileId = { 1L },
            ),
        )
    }

    @Test
    fun `a missing document falls back to the first profile`() {
        assertEquals(
            3L,
            ConfigPrepare.resolveSelection(
                documentMemberId = null,
                profileExists = { true },
                firstProfileId = { 3L },
            ),
        )
    }

    @Test
    fun `no profiles at all refuses the start instead of inventing one`() {
        assertNull(
            ConfigPrepare.resolveSelection(
                documentMemberId = null,
                profileExists = { false },
                firstProfileId = { null },
            ),
        )
        // A document id that is gone with no profiles to fall back to is the
        // same refusal, not a start against an empty catalog.
        assertNull(
            ConfigPrepare.resolveSelection(
                documentMemberId = 42L,
                profileExists = { false },
                firstProfileId = { null },
            ),
        )
    }

    // --- the document contract ----------------------------------------------

    private lateinit var dir: File

    private fun selectionFile(): File =
        File(dir, "profile_selection.json").also { dir.mkdirs() }

    private fun writeSelection(json: String) {
        selectionFile().writeText(json)
        DartProfileStore.directory = dir
    }

    @Test
    fun `an absent document reads as no selection`() {
        dir = File.createTempFile("selection", "").let {
            it.delete()
            it.mkdirs()
            it
        }
        try {
            DartProfileStore.directory = dir
            assertNull(ProfileSelectionStore.selectedProfileId(dir))
            assertFalse(ProfileSelectionStore.hasSelection(dir))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `a valid document reads its member`() {
        dir = File.createTempFile("selection", "").let {
            it.delete()
            it.mkdirs()
            it
        }
        try {
            writeSelection(
                """{"version":1,"selectedProfileId":12,"currentGroupId":3,"updatedAt":1700000000000}""",
            )
            assertEquals(12L, ProfileSelectionStore.selectedProfileId(dir))
            assertTrue(ProfileSelectionStore.hasSelection(dir))
        } finally {
            dir.deleteRecursively()
        }
    }

    @Test
    fun `every invalid shape reads as no selection`() {
        dir = File.createTempFile("selection", "").let {
            it.delete()
            it.mkdirs()
            it
        }
        try {
            // Wrong version, non-positive member, negative group, missing stamp,
            // malformed JSON: Go's parseProfileSelection rejects all of them, and
            // so must this reader — a start must never hang on a document it
            // cannot trust.
            for (invalid in listOf(
                """{"version":2,"selectedProfileId":12,"currentGroupId":3,"updatedAt":1}""",
                """{"version":1,"selectedProfileId":0,"currentGroupId":3,"updatedAt":1}""",
                """{"version":1,"selectedProfileId":12,"currentGroupId":-1,"updatedAt":1}""",
                """{"version":1,"selectedProfileId":12,"currentGroupId":3}""",
                """{"version":1,"selectedProfileId":12,"currentGroupId":3,"updatedAt":0}""",
                """not json at all""",
                """[]""",
            )) {
                writeSelection(invalid)
                assertNull(invalid, ProfileSelectionStore.selectedProfileId(dir))
                assertFalse(invalid, ProfileSelectionStore.hasSelection(dir))
            }
        } finally {
            dir.deleteRecursively()
        }
    }
}
