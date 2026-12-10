package io.flrone.bridge

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.nio.file.Files

/**
 * The persisted record must survive a JSON round trip type-exactly: the kernel casts the
 * profile ids back to long, and a JSON double there fails every start instead of skipping a build.
 */
class AppliedConfigStoreTest {

    /** The shape the Go `configBuild` reply actually produces. */
    private fun buildOptions(): Map<String, Any?> = mapOf(
        "coreConfig" to "{\"log\":{\"level\":\"info\"}}",
        "deferRuleSets" to false,
        "involvedProfileIds" to listOf(3L, 7L),
    )

    @Test
    fun aRoundTripKeepsEveryTypeTheKernelReads() {
        val decoded = AppliedConfigStore.decode(AppliedConfigStore.encode(buildOptions()))

        assertEquals("{\"log\":{\"level\":\"info\"}}", decoded!!["coreConfig"])
        assertEquals(false, decoded["deferRuleSets"])
        assertEquals(listOf(3L, 7L), (decoded["involvedProfileIds"] as List<*>).map { (it as Number).toLong() })
    }

    @Test
    fun anEmptyOrBrokenRecordReadsAsAbsent() {
        assertNull(AppliedConfigStore.decode(null))
        assertNull(AppliedConfigStore.decode(""))
        assertNull(AppliedConfigStore.decode("   "))
        assertNull(AppliedConfigStore.decode("{oops"))
        assertNull(AppliedConfigStore.decode("{}"))
        // A record holding only JSON nulls has nothing to hand to createInstance.
        assertNull(AppliedConfigStore.decode("{\"coreConfig\":null}"))
    }

    @Test
    fun aNullValuedKeyIsDroppedNotResurrected() {
        val decoded = AppliedConfigStore.decode(AppliedConfigStore.encode(mapOf(
            "coreConfig" to "{}",
            "deferRuleSets" to null,
        )))
        assertEquals("{}", decoded!!["coreConfig"])
        assertTrue(decoded.containsKey("deferRuleSets").not())
    }

    @Test
    fun aCatalogOnlyChangeInvalidatesTheFingerprint() {
        val filesDir = Files.createTempDirectory("flrone-fingerprint").toFile()
        File(filesDir, "documents").mkdirs()
        File(filesDir, "routeprofiles").mkdirs()
        File(filesDir, "documents/profiles.json").writeText("[]")
        val catalog = File(filesDir, "routeprofiles/srslist.h")
        catalog.writeText("""{"a","https://a.example/a.srs"}""")
        val before = AppliedConfigStore.fingerprintOf(filesDir)

        // Same documents and selection, only the read-only rule-set catalog moves: the
        // accepted build resolved a different .srs URL and must not be reused.
        catalog.writeText("""{"a","https://a.example/b.srs"}""")
        catalog.setLastModified(catalog.lastModified() + 2_000)

        assertNotEquals(before, AppliedConfigStore.fingerprintOf(filesDir))
    }

    @Test
    fun aSelectionDocumentChangeInvalidatesTheFingerprint() {
        // The selection document is the authority the build resolves the profile
        // from; its stamp is what makes a moved choice a fresh build.
        val filesDir = Files.createTempDirectory("flrone-fingerprint").toFile()
        File(filesDir, "documents").mkdirs()
        File(filesDir, "documents/profiles.json").writeText("[]")
        val selection = File(filesDir, "documents/profile_selection.json")
        selection.writeText("""{"selectedProfileId":1}""")
        val before = AppliedConfigStore.fingerprintOf(filesDir)

        selection.writeText("""{"selectedProfileId":22}""")
        selection.setLastModified(selection.lastModified() + 2_000)

        assertNotEquals(before, AppliedConfigStore.fingerprintOf(filesDir))
    }

    @Test
    fun aMissingCatalogStillStampsTheFingerprint() {
        val filesDir = Files.createTempDirectory("flrone-fingerprint").toFile()
        File(filesDir, "documents").mkdirs()

        assertTrue(AppliedConfigStore.fingerprintOf(filesDir).endsWith("|catalog=-"))
    }
}
