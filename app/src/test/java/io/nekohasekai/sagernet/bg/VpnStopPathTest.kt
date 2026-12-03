package io.nekohasekai.sagernet.bg

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.atomic.AtomicReference

/**
 * CORE-17 and T7-11: the two stop/hand-off contracts of [VpnService] that used
 * to be implicit.
 *
 * The close + tun release run on one IO worker, in order, whatever the caller's
 * context (the normal stop arrives on the main looper); and a refused
 * `Core.startTun` drops the descriptor instead of reporting it as live. Both
 * helpers are plain JVM functions, so the Android service and libcore are not
 * needed here.
 */
class VpnStopPathTest {

    @Test
    fun `the native close and the tun release run in order off the caller's thread`() = runBlocking {
        val caller = Thread.currentThread().name
        val events = CopyOnWriteArrayList<String>()
        val releaseError = IllegalStateException("release failed")

        val result = stopNativeAndTunOnIo(
            close = { events.add("close@${Thread.currentThread().name}") },
            release = {
                events.add("release@${Thread.currentThread().name}")
                releaseError
            },
        )

        assertEquals(listOf("close", "release"), events.map { it.substringBefore('@') })
        assertSame(releaseError, result)
        for (event in events) {
            val thread = event.substringAfter('@')
            assertNotEquals(
                "a blocking JNI tail ran on the caller's thread ($thread): CORE-17 regressed",
                caller,
                thread,
            )
        }
    }

    @Test
    fun `a failed close is reported and still releases the tun`() = runBlocking {
        var closeFailure: Throwable? = null
        var released = false
        val closeError = IllegalStateException("close failed")

        val result = stopNativeAndTunOnIo(
            close = { throw closeError },
            release = {
                released = true
                null
            },
            onCloseFailure = { closeFailure = it },
        )

        assertSame(closeError, closeFailure)
        assertTrue("the tun release must run even after a failed close", released)
        assertNull(result)
    }

    @Test(expected = IllegalStateException::class)
    fun `a throwing release propagates to the service`() {
        runBlocking {
            stopNativeAndTunOnIo(close = {}, release = { throw IllegalStateException("release exploded") })
        }
    }

    @Test
    fun `a refused tun hand-off discards the fd and answers no tun`() {
        var discarded = 0
        val failure = AtomicReference<Throwable?>()
        val fd = tunFdAfterStart(
            fd = 7,
            start = { throw UnsatisfiedLinkError("libcore is unavailable") },
            discard = { discarded++ },
            onFailure = { failure.set(it) },
        )

        assertEquals("a refused hand-off must not report the descriptor", -1, fd)
        assertEquals("the unused descriptor must be closed", 1, discarded)
        assertTrue("the native failure must reach the log", failure.get() is UnsatisfiedLinkError)
    }

    @Test
    fun `an accepted tun hand-off returns the fd and keeps it`() {
        var discarded = 0
        val fd = tunFdAfterStart(fd = 7, start = {}, discard = { discarded++ })

        assertEquals(7, fd)
        assertEquals("an accepted tun must not be closed", 0, discarded)
    }
}
