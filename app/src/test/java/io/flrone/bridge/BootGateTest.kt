// The automatic-start gate (wave 4).
//
// BootGate answers three questions from a file the UI wrote and the intent the service received:
// whether the previous launch died before the UI came up (the mirrored boot marker), which engine
// args a gated start gets (PREWARM, so an idle engine's auto-start stays idle), and whether
// a start was the platform's always-on one (the `android.net.VpnService` action; the app's own
// starts carry no action). All are pure functions over a temp file and a string, which is the point
// of the object: BaseService reads the marker with no Flutter engine and no Android API in reach.

package io.flrone.bridge

import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test

class BootGateTest {

    private lateinit var filesDir: File
    private lateinit var marker: File
    private val now = 1_767_000_000_000L

    @Before
    fun setUp() {
        filesDir = File.createTempFile("bootgate", "").let { probe ->
            probe.delete()
            probe.mkdirs()
            probe
        }
        marker = BootGate.mirrorFile(filesDir)
    }

    @After
    fun tearDown() {
        filesDir.deleteRecursively()
    }

    /** The exact shape Dart's `BootRecord.encode()` writes. */
    private fun record(stage: String, startedAt: Long): String =
        """{"stage":"$stage","profileId":7,"startedAt":$startedAt,"failureCount":1}"""

    private fun write(raw: String) {
        marker.parentFile!!.mkdirs()
        marker.writeText(raw)
    }

    // --- shouldSkipAutoStart -------------------------------------------------

    @Test
    fun `the marker sits beside the other documents`() {
        assertEquals(File(File(filesDir, "documents"), "boot_guard.json"), marker)
    }

    @Test
    fun `no marker means no evidence`() {
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a fresh starting marker is evidence`() {
        write(record("starting", now - 30_000))
        assertTrue(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a fresh restarting marker is evidence`() {
        // A deliberate restart: the launch did not fail, but the sticky service must not race
        // the new UI either.
        write(record("restarting", now - 30_000))
        assertTrue(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a running marker is not evidence`() {
        write(record("running", now - 30_000))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a stale starting marker is not evidence`() {
        write(record("starting", now - BootGate.FRESHNESS_MS - 1))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `the freshness window is inclusive`() {
        write(record("starting", now - BootGate.FRESHNESS_MS))
        assertTrue(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `the default freshness is the boot guard window`() {
        write(record("starting", now - 9 * 60_000))
        assertTrue(BootGate.shouldSkipAutoStart(marker, now))
        write(record("starting", now - 11 * 60_000))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a marker dated in the future is not evidence`() {
        write(record("starting", now + 1))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a zero start time is not evidence`() {
        write(record("starting", 0))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `malformed json is not evidence`() {
        write("{ broken")
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
        write("[]")
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `a wrong-typed record is not evidence`() {
        write("""{"stage":1,"startedAt":${now - 1000}}""")
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
        write("""{"stage":"starting","startedAt":"${now - 1000}"}""")
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
        write("""{"stage":"starting"}""")
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    // --- mirror --------------------------------------------------------------

    @Test
    fun `mirroring a string writes the record verbatim`() {
        val raw = record("starting", now - 1000)
        assertTrue(BootGate.mirror(marker, raw))
        assertEquals(raw, marker.readText())
        assertTrue(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `mirroring creates the documents directory`() {
        assertFalse(marker.parentFile!!.isDirectory)
        assertTrue(BootGate.mirror(marker, record("starting", now)))
        assertTrue(marker.isFile)
    }

    @Test
    fun `a rewrite replaces the previous record`() {
        assertTrue(BootGate.mirror(marker, record("starting", now - 1000)))
        assertTrue(BootGate.mirror(marker, record("running", now)))
        assertFalse(BootGate.shouldSkipAutoStart(marker, now))
    }

    @Test
    fun `mirroring a non-string deletes the file`() {
        assertTrue(BootGate.mirror(marker, record("starting", now)))
        assertTrue(marker.isFile)
        assertTrue(BootGate.mirror(marker, null))
        assertFalse(marker.exists())
        // An absent record is already the intended state.
        assertTrue(BootGate.mirror(marker, null))
    }

    @Test
    fun `a value the mirror cannot reproduce deletes the file`() {
        assertTrue(BootGate.mirror(marker, record("starting", now)))
        assertTrue(BootGate.mirror(marker, mapOf("stage" to "starting")))
        assertFalse(marker.exists())
    }

    @Test
    fun `mirroring leaves no temp file behind`() {
        assertTrue(BootGate.mirror(marker, record("starting", now)))
        val leftovers = marker.parentFile!!.listFiles().orEmpty().filter { it.name.endsWith(".tmp") }
        assertTrue("temp files left: $leftovers", leftovers.isEmpty())
    }

    // --- the always-on detection ---------------------------------------------

    @Test
    fun `the platform's always-on start is the VpnService action`() {
        assertEquals("android.net.VpnService", BootGate.PLATFORM_START_ACTION)
        assertTrue(BootGate.isPlatformAlwaysOnStart("android.net.VpnService"))
    }

    @Test
    fun `every start the app issues is not an always-on start`() {
        // SagerNet.startChosenService pins the intent to the service class and sets no action; a
        // tile/boot/widget start and the user's own start therefore arrive with a null action (and
        // a START_STICKY restart does too).
        assertFalse(BootGate.isPlatformAlwaysOnStart(null))
        assertFalse(BootGate.isPlatformAlwaysOnStart(""))
        assertFalse(BootGate.isPlatformAlwaysOnStart("io.flrone.START"))
        // Not a prefix match: only the exact action the platform uses counts.
        assertFalse(BootGate.isPlatformAlwaysOnStart("android.net.VpnService.START"))
    }

    // The start shapes isAutomaticStart/shouldHoldStart classify: only the user's own start
    // (no flags, no platform action) is never gated.
    private data class Start(
        val label: String,
        val args: List<String>,
        val alwaysOn: Boolean,
        val stickyRestart: Boolean = false,
    )

    private val starts = listOf(
        Start("user", emptyList(), false),
        Start("quick", listOf(EngineStartArgs.QUICK), false),
        Start("boot", listOf(EngineStartArgs.BOOT), false),
        Start("quick+boot", listOf(EngineStartArgs.QUICK, EngineStartArgs.BOOT), false),
        Start("prewarm", listOf(EngineStartArgs.PREWARM), false),
        Start("always-on", emptyList(), true),
        // T7-02: the START_STICKY resume. Nobody asked for it now, so it is automatic even though
        // it carries no engine args at all.
        Start("sticky restart", emptyList(), false, stickyRestart = true),
        Start("sticky restart of a quick start", listOf(EngineStartArgs.QUICK), false, stickyRestart = true),
    )

    @Test
    fun `automatic is exactly quick boot prewarm the platform action or a sticky restart`() {
        for (start in starts) {
            assertEquals(
                start.label,
                start.label != "user",
                BootGate.isAutomaticStart(start.args, start.alwaysOn, start.stickyRestart),
            )
        }
    }

    @Test
    fun `a sticky restart is gated by the boot guard like every other silent start`() {
        // The previous launch died before the UI came up: the sticky service must not race it.
        assertTrue(BootGate.shouldHoldStart(emptyList(), false, bootBlocked = true, stickyRestart = true))
        // No evidence of a failed launch: the sticky restart proceeds and rebuilds its core.
        assertFalse(BootGate.shouldHoldStart(emptyList(), false, bootBlocked = false, stickyRestart = true))
        // The user's own start is never held, sticky bit or not.
        assertFalse(BootGate.shouldHoldStart(emptyList(), false, bootBlocked = true, stickyRestart = false))
    }
}
