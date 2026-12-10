package io.flrone.bridge

import io.flrone.testing.TestSeams
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsJsonStore
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import java.io.File

/**
 * Pins the one writer of the platform's settings mirror of the selection.
 *
 * The authority is `profile_selection.json`; these two settings keys exist for
 * the widget, tile, notification and foreground service. The contract under test:
 * both keys move together (one document write), an already-correct mirror is not
 * rewritten, and an unusable id is refused rather than written.
 */
class SelectionMirrorTest {

    @get:Rule
    val seams = TestSeams()

    private lateinit var dir: File

    @Before
    fun setUp() {
        dir = File.createTempFile("selection-mirror", "").let {
            it.delete()
            it.mkdirs()
            it
        }
        SettingsJsonStore.logger = { _, _ -> }
        SettingsJsonStore.directory = dir
    }

    @Test
    fun `the first write moves both keys together`() {
        assertEquals(0L, DataStore.selectedProxy)
        assertEquals(0L, DataStore.currentProfile)

        assertTrue(SelectionMirror.write(12L))

        assertEquals(12L, DataStore.selectedProxy)
        assertEquals(12L, DataStore.currentProfile)
    }

    @Test
    fun `a correct mirror is not rewritten`() {
        SelectionMirror.write(12L)
        assertFalse("an identical selection costs no document write", SelectionMirror.write(12L))
        assertEquals(12L, DataStore.selectedProxy)
        assertEquals(12L, DataStore.currentProfile)
    }

    @Test
    fun `a moved selection rewrites both keys`() {
        SelectionMirror.write(12L)
        assertTrue(SelectionMirror.write(13L))
        assertEquals(13L, DataStore.selectedProxy)
        assertEquals(13L, DataStore.currentProfile)
    }

    @Test
    fun `an unusable id is refused and leaves the mirror alone`() {
        SelectionMirror.write(12L)
        assertFalse(SelectionMirror.write(0L))
        assertFalse(SelectionMirror.write(-5L))
        assertEquals(12L, DataStore.selectedProxy)
        assertEquals(12L, DataStore.currentProfile)
    }
}
