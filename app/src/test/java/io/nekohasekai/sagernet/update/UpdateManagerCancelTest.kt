package io.nekohasekai.sagernet.update

import org.junit.Assert.assertSame
import org.junit.Test

/**
 * The updater's one shared state machine: a single check/download at a time.
 *
 * `Installing` is the only state a user cancel has to release itself. Its answer comes from the
 * PackageInstaller, and a dismissed install prompt never produces one, while `check`,
 * `download` and `installVerified` all refuse to start while the state is set — an unanswered
 * install used to wedge the updater for the life of the process.
 */
class UpdateManagerCancelTest {

    private fun offer() = UpdateChecker.Offer(
        UpdateChecker.Release("v9.9.9", "https://example.invalid/r", "", false, emptyList()),
        "9.9.9",
        999,
        "arm64-v8a",
        null,
        null,
        "browser only",
        "",
    )

    @Test
    fun `a checking flow is reset by a cancel`() {
        assertSame(UpdateManager.State.Idle, UpdateManager.stateAfterCancel(UpdateManager.State.Checking))
    }

    @Test
    fun `an unanswered install is released by a cancel`() {
        assertSame(
            UpdateManager.State.Idle,
            UpdateManager.stateAfterCancel(UpdateManager.State.Installing(offer())),
        )
    }

    @Test
    fun `a cancelled download is left to its own coroutine tail`() {
        val downloading = UpdateManager.State.Downloading(offer(), 10, 100)
        assertSame(downloading, UpdateManager.stateAfterCancel(downloading))
        val verifying = UpdateManager.State.Verifying(offer())
        assertSame(verifying, UpdateManager.stateAfterCancel(verifying))
    }

    @Test
    fun `finished states survive a cancel`() {
        for (state in listOf(
            UpdateManager.State.Idle,
            UpdateManager.State.UpToDate,
            UpdateManager.State.Available(offer()),
            UpdateManager.State.Failed(null, "boom"),
        )) {
            assertSame(state, UpdateManager.stateAfterCancel(state))
        }
    }
}
