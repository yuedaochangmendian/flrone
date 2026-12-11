package io.nekohasekai.sagernet.bg.test

import io.flrone.bridge.URL_TEST_TIMEOUT_FLOOR_MS
import io.flrone.bridge.effectiveUrlTestTimeoutMs
import io.flrone.testing.TestSource
import io.nekohasekai.sagernet.database.SettingsRegistry
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The latency probe's test URL and its failure reason.
 *
 * One resolver ([effectiveTestUrl]) is the single source of truth: the user's
 * `test_url` when set, else [DEFAULT_TEST_URL]. Every session path builds its
 * probe from it, so a configured URL cannot be silently replaced. A failed
 * result carries the URL so a mistyped setting is diagnosable. The existing 8 s
 * floor and the live-probe retry are pinned here so neither regresses.
 */
class TestUrlResolutionTest {

    @Test
    fun `effective url trims and falls back to the documented default`() {
        assertEquals("http://cp.cloudflare.com/", DEFAULT_TEST_URL)
        assertEquals(DEFAULT_TEST_URL, effectiveTestUrl(""))
        assertEquals(DEFAULT_TEST_URL, effectiveTestUrl("   "))
        assertEquals("https://my.example/probe", effectiveTestUrl("  https://my.example/probe  "))
    }

    @Test
    fun `the documented default matches the settings registry default`() {
        // If TEST_URL's shipped default moves, this fallback must move with it:
        // the probe and the setting must always name the same URL.
        assertEquals(SettingsRegistry.TEST_URL.default, DEFAULT_TEST_URL)
    }

    @Test
    fun `a failure reason carries the probe url`() {
        assertEquals(
            "timeout (https://my.example/probe)",
            describeUrlTestFailure("timeout", "https://my.example/probe"),
        )
        assertEquals("", describeUrlTestFailure("", "https://my.example/probe"))
        assertEquals("timeout", describeUrlTestFailure("timeout", ""))
    }

    @Test
    fun `every session path resolves the test url through the one helper`() {
        val commands = TestSource.text("src/main/java/io/flrone/bridge/FlroneCommands.kt")
        assertTrue(
            "the proxy page's spec must use the shared resolver",
            commands.contains("val url = effectiveTestUrl(DataStore.testUrl)"),
        )
        val session = TestSource.text("src/main/java/io/nekohasekai/sagernet/bg/test/TestSession.kt")
        assertTrue(
            "the session options must use the shared resolver",
            session.contains("effectiveTestUrl(spec.url.ifBlank { DataStore.testUrl })"),
        )
        val runner = TestSource.text("src/main/java/io/nekohasekai/sagernet/bg/test/UrlTestRunner.kt")
        assertTrue(
            "a failed live result must surface the probe URL (the shared measurement core)",
            runner.contains("describeUrlTestFailure(measured.error, url)"),
        )
        assertTrue(
            "the session hands its resolved URL to the shared measurement core",
            runner.contains("session.options.url,"),
        )
    }

    @Test
    fun `the 8 second floor and the live retry are unchanged`() {
        assertEquals(8_000, URL_TEST_TIMEOUT_FLOOR_MS)
        assertEquals(8_000, effectiveUrlTestTimeoutMs(0))
        assertEquals(12_000, effectiveUrlTestTimeoutMs(12_000))
        val runner = TestSource.text("src/main/java/io/nekohasekai/sagernet/bg/test/UrlTestRunner.kt")
        assertTrue(
            "the storing live probe keeps its one-retry loop; only the display run is single-attempt",
            runner.contains("val attempts = if (singleAttempt) 1 else 2") &&
                runner.contains("while (attempt < attempts)"),
        )
    }
}