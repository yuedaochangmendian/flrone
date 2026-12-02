package io.flrone.flutter

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/**
 * Bettbox parity for automatic subscription updates: there is no WorkManager
 * poll any more. The cadence lives in the UI engine — a 24 h foreground timer
 * plus the resume catch-up — and both ask the host for the due ids through
 * `subscription.due`. The Dart queue then refreshes them with a 2 s pause
 * between groups, exactly like Bettbox's `autoUpdateProfiles` loop.
 *
 * These pieces need a device engine/looper, so the test pins the source shape
 * (the same contract style used elsewhere in this package).
 */
class SubscriptionPollWiringTest {

    private fun source(path: String): String {
        val file = File(path)
        assertTrue("source not found: ${file.absolutePath}", file.exists())
        return file.readText()
    }

    private val scheduler by lazy {
        source("src/main/java/io/nekohasekai/sagernet/group/SubscriptionScheduler.kt")
    }
    private val app by lazy { source("../flutter/lib/app.dart") }
    private val engine by lazy { source("../flutter/lib/services/subscription_engine.dart") }
    private val queue by lazy { source("../flutter/lib/services/subscription_queue.dart") }
    private val entry by lazy { source("../flutter/lib/ui_engine.dart") }

    @Test
    fun `there is no WorkManager poll left`() {
        assertFalse("the WorkManager API must be gone", scheduler.contains("androidx.work"))
        assertFalse("the remote worker must be gone", scheduler.contains("RemoteCoroutineWorker"))
        assertFalse("there is no poll result to retry", scheduler.contains("Result.retry()"))
        assertFalse("the foreground flag belonged to the poll", scheduler.contains("UiForeground"))
        assertTrue("the due selection stays", scheduler.contains("fun dueNow()"))
        assertTrue(scheduler.contains("internal fun dueGroups("))
    }

    @Test
    fun `the UI engine owns the 24h foreground timer`() {
        assertTrue(app.contains("Duration(hours: 24)"))
        assertTrue(app.contains("Timer.periodic("))
        assertTrue(app.contains("widget.controller.refreshDueSubscriptions()"))
    }

    @Test
    fun `the batch refresh pauses two seconds between groups`() {
        assertTrue(engine.contains("autoRefreshGap = Duration(seconds: 2)"))
        assertTrue(engine.contains("delayBefore:"))
        assertTrue(engine.contains("await queue.awaitIdle()"))
        assertTrue(queue.contains("job.delayBefore"))
        assertTrue(entry.contains("case 'subscription.refreshMany':"))
        assertTrue(entry.contains("await runtime.refreshMany("))
    }
}
