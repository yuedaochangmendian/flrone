package io.nekohasekai.sagernet.bg.test

import android.os.Parcelable
import kotlinx.parcelize.Parcelize

/**
 * The latency-probe fallback, used only when the user has not set `test_url`.
 * This is the same value as the settings registry's TEST_URL default (pinned by
 * a unit test): one documented fallback instead of each session path inventing
 * its own. FlClash's `generate_204` string was only reachable in one path.
 */
internal const val DEFAULT_TEST_URL = "http://cp.cloudflare.com/"

/** The URL a latency probe dials: the configured `test_url`, or [DEFAULT_TEST_URL]. */
internal fun effectiveTestUrl(configured: String): String =
    configured.trim().ifEmpty { DEFAULT_TEST_URL }

/**
 * One test session request. Empty/zero/negative option fields are filled from the settings in :bg
 * (`test_url`, `url_test_timeout_ms`, `test_concurrent`, `speed_test_mode`, `speed_test_timeout_ms`, `simple_dl_url`).
 * With [testCurrent] the running instance is measured and [profileIds] keys the result row.
 * [persistCurrentResult] stores that live result on the profile (the proxy page's card test).
 * [displayOnly] is the status card's variant (P0-2/P1-5): the result is pushed straight to the
 * dashboard wire — no document write, no catalog reload. A live display run never reaches the
 * engine at all (`FlroneCommands.displayCurrentAwait` measures directly, single attempt, no
 * session mutex); the flag only marks a non-live fallback session as show-only.
 */
@Parcelize
data class TestSpec(
    val kind: Int,
    val profileIds: LongArray = LongArray(0),
    val testCurrent: Boolean = false,
    val persistCurrentResult: Boolean = false,
    val displayOnly: Boolean = false,
    val scopeLabel: String = "",
    val url: String = "",
    val timeoutMs: Int = 0,
    val concurrency: Int = 0,
    val speedMode: Int = -1,
    val speedTimeoutMs: Int = 0,
    val simpleDlUrl: String = "",
) : Parcelable {

    override fun equals(other: Any?): Boolean = this === other ||
        other is TestSpec && kind == other.kind && profileIds.contentEquals(other.profileIds) &&
        testCurrent == other.testCurrent && persistCurrentResult == other.persistCurrentResult &&
        displayOnly == other.displayOnly &&
        scopeLabel == other.scopeLabel && url == other.url &&
        timeoutMs == other.timeoutMs && concurrency == other.concurrency && speedMode == other.speedMode &&
        speedTimeoutMs == other.speedTimeoutMs && simpleDlUrl == other.simpleDlUrl

    override fun hashCode(): Int = 31 * kind + profileIds.contentHashCode()

    companion object {
        const val KIND_URL = 0
        const val KIND_IP = 1
        const val KIND_SPEED = 2
    }
}
