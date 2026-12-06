package io.nekohasekai.sagernet

import io.flrone.testing.TestSource
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** S-05: the exported import surface must only accept content URIs, not arbitrary local files. */
class ImportSurfaceManifestTest {

    @Test
    fun `MainActivity import filters contain no file scheme or wildcard host or mime`() {
        val manifest = TestSource.text("src/main/AndroidManifest.xml")
        val marker = "io.nekohasekai.sagernet.ui.MainActivity\""
        assertTrue("MainActivity must be declared in the manifest", manifest.contains(marker))
        val activity = manifest.substringAfter(marker).substringBefore("</activity>")
        assertTrue(
            "the MainActivity block must be the element, not the whole manifest",
            activity.length < manifest.length,
        )
        assertTrue(activity.contains("android:scheme=\"content\""))
        assertFalse(activity.contains("android:scheme=\"file\""))
        assertFalse(activity.contains("android:host=\"*\""))
        assertFalse(activity.contains("android:mimeType=\"*/*\""))
    }
}
