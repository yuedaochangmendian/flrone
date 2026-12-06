package io.nekohasekai.sagernet.group

import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.ProxyGroup

/**
 * The automatic subscription **due selection** (Bettbox parity).
 *
 * Bettbox runs its automatic updates only while the app is in front: a 24 h
 * profiles timer plus the resume catch-up (`checkAndUpdateMissedProfiles`,
 * `lib/application.dart` / `lib/manager/app_manager.dart`). Flrone's cadence
 * lives in the UI engine for the same reason — a background refresh has no
 * document owner — so there is no WorkManager poll any more. This object keeps
 * only the shared arithmetic: which subscriptions are due right now, which both
 * the 24 h timer and the resume catch-up ask for through `subscription.due`.
 *
 * [interval] is ResolveAutoUpdate (GroupUpdater.cpp:429-440): the server's
 * profile-update-interval when followed and sent, else the group's interval,
 * else sub_auto_update. Nothing is automatic while sub_auto_update is off.
 */
object SubscriptionScheduler {

    const val MIN_INTERVAL_MINUTES = 30

    /** Bettbox's `_isProfileUpdateNeeded`: due only a minute past the interval. */
    private const val MISSED_UPDATE_GRACE_SECONDS = 60L

    /**
     * ResolveAutoUpdate (GroupUpdater.cpp:429-440) in seconds, 0 = not updated automatically: the server's
     * profile-update-interval when followed and sent, else the group's interval, else sub_auto_update. Nothing is
     * automatic while sub_auto_update is off.
     */
    fun interval(
        group: ProxyGroup,
        global: Int = DataStore.subAutoUpdate,
        respectServer: Boolean = DataStore.subRespectServerInterval,
    ): Long {
        if (global < MIN_INTERVAL_MINUTES || group.url.isEmpty() || group.archive || group.skipAutoUpdate) return 0L
        val options = group.subOptions
        val serverHours = group.subInfo.serverInterval
        if ((options.respectServerInterval ?: respectServer) && serverHours > 0) return serverHours * 3600L
        if (options.updateInterval > 0) return maxOf(options.updateInterval, MIN_INTERVAL_MINUTES) * 60L
        return global * 60L
    }

    /** The next due instant, or 0 when the group was never updated (due immediately). */
    private fun dueAt(lastUpdate: Long, interval: Long): Long =
        if (lastUpdate <= 0) 0 else lastUpdate + interval

    /**
     * Bettbox's `checkAndUpdateMissedProfiles`: the subscriptions due right
     * now, asked by the UI's 24 h timer and its resume catch-up. A failed
     * attempt is not recorded: Bettbox stamps `lastUpdateDate` only on success,
     * so the next foreground retries.
     *
     * Suspending on purpose: the call reads the whole group catalog and several
     * settings documents, so a caller has to be in a coroutine and can (as the
     * only caller does) run it on Dispatchers.IO instead of the UI thread.
     */
    suspend fun dueNow(): List<Long> = dueGroups(
        groups = GroupRepo.all(),
        now = nowSeconds(),
        global = DataStore.subAutoUpdate,
        respectServer = DataStore.subRespectServerInterval,
    )

    /**
     * Pure selection behind [dueNow] (unit-testable): every group whose
     * automatic interval is active and whose last successful update is at
     * least one interval plus [MISSED_UPDATE_GRACE_SECONDS] old. A group that
     * was never updated is due immediately.
     */
    internal fun dueGroups(
        groups: List<ProxyGroup>,
        now: Long,
        global: Int,
        respectServer: Boolean,
    ): List<Long> {
        if (global < MIN_INTERVAL_MINUTES) return emptyList()
        return buildList {
            for (group in groups) {
                val interval = interval(group, global, respectServer)
                if (interval <= 0) continue
                val due = dueAt(group.subLastUpdate, interval)
                // Bettbox: `now - (last + duration) > 1 minute`; never
                // updated (due = 0) is due immediately.
                if (due == 0L || due <= now - MISSED_UPDATE_GRACE_SECONDS) add(group.id)
            }
        }
    }

    private fun nowSeconds(): Long = System.currentTimeMillis() / 1000
}
