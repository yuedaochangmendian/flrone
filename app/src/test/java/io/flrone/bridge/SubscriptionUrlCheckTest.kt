package io.flrone.bridge

import io.flrone.testing.TestSource
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The subscription-URL check that moved out of the deleted `validation/Validation.kt`.
 *
 * `Validation.url(text, SettingChecks.HTTP, Empty.Required)` was that file's only production caller, so this pins
 * the exact behaviour it had: trimming, the blank/whitespace/scheme/port/host order, the 1..65535 port bound and the
 * unchanged message resources. The expensive field grammar the Go kernel replaced is gone; if any of these verdicts
 * changes, a URL the editor used to accept (or reject) has silently changed.
 */
class SubscriptionUrlCheckTest {

    private fun verdict(text: String) = SubscriptionUrlCheck.verdict(text)

    @Test
    fun `the allowlist is the http and https schemes`() {
        assertEquals(listOf("http", "https"), SubscriptionUrlCheck.SCHEMES)
    }

    @Test
    fun `blank text is required after trimming`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Required, verdict(""))
        assertEquals(SubscriptionUrlCheck.Verdict.Required, verdict("   "))
        assertEquals(SubscriptionUrlCheck.Verdict.Required, verdict("\t\n "))
    }

    @Test
    fun `whitespace inside the text is rejected before parsing`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Spaces, verdict("http://exa mple.com"))
        assertEquals(SubscriptionUrlCheck.Verdict.Spaces, verdict("http://example.com/ a"))
        assertEquals(SubscriptionUrlCheck.Verdict.Spaces, verdict("https://exa\nmple.com"))
    }

    @Test
    fun `only http and https pass the scheme check, case-insensitively`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("https://example.com/sub"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("HTTPS://Example.COM/sub"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("  http://example.com  "))
        assertEquals(SubscriptionUrlCheck.Verdict.Scheme, verdict("ftp://example.com"))
        assertEquals(SubscriptionUrlCheck.Verdict.Scheme, verdict("example.com"))
        assertEquals(SubscriptionUrlCheck.Verdict.Scheme, verdict("//example.com"))
        // Scheme wins over every later failure, as in the deleted check.
        assertEquals(SubscriptionUrlCheck.Verdict.Scheme, verdict("ftp://example.com:99999"))
    }

    @Test
    fun `the scheme check is skipped when the allowlist is empty`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, SubscriptionUrlCheck.verdict("ftp://example.com", emptyList()))
    }

    @Test
    fun `a typed port must be 1 to 65535`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://example.com:1"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://example.com:65535/"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://example.com:08080"))
        assertEquals(SubscriptionUrlCheck.Verdict.Port, verdict("http://example.com:0"))
        assertEquals(SubscriptionUrlCheck.Verdict.Port, verdict("http://example.com:65536"))
        assertEquals(SubscriptionUrlCheck.Verdict.Port, verdict("http://example.com:abc"))
        assertEquals(SubscriptionUrlCheck.Verdict.Port, verdict("http://example.com:999999999999999999999999"))
        assertEquals(SubscriptionUrlCheck.Verdict.Port, verdict("http://[::1]:abc/"))
    }

    @Test
    fun `an IPv6 authority needs a valid bracketed host`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://[::1]:443/"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://[2001:db8::1]/x"))
    }

    @Test
    fun `a parsed URL must carry both a scheme and a host`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Invalid, verdict("http://"))
        assertEquals(SubscriptionUrlCheck.Verdict.Invalid, verdict("http:///path"))
        assertEquals(SubscriptionUrlCheck.Verdict.Invalid, verdict("http://:8080"))
        assertEquals(SubscriptionUrlCheck.Verdict.Invalid, verdict("http://exa%mple.com"))
    }

    @Test
    fun `the ordinary shapes the editor receives are accepted`() {
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("https://example.com"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://example.com:8080/sub?x=1#frag"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("https://user:pass@example.com/"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("http://1.2.3.4:80/"))
        assertEquals(SubscriptionUrlCheck.Verdict.Accepted, verdict("https://例子.测试/"))
    }

    @Test
    fun `accepted text produces no sentence`() {
        assertEquals("", SubscriptionUrlCheck.error("https://example.com"))
    }

    @Test
    fun `every failure maps to one resource with no arguments`() {
        for (failure in listOf(
            SubscriptionUrlCheck.Verdict.Required,
            SubscriptionUrlCheck.Verdict.Spaces,
            SubscriptionUrlCheck.Verdict.Port,
            SubscriptionUrlCheck.Verdict.Invalid,
        )) {
            var calls = 0
            var args: List<String>? = null
            val text = SubscriptionUrlCheck.sentence(failure, SubscriptionUrlCheck.SCHEMES) { _, values ->
                calls++
                args = values.map { it.toString() }
                "[$failure]"
            }
            assertEquals("[$failure]", text)
            assertEquals("$failure must resolve exactly one resource", 1, calls)
            assertEquals("$failure must not format its sentence", emptyList<String>(), args)
        }
    }

    @Test
    fun `the scheme sentence names one scheme directly and joins two through the or-list`() {
        val calls = ArrayList<List<String>>()
        val text = SubscriptionUrlCheck.sentence(
            SubscriptionUrlCheck.Verdict.Scheme,
            listOf("HTTP", "HTTPS"),
        ) { _, values ->
            calls += values.map { it.toString() }
            if (calls.size == 1) "[joined]" else "Must be a URL starting with ${values[0]}."
        }
        assertEquals(listOf(listOf("http://", "https://"), listOf("[joined]")), calls)
        assertEquals("Must be a URL starting with [joined].", text)

        val single = ArrayList<List<String>>()
        val singleText = SubscriptionUrlCheck.sentence(
            SubscriptionUrlCheck.Verdict.Scheme,
            listOf("http"),
        ) { _, values ->
            single += values.map { it.toString() }
            "Must be a URL starting with ${values[0]}."
        }
        assertEquals(listOf(listOf("http://")), single)
        assertEquals("Must be a URL starting with http://.", singleText)
    }

    @Test
    fun `the helper owns the four legacy message resources`() {
        val source = TestSource.flroneText("bridge/SubscriptionUrlCheck.kt")
        for (id in listOf(
            "R.string.validation_required",
            "R.string.validation_no_spaces",
            "R.string.validation_port",
            "R.string.validation_url",
            "R.string.validation_url_scheme",
            "R.string.validation_list_or",
        )) {
            assertTrue("SubscriptionUrlCheck.kt must still resolve $id", source.contains(id))
        }
    }

    @Test
    fun `the subscription editor delegates to the moved check and keeps the content uri bypass`() {
        val profiles = "src/main/java/io/flrone/bridge/FlroneProfiles.kt"
        TestSource.contains(
            profiles,
            "return SubscriptionUrlCheck.error(text)",
            "the only live URL check moved out of Validation.kt",
        )
        TestSource.contains(
            profiles,
            "if (text.startsWith(\"content://\", ignoreCase = true)) return \"\"",
            "a picked content:// file is read by ContentResolver and carries no host",
        )
        TestSource.missing(
            profiles,
            "sagernet.validation.Validation",
            "Validation.kt was deleted; no caller may remain",
        )
    }

    @Test
    fun `the deleted field grammar stays deleted`() {
        assertFalse(
            "validation/Validation.kt must stay deleted: the Go kernel's profileValidate owns field checks",
            TestSource.exists("src/main/java/io/nekohasekai/sagernet/validation/Validation.kt"),
        )
    }
}
