package io.nekohasekai.sagernet.bg

import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * T7-05: a foreground service must post its notification, so the post is retried and its final
 * failure is reported instead of being swallowed.
 *
 * The retry loop is pinned here with an injected sleep: the assertions are how many times the post
 * ran, which backoff it waited between attempts, and that the last error is what the caller sees.
 */
class ForegroundPostTest {

    private class Recorder {
        val backoffs = mutableListOf<Long>()
        var attempts = 0

        fun sleep(ms: Long) {
            backoffs += ms
        }
    }

    private fun attempt(
        recorder: Recorder,
        maxAttempts: Int = ForegroundPost.MAX_ATTEMPTS,
        post: suspend () -> Unit,
    ): Result<Unit> = runBlocking {
        ForegroundPost.attempt(
            post = {
                recorder.attempts += 1
                post()
            },
            maxAttempts = maxAttempts,
            sleep = { recorder.sleep(it) },
        )
    }

    @Test
    fun `a successful post runs exactly once and waits for nothing`() {
        val recorder = Recorder()
        val result = attempt(recorder) { }
        assertTrue("a successful post must not fail", result.isSuccess)
        assertEquals(1, recorder.attempts)
        assertTrue("no backoff on the first attempt: ${recorder.backoffs}", recorder.backoffs.isEmpty())
    }

    @Test
    fun `a transient failure is retried and can still succeed`() {
        val recorder = Recorder()
        var failuresLeft = 2
        val result = attempt(recorder) {
            if (failuresLeft-- > 0) throw IllegalStateException("binder hiccup")
        }
        assertTrue("the third attempt succeeded: $result", result.isSuccess)
        assertEquals(ForegroundPost.MAX_ATTEMPTS, recorder.attempts)
        // The waits before attempts 2 and 3, i.e. outside the platform's 5 s window.
        assertEquals(listOf(ForegroundPost.FIRST_BACKOFF_MS, ForegroundPost.FIRST_BACKOFF_MS * 2), recorder.backoffs)
        assertTrue(recorder.backoffs.sum() < 5_000L)
    }

    @Test
    fun `every attempt failing returns the last error instead of throwing`() {
        val recorder = Recorder()
        var last = -1
        val result = attempt(recorder) {
            last += 1
            throw IllegalStateException("failure $last")
        }
        assertEquals(ForegroundPost.MAX_ATTEMPTS, recorder.attempts)
        val error = result.exceptionOrNull() as? IllegalStateException
        // The message of the final attempt: the one the service reports.
        assertEquals("failure 2", error?.message)
    }

    @Test
    fun `a legal exception type is enough to retry`() {
        // SecurityException / IllegalArgumentException / RemoteServiceException all land here: the
        // loop is about "the notification is not up", not about one class of platform error.
        val recorder = Recorder()
        var first = true
        val result = attempt(recorder) {
            if (first) {
                first = false
                throw SecurityException("missing FOREGROUND_SERVICE type")
            }
        }
        assertTrue(result.isSuccess)
        assertEquals(2, recorder.attempts)
    }

    @Test
    fun `the retry policy is bounded and its backoff is monotonic`() {
        assertEquals(0L, ForegroundPost.backoffMs(0))
        assertEquals(ForegroundPost.FIRST_BACKOFF_MS, ForegroundPost.backoffMs(1))
        assertTrue(ForegroundPost.backoffMs(2) > ForegroundPost.backoffMs(1))
        assertTrue("MAX_ATTEMPTS must be more than one to be a retry", ForegroundPost.MAX_ATTEMPTS > 1)
    }

    @Test
    fun `one attempt is honoured when the caller asks for it`() {
        val recorder = Recorder()
        val result = attempt(recorder, maxAttempts = 1) { throw IllegalStateException("once") }
        assertEquals(1, recorder.attempts)
        assertTrue(result.isFailure)
        assertTrue(recorder.backoffs.isEmpty())
    }
}
