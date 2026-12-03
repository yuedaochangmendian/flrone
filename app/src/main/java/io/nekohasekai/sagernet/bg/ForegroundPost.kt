package io.nekohasekai.sagernet.bg

import kotlinx.coroutines.delay

/**
 * T7-05: posting the foreground notification used to swallow every failure into a Toast.
 *
 * `Service.startForeground` is the one call a `startForegroundService` start cannot skip: a
 * service that answers the start and never posts its notification is killed by the platform once
 * the ~5 s window is over (`ForegroundServiceDidNotStartInTimeException`), with nothing in the app
 * to explain it. The failure was reported nowhere — a Toast from a service is invisible on modern
 * Android and, on API 31+, background Toasts are dropped outright.
 *
 * A failure here is usually transient (the system under memory pressure, a binder hiccup while
 * the notification service restarts), so the post is retried a couple of times with a short
 * backoff, all inside the platform's window. When every attempt fails the caller is told and
 * fails the start with a visible error instead of pretending to be a foreground service.
 *
 * Pure except for [delay]: [sleep] is a seam so a JVM test pins the retry count and the backoff
 * sequence without waiting.
 */
internal object ForegroundPost {

    /**
     * Three attempts with 100 ms and 200 ms of backoff spend 300 ms of the platform's window, so
     * a retried post still lands well inside the 5 s `startForegroundService` budget.
     */
    const val MAX_ATTEMPTS = 3

    /** The first backoff; later attempts multiply it by the attempt number. */
    const val FIRST_BACKOFF_MS = 100L

    /** Backoff before [attempt] (0 is the first attempt and waits for nothing). */
    fun backoffMs(attempt: Int): Long =
        if (attempt <= 0) 0L else FIRST_BACKOFF_MS * attempt

    /**
     * Runs [post] until it succeeds or [maxAttempts] is spent.
     *
     * The failure is returned, never thrown: the caller decides what a foreground service that
     * cannot post its own notification means (here: fail the start).
     */
    suspend fun attempt(
        post: suspend () -> Unit,
        maxAttempts: Int = MAX_ATTEMPTS,
        sleep: suspend (Long) -> Unit = { delay(it) },
    ): Result<Unit> {
        var lastError: Throwable? = null
        val attempts = maxAttempts.coerceAtLeast(1)
        for (attempt in 0 until attempts) {
            backoffMs(attempt).takeIf { it > 0L }?.let { sleep(it) }
            try {
                post()
                return Result.success(Unit)
            } catch (error: Exception) {
                // startForeground throws unchecked platform exceptions (SecurityException,
                // IllegalArgumentException, RemoteServiceException, ...): every one of them means
                // "the notification is not up", which is the thing being retried.
                lastError = error
            }
        }
        return Result.failure(lastError ?: IllegalStateException("startForeground did not run"))
    }
}
