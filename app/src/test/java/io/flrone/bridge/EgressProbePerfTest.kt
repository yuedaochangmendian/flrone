package io.flrone.bridge

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.yield
import okhttp3.OkHttpClient
import okhttp3.Request
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The host-side IP-card performance contract, on the JVM: budget selection,
 * prewarm coalescing, tap de-duplication and cancellation. No Android runtime,
 * no DataStore and no network: only the pure gates the production probe uses.
 */
class EgressProbePerfTest {

    @After
    fun reset() {
        FlroneEgress.invalidate()
    }

    // ------------------------------------------------------------------------------------------------ budgets

    @Test
    fun `the cleartext hold keeps the reviewed 700ms while the probe keeps an eight second cap`() {
        val budget = FlroneEgress.probeBudget
        // KB-01: the hold is a privacy window, not a speed knob. The pre.59 cut to
        // 300 ms let the cleartext request fire before any HTTPS answer on slow routes.
        assertEquals(700L, budget.primaryMs)
        assertEquals(8_000L, budget.totalMs)
        assertTrue(
            "A slow but reachable node still needs a generous fallback window",
            budget.remainingAfter(budget.primaryMs) >= 7_000L,
        )
        assertEquals(0L, budget.remainingAfter(budget.totalMs))
        assertEquals(0L, budget.remainingAfter(budget.totalMs + 1_000L))
    }

    @Test
    fun `the legacy grace arithmetic keeps the reviewed 1200ms window`() {
        val budget = FlroneEgress.probeBudget
        // The race is first-success; no path consumes the grace. This pins the
        // arithmetic contract only, not a runtime guarantee.
        assertEquals(1_200L, budget.primaryMs + budget.identityGraceMs)
        assertEquals(500L, budget.identityAfter(budget.primaryMs))
        assertEquals(0L, budget.identityAfter(budget.totalMs))
    }

    @Test
    fun `overlay and grace windows never exceed the remaining probe budget`() {
        val budget = FlroneEgress.probeBudget
        assertEquals(1_200L, budget.locationAfter(0L))
        assertEquals(500L, budget.locationAfter(budget.totalMs - 500L))
        assertEquals(0L, budget.locationAfter(budget.totalMs))
        assertTrue(budget.locationAfter(budget.totalMs - 1L) <= budget.remainingAfter(budget.totalMs - 1L))
        assertTrue(budget.identityAfter(budget.totalMs - 1L) <= budget.remainingAfter(budget.totalMs - 1L))
    }

    @Test
    fun `a location-only fallback is recognised as identity-poor`() {
        val locationOnly = FlroneEgress.Info(ip = "203.0.113.7", country = "US", city = "Ashburn")
        val rich = FlroneEgress.Info(ip = "203.0.113.7", isp = "Example ISP", asn = "AS1")
        assertFalse(locationOnly.hasIdentityFields())
        assertTrue(rich.hasIdentityFields())
    }

    // ------------------------------------------------------------------------------------------------ race exhaustion

    @Test
    fun `the cleartext hold stands while HTTPS is in flight and ends early when it is exhausted`() = runBlocking<Unit> {
        // KB-01: the hold is a privacy window. It must not expire early just because
        // the card is impatient, but once every HTTPS source has failed there is
        // nothing left to protect and the cleartext source may go at once.
        val released = CompletableDeferred<Unit>()
        val started = System.currentTimeMillis()
        val held = launch { holdCleartext(released, 5_000L) }
        delay(150L)
        assertTrue("the hold must stand while HTTPS is still in flight", held.isActive)
        released.complete(Unit)
        withTimeout(1_000L) { held.join() }
        assertTrue(
            "the hold must end as soon as HTTPS is exhausted, not wait out the window",
            System.currentTimeMillis() - started < 2_000L,
        )
        // With no release the window itself is the ceiling.
        val never = CompletableDeferred<Unit>()
        val capped = System.currentTimeMillis()
        holdCleartext(never, 150L)
        assertTrue(System.currentTimeMillis() - capped >= 100L)
    }

    @Test
    fun `a total failure ends the wait at once instead of the whole budget`() = runBlocking<Unit> {
        // The card's "IP always takes 8 s": every source failed fast, but the old
        // `answers.receive()` had no way to learn the race was lost.
        val answers = Channel<FlroneEgress.Info>(Channel.UNLIMITED)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val jobs = listOf(scope.launch { }, scope.launch { })
            val started = System.currentTimeMillis()
            assertNull(awaitFirstAnswer(answers, jobs, 8_000L))
            val elapsed = System.currentTimeMillis() - started
            assertTrue("the wait must not burn the probe budget after every source failed: ${elapsed}ms", elapsed < 2_000L)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `the first answer wins without waiting for a slow sibling`() = runBlocking<Unit> {
        val answers = Channel<FlroneEgress.Info>(Channel.UNLIMITED)
        val answer = FlroneEgress.Info(ip = "203.0.113.7")
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val jobs = listOf(
                scope.launch { answers.send(answer) },
                scope.launch { delay(60_000L) },
            )
            val started = System.currentTimeMillis()
            assertSame(answer, awaitFirstAnswer(answers, jobs, 8_000L))
            assertTrue(System.currentTimeMillis() - started < 2_000L)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `a hanging race still stops at the window`() = runBlocking<Unit> {
        val answers = Channel<FlroneEgress.Info>(Channel.UNLIMITED)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val jobs = listOf(scope.launch { delay(60_000L) })
            val started = System.currentTimeMillis()
            assertNull(awaitFirstAnswer(answers, jobs, 150L))
            assertTrue(System.currentTimeMillis() - started >= 100L)
        } finally {
            scope.cancel()
        }
    }

    // ------------------------------------------------------------------------------------------------ cache gate

    @Test
    fun `an invalidated cache is never fresh, even after a manual touch`() {
        FlroneEgress.invalidate()
        assertFalse(FlroneEgress.isFresh(direct = false))
        assertFalse(FlroneEgress.isFresh(direct = true))
        FlroneEgress.touch(direct = true)
        assertFalse("A timestamp without an answer is not a cache", FlroneEgress.isFresh(direct = true))
    }

    // ------------------------------------------------------------------------------------------------ tap de-dup

    @Test
    fun `three forced taps on one route start one race`() = runBlocking<Unit> {
        val gate = EgressProbeGate()
        val release = CompletableDeferred<Unit>()
        val answer = FlroneEgress.Info(ip = "198.51.100.1")
        var bodies = 0

        val first = async {
            gate.run(direct = false, force = true) {
                bodies++
                release.await()
                answer
            }
        }
        val second = async { gate.run(direct = false, force = true) { bodies++; answer } }
        val third = async { gate.run(direct = false, force = true) { bodies++; answer } }

        withTimeout(1_000L) { while (!gate.inFlight || bodies != 1) yield() }
        release.complete(Unit)

        assertSame(answer, withTimeout(1_000L) { first.await() })
        assertSame(answer, withTimeout(1_000L) { second.await() })
        assertSame(answer, withTimeout(1_000L) { third.await() })
        assertEquals(1, gate.starts)
        assertEquals(1, bodies)
        // The race already ran with force, so joining taps need no upgrade.
        assertEquals(0, gate.upgrades)
    }

    @Test
    fun `a forced tap upgrades a running prewarm instead of restarting it`() = runBlocking<Unit> {
        val gate = EgressProbeGate()
        val release = CompletableDeferred<Unit>()
        val answer = FlroneEgress.Info(ip = "198.51.100.2")
        var bodies = 0

        val warm = async {
            gate.run(direct = true, force = false) {
                bodies++
                release.await()
                answer
            }
        }
        withTimeout(1_000L) { while (!gate.inFlight) yield() }
        val tap = async { gate.run(direct = true, force = true) { bodies++; answer } }
        withTimeout(1_000L) { while (gate.upgrades == 0) yield() }
        release.complete(Unit)

        assertSame(answer, withTimeout(1_000L) { warm.await() })
        assertSame(answer, withTimeout(1_000L) { tap.await() })
        assertEquals(1, gate.starts)
        assertEquals(1, bodies)
        assertEquals(1, gate.upgrades)
    }

    // ------------------------------------------------------------------------------------------------ cancel

    @Test
    fun `a route flip cancels the superseded probe and starts the new one`() = runBlocking<Unit> {
        val gate = EgressProbeGate()
        val client = OkHttpClient()
        val staleRelease = CompletableDeferred<Unit>()
        val stale = FlroneEgress.Info(ip = "198.51.100.9")
        val fresh = FlroneEgress.Info(ip = "198.51.100.10")
        val staleCall = client.newCall(Request.Builder().url("http://198.51.100.9/").build())

        val old = async {
            gate.run(direct = false, force = false) { calls ->
                calls.add(staleCall)
                staleRelease.await()
                stale
            }
        }
        withTimeout(1_000L) { while (!gate.inFlight) yield() }

        val newer = async { gate.run(direct = true, force = false) { fresh } }
        staleRelease.complete(Unit)
        assertSame(fresh, withTimeout(1_000L) { newer.await() })
        assertEquals("A different route must not join the old answer", 2, gate.starts)
        assertTrue(
            "The calls of the superseded probe must be cancelled",
            staleCall.isCanceled(),
        )
        // The superseded owner still returns its own answer; only joiners of the old
        // route are cancelled, so a delayed old call cannot poison the new one.
        assertSame(stale, withTimeout(1_000L) { old.await() })
    }

    @Test
    fun `cancelActive cancels the calls of the probe in flight`() = runBlocking<Unit> {
        val gate = EgressProbeGate()
        val client = OkHttpClient()
        val started = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val answer = FlroneEgress.Info(ip = "198.51.100.3")
        val call = client.newCall(Request.Builder().url("http://198.51.100.3/").build())

        val probe = async {
            gate.run(direct = false, force = false) { calls ->
                calls.add(call)
                started.complete(Unit)
                release.await()
                answer
            }
        }
        withTimeout(1_000L) { started.await() }
        gate.cancelActive()
        assertTrue("cancelActive must cancel the in-flight OkHttp call", call.isCanceled())

        release.complete(Unit)
        assertSame(answer, withTimeout(1_000L) { probe.await() })
        // Idle gates must not throw, and a second call is harmless.
        gate.cancelActive()
    }

    @Test
    fun `a new tunnel cannot join or be overwritten by a cancelled tunnel probe`() = runBlocking<Unit> {
        val gate = EgressProbeGate()
        val entered = CompletableDeferred<Unit>()
        val release = CompletableDeferred<Unit>()
        val late = OkHttpClient().newCall(Request.Builder().url("https://example.invalid/").build())
        var cached = ""
        val previous = async {
            gate.run(direct = false, force = false) { calls ->
                entered.complete(Unit)
                release.await()
                assertFalse(calls.add(late))
                assertTrue(late.isCanceled())
                assertFalse(calls.publish { cached = "stale" })
                FlroneEgress.Info()
            }
        }
        try {
            withTimeout(2_000) { entered.await() }
            gate.cancelActive()
            withTimeout(2_000) {
                gate.run(direct = false, force = false) { calls ->
                    assertTrue(calls.publish { cached = "fresh" })
                    FlroneEgress.Info()
                }
            }
        } finally {
            release.complete(Unit)
        }
        previous.await()
        assertEquals(2, gate.starts)
        assertEquals("fresh", cached)
    }

    // ------------------------------------------------------------------------------------------------ prewarm

    @Test
    fun `connected route change and foreground triggers warm once`() = runBlocking<Unit> {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val started = CompletableDeferred<Unit>()
            var calls = 0
            var directSeen: Boolean? = null
            val prewarmer = EgressPrewarmer(scope, 4_000L) { direct ->
                calls++
                directSeen = direct
                started.complete(Unit)
                delay(60_000L)
            }

            prewarmer.trigger(direct = false) // service Connected
            withTimeout(1_000L) { started.await() }
            prewarmer.trigger(direct = false) // route version moved
            prewarmer.trigger(direct = false) // app foreground

            assertEquals(1, calls)
            assertEquals(1, prewarmer.starts)
            assertEquals(false, directSeen)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `a new trigger burst after completion warms again`() = runBlocking<Unit> {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val firstDone = CompletableDeferred<Unit>()
            val secondStarted = CompletableDeferred<Unit>()
            val release = CompletableDeferred<Unit>()
            var calls = 0
            val prewarmer = EgressPrewarmer(scope, 4_000L) { _ ->
                calls++
                if (calls == 1) {
                    firstDone.complete(Unit)
                } else {
                    secondStarted.complete(Unit)
                    release.await()
                }
            }

            prewarmer.trigger(direct = true)
            withTimeout(1_000L) { firstDone.await() }
            prewarmer.trigger(direct = true)
            withTimeout(1_000L) { secondStarted.await() }

            assertEquals(2, calls)
            assertEquals(2, prewarmer.starts)
            release.complete(Unit)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun `cancel stops an outstanding prewarm`() = runBlocking<Unit> {
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val started = CompletableDeferred<Unit>()
            val cancelled = CompletableDeferred<Unit>()
            val prewarmer = EgressPrewarmer(scope, 4_000L) {
                started.complete(Unit)
                try {
                    delay(60_000L)
                } finally {
                    cancelled.complete(Unit)
                }
            }

            prewarmer.trigger(direct = false)
            withTimeout(1_000L) { started.await() }
            prewarmer.cancel()
            withTimeout(1_000L) { cancelled.await() }
            assertEquals(1, prewarmer.starts)

            // Cancelling twice is harmless; a shutdown must not throw.
            prewarmer.cancel()
            assertEquals(1, prewarmer.starts)
        } finally {
            scope.cancel()
        }
    }
}
