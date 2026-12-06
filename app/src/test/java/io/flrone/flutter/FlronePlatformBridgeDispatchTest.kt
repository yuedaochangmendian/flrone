package io.flrone.flutter

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * KB-18: focused coverage of one representative `io.flrone/box` dispatch arm.
 *
 * The 2.3 k-line [FlronePlatformBridge] cannot be built in a JVM test (the constructor
 * takes a [androidx.fragment.app.FragmentActivity], a main looper and a live
 * MethodChannel, and the module has no Robolectric/mocking dependency), so the
 * `when (call.method)` table itself is not unit-testable without a real refactor of
 * the class. The one arm whose contract is pure input validation — `crashes.read` —
 * was extracted to [crashRecordName] and is pinned here. See the fix ledger for why
 * full dispatch extraction was not attempted.
 */
class FlronePlatformBridgeDispatchTest {

    @Test
    fun `crashes read refuses every name that is not a plain file name`() {
        val refused = listOf(
            null,
            "",
            "   ",
            "/etc/passwd",
            "crash-2026-12-06-12-00-00-00001-0001.log/",
            "..",
            "../core.log",
            "sub/crash-2026-12-06-12-00-00-00001-0001.log",
            "sub\\crash-2026-12-06-12-00-00-00001-0001.log",
            "crash..log",
        )
        for (raw in refused) {
            val failure = runCatching { crashRecordName(raw) }.exceptionOrNull()
            assertTrue(
                "`crashes.read` must refuse the name \"$raw\": it is not a plain file name",
                failure is IllegalArgumentException,
            )
            assertEquals("bad crash log name", failure!!.message)
        }
    }

    @Test
    fun `crashes read passes the name crashes list produced through unchanged`() {
        val name = "crash-2026-12-06-12-00-00-00001-0001.log"
        assertEquals(name, crashRecordName(name))
    }
}
