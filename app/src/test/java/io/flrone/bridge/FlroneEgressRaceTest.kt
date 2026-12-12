package io.flrone.bridge

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.atomic.AtomicInteger

/**
 * KB-01's race contract, on the JVM: an HTTPS answer must keep the plaintext source off the
 * wire entirely, an exhausted HTTPS race must free it at once, a hanging race must still end
 * at the window, and the provider the operator chose by name must not be held at all.
 *
 * These drive [raceFirstAnswer] — the orchestration `FlroneEgress.race` runs — with fake
 * legs, so no OkHttp, no DataStore and no network are involved. The wait windows are short
 * and the assertions are about outcomes (asked / not asked, elapsed bounds), not about a
 * particular interleaving.
 */
class FlroneEgressRaceTest {

    // ------------------------------------------------------------------------------------------------ HTTPS wins

    @Test
    fun `an HTTPS answer never sends the held cleartext request`() = runBlocking(Dispatchers.Default) {
        val plaintext = AtomicInteger()
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://ipwho.is/") {
                delay(20)
                FlroneEgress.Info(ip = "203.0.113.7", isp = "Example ISP", asn = "AS64500")
            },
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                plaintext.incrementAndGet()
                FlroneEgress.Info(ip = "203.0.113.7")
            },
        )

        val answer = withTimeout(3_000) {
            raceFirstAnswer(sources, windowMs = 3_000, holdMs = 400, deferCleartext = true)
        }

        assertEquals("203.0.113.7", answer?.ip)
        // The regression released the hold as soon as the HTTPS job ended, answering or not,
        // and the plaintext leg then raced the cancel. Wait past the hold window and prove the
        // exit identity never went out in clear text.
        delay(600)
        assertEquals("HTTPS answered, so the session must not ask the cleartext source", 0, plaintext.get())
    }

    @Test
    fun `the legs that lost the race are cancelled, not awaited`() = runBlocking(Dispatchers.Default) {
        val late = AtomicInteger()
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://fast.invalid/") {
                delay(10)
                FlroneEgress.Info(ip = "203.0.113.20", isp = "Fast ISP")
            },
            EgressRaceSource<FlroneEgress.Info>("https://late.invalid/") {
                delay(300)
                late.incrementAndGet()
                FlroneEgress.Info(ip = "203.0.113.21", isp = "Late ISP")
            },
        )

        val started = System.currentTimeMillis()
        val answer = raceFirstAnswer(sources, windowMs = 2_000, holdMs = 0, deferCleartext = true)
        val elapsed = System.currentTimeMillis() - started

        assertEquals("203.0.113.20", answer?.ip)
        assertTrue("the first answer must not wait for a slow sibling: ${elapsed}ms", elapsed < 250)
        delay(400)
        assertEquals("a leg that lost the race must be cancelled before it asks again", 0, late.get())
    }

    // ------------------------------------------------------------------------------------------------ early release

    @Test
    fun `a fast total HTTPS failure frees the cleartext leg at once`() = runBlocking<Unit> {
        val plaintext = AtomicInteger()
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://free.freeipapi.com/api/v1/json") { delay(15); null },
            EgressRaceSource<FlroneEgress.Info>("https://api.ip.sb/geoip") { delay(25); null },
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                plaintext.incrementAndGet()
                FlroneEgress.Info(ip = "198.51.100.4", isp = "Fallback ISP")
            },
        )

        val started = System.currentTimeMillis()
        val answer = withTimeout(2_000) {
            raceFirstAnswer(sources, windowMs = 2_000, holdMs = 1_500, deferCleartext = true)
        }
        val elapsed = System.currentTimeMillis() - started

        assertEquals("198.51.100.4", answer?.ip)
        assertEquals(1, plaintext.get())
        assertTrue(
            "the hold must end when every HTTPS leg failed, not at its window: ${elapsed}ms",
            elapsed < 1_000,
        )
    }

    @Test
    fun `the hold follows the last HTTPS leg, not the first failure`() = runBlocking<Unit> {
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://fast-fail.invalid/") { delay(10); null },
            EgressRaceSource<FlroneEgress.Info>("https://slow-fail.invalid/") { delay(250); null },
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                FlroneEgress.Info(ip = "203.0.113.11", isp = "Fallback ISP")
            },
        )

        val started = System.currentTimeMillis()
        val answer = withTimeout(2_000) {
            raceFirstAnswer(sources, windowMs = 2_000, holdMs = 5_000, deferCleartext = true)
        }
        val elapsed = System.currentTimeMillis() - started

        assertEquals("203.0.113.11", answer?.ip)
        assertTrue(
            "one finished HTTPS leg must not free the hold while a sibling still runs: ${elapsed}ms",
            elapsed >= 200,
        )
    }

    // ------------------------------------------------------------------------------------------------ windows

    @Test
    fun `a hanging race ends at the window without asking the held leg`() = runBlocking<Unit> {
        val plaintext = AtomicInteger()
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://slow.invalid/") { delay(60_000); null },
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                plaintext.incrementAndGet()
                FlroneEgress.Info(ip = "203.0.113.9")
            },
        )

        val started = System.currentTimeMillis()
        val answer = raceFirstAnswer(sources, windowMs = 150, holdMs = 5_000, deferCleartext = true)
        val elapsed = System.currentTimeMillis() - started

        assertNull("a hang must report failure, not an invented answer", answer)
        assertEquals("the hold outlives the race window, so the leg must never ask", 0, plaintext.get())
        assertTrue("the race must end at its window: ${elapsed}ms", elapsed >= 100 && elapsed < 1_500)
    }

    @Test
    fun `the hold window frees the cleartext leg while HTTPS is still in flight`() = runBlocking<Unit> {
        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("https://slow.invalid/") { delay(60_000); null },
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                FlroneEgress.Info(ip = "198.51.100.8", isp = "Fallback ISP")
            },
        )

        val started = System.currentTimeMillis()
        val answer = withTimeout(2_000) {
            raceFirstAnswer(sources, windowMs = 2_000, holdMs = 120, deferCleartext = true)
        }
        val elapsed = System.currentTimeMillis() - started

        assertEquals("198.51.100.8", answer?.ip)
        assertTrue("the cleartext leg waits for the hold window first: ${elapsed}ms", elapsed >= 90)
    }

    // ------------------------------------------------------------------------------------------------ explicit choice

    @Test
    fun `the provider chosen for its plaintext answer is raced at once`() = runBlocking<Unit> {
        // Only an automatic (or named-HTTPS) choice is held back (KB-01); an explicit ip-api
        // pick is the operator asking for that source, so it must not wait.
        assertTrue(holdsCleartext("auto"))
        assertTrue(holdsCleartext("ipwho"))
        assertFalse(holdsCleartext("ip-api"))

        val sources = listOf(
            EgressRaceSource<FlroneEgress.Info>("http://ip-api.com/json") {
                FlroneEgress.Info(ip = "203.0.113.5", isp = "Example ISP")
            },
            EgressRaceSource<FlroneEgress.Info>("https://ipwho.is/") { delay(60_000); null },
        )

        val started = System.currentTimeMillis()
        val answer = withTimeout(1_000) {
            raceFirstAnswer(sources, windowMs = 1_000, holdMs = 5_000, deferCleartext = false)
        }
        val elapsed = System.currentTimeMillis() - started

        assertEquals("203.0.113.5", answer?.ip)
        assertTrue("an explicitly chosen plaintext provider must not be held: ${elapsed}ms", elapsed < 500)
    }
}
