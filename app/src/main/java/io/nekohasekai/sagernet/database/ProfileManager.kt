package io.nekohasekai.sagernet.database

import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.aidl.TrafficData
import io.nekohasekai.sagernet.ktx.Logs
import io.flrone.bridge.DartProfileStore
import io.flrone.bridge.DartProfileWriter
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import java.util.concurrent.CopyOnWriteArrayList

/**
 * The profile repository (the desktop's ProfilesRepo plus the list edits of Group.cpp) over the
 * Dart-owned `profiles.json` document. A group's members are its rows ordered by `user_order`,
 * kept dense (0..n-1 = the desktop's `profiles_json` index). Writes that change what a kept group
 * sort reads queue a [GroupSort] re-sort, as ProfilesRepo.cpp does.
 *
 * ADR 0005 final stage / ADR 0006 stage C2c2b1: the document is the ONLY store. Reads go through
 * [DartProfileStore]; a missing/corrupt document throws [io.flrone.bridge.ProfilesDocumentUnavailable] rather than
 * silently answering stale Room rows. Every write crosses [DartProfileWriter] (Dart owns the file,
 * the ids and the atomic edit); Room's `profiles` table is a migration source only and is never
 * read or written here.
 *
 * `runBlocking` remains only in [saveTestResult] and [clearTestResults]: the test runners and the
 * speed-test service call them from a synchronous path and already run on IO threads, so the short
 * channel round-trip is bridged there and never blocks the main thread.
 */
object ProfileManager {

    interface Listener {
        suspend fun onAdd(profile: ProxyEntity)
        suspend fun onUpdated(data: List<TrafficData>)
        suspend fun onUpdated(profile: ProxyEntity, noTraffic: Boolean)
        suspend fun onRemoved(groupId: Long, profileId: Long)
    }

    /**
     * The result of [batchDeleteProfiles]: [kept] holds the requested ids that were not deleted, [stopped] the running
     * profile this delete stopped (allow_stopping_active_profile).
     */
    class DeleteOutcome(
        @JvmField val ok: Boolean,
        @JvmField val deleted: List<Long>,
        @JvmField val kept: List<Long>,
        @JvmField val stopped: ProxyEntity? = null,
    )

    private val listeners = ArrayList<Listener>()

    suspend fun iterator(what: suspend Listener.() -> Unit) {
        synchronized(listeners) {
            listeners.toList()
        }.forEach { listener ->
            what(listener)
        }
    }

    fun addListener(listener: Listener) {
        synchronized(listeners) {
            listeners.add(listener)
        }
    }

    fun removeListener(listener: Listener) {
        synchronized(listeners) {
            listeners.remove(listener)
        }
    }

    // ------------------------------------------------------------------------------------------------ reads

    /**
     * Whether the one-time seed has produced the document. Kept for callers outside this object
     * that gate on the handover; it is **not** a fallback signal here — every read below uses
     * [DartProfileStore] and a missing document throws. A present-but-corrupt document is also
     * "exists" and throws from the read, which is the loud failure a bad handover needs.
     */
    fun documentAvailable(): Boolean = DartProfileStore.documentExists()

    fun getProfile(profileId: Long): ProxyEntity? {
        if (profileId <= 0L) return null
        return DartProfileStore.profile(profileId)
    }

    fun getProfiles(profileIds: List<Long>): List<ProxyEntity> {
        if (profileIds.isEmpty()) return listOf()
        return DartProfileStore.profiles(profileIds)
    }

    /** The group's profile ids in list order (Group::Profiles). */
    fun memberIds(groupId: Long): List<Long> = DartProfileStore.memberIds(groupId)

    /** The group's profiles in list order. */
    fun members(groupId: Long): List<ProxyEntity> = DartProfileStore.members(groupId)

    /** The profile the service runs (the desktop's started_id), 0 when stopped. */
    fun runningProfileId(): Long = if (DataStore.serviceState.started) DataStore.currentProfile else 0L

    /**
     * The running config was built from [profileId]: the started profile, or one of the profiles it pulled in (chain
     * hops, the group's landing / front proxy, auto-selector members, route outbounds), RunningUsesProfile.
     */
    fun runningUses(profileId: Long): Boolean {
        val running = runningProfileId()
        if (running <= 0L || profileId <= 0L) return false
        return profileId == running || profileId.toString() in DataStore.runningProfiles
    }

    // ------------------------------------------------------------------------------------------------ add

    /** One row's stored data — the (type, name, canonical JSON) triple the outbound model used to write. */
    data class StoredRow(val type: String, val name: String?, val outboundJson: String)

    /**
     * ProfilesRepo::AddProfile: appended to group [groupId], the current group when it is not a group id (<= 0).
     * Dart assigns the id and owns the row; the document is the only store. This is the model-free twin of the
     * removed `addProfile(Outbound)`: no `Outbound` is constructed, so the node editor stores a document Go
     * parsed without re-parsing it in Kotlin.
     */
    suspend fun addStoredProfile(
        type: String,
        name: String,
        outboundJson: String,
        groupId: Long = -1L,
    ): ProxyEntity {
        val gid = if (groupId <= 0) GroupRepo.currentId() else groupId
        val profile = ProxyEntity(
            groupId = gid,
            type = type,
            name = name,
            outboundJson = outboundJson,
        )
        DartProfileWriter.addProfiles(listOf(profile), gid)
        iterator { onAdd(profile) }
        GroupSort.repositionLater(mapOf(gid to listOf(profile.id)), SortInput.MEMBERSHIP)
        return profile
    }

    /**
     * ProfilesRepo::AddProfileBatch: appended to group [groupId] (the current group when <= 0) in input order.
     * One applyDocument call owns the whole batch (Dart assigns all ids atomically). Model-free: [rows] already
     * carry the stored (type, name, canonical JSON).
     */
    suspend fun addStoredProfileBatch(rows: List<StoredRow>, groupId: Long = -1L): List<ProxyEntity> {
        if (rows.isEmpty()) return emptyList()
        val gid = if (groupId <= 0) GroupRepo.currentId() else groupId
        val entities = rows.map { ProxyEntity(groupId = gid, type = it.type, name = it.name, outboundJson = it.outboundJson) }
        val added = DartProfileWriter.addProfiles(entities, gid)
        GroupRepo.postReload(gid)
        GroupSort.repositionLater(mapOf(gid to added.map { it.id }), SortInput.MEMBERSHIP)
        return added
    }

    // ------------------------------------------------------------------------------------------------ update

    suspend fun updateProfile(profile: ProxyEntity) {
        DartProfileWriter.updateProfiles(listOf(profile))
        iterator { onUpdated(profile, false) }
    }

    suspend fun updateProfile(profiles: List<ProxyEntity>) {
        DartProfileWriter.updateProfiles(profiles)
        profiles.forEach {
            iterator { onUpdated(it, false) }
        }
    }

    /**
     * Bytes moved around the running box's tracker (speed tests, TestRunner::creditTraffic): stored as a delta
     * in the Dart-owned document; the Dart queue applies it inside its serialized edit, so concurrent credits
     * cannot lose updates.
     */
    suspend fun addTraffic(profileId: Long, rx: Long, tx: Long) {
        DartProfileWriter.addTraffic(mapOf(profileId to Pair(rx, tx)))
    }

    // ------------------------------------------------------------------------------------------------ delete

    /** Deletes one profile (the list's own delete, no running-profile rule) and closes the gap in its group.
     *  Dart deletes the row and compacts userOrder itself. */
    suspend fun deleteProfile(groupId: Long, profileId: Long) {
        val exists = DartProfileStore.profile(profileId) != null
        if (!exists) return
        DartProfileWriter.deleteProfiles(listOf(profileId))
        if (DataStore.selectedProxy == profileId) {
            DataStore.selectedProxy = 0L
        }
        iterator { onRemoved(groupId, profileId) }
    }

    /**
     * ProfilesRepo::BatchDeleteProfiles through GroupUpdater's deleteProfiles: when the running profile is among
     * [profileIds] the service is stopped if [stopRunning] (allow_stopping_active_profile), otherwise that profile is
     * kept. Each affected group is reloaded once; Dart compacts the remaining positions in the same edit.
     */
    suspend fun batchDeleteProfiles(
        profileIds: List<Long>,
        stopRunning: Boolean = DataStore.allowStoppingActiveProfile,
    ): DeleteOutcome {
        val requested = profileIds.distinct()
        if (requested.isEmpty()) return DeleteOutcome(true, emptyList(), emptyList())
        val toDelete = ArrayList(requested)
        val running = runningProfileId()
        var stopping: ProxyEntity? = null
        if (running > 0 && running in toDelete) {
            if (stopRunning) {
                stopping = getProfile(running)
                SagerNet.stopService()
            } else {
                toDelete.remove(running)
            }
        }
        val groups = HashSet<Long>()
        val deleted = ArrayList<Long>()
        val ok = try {
            // Read the exact existing ids from the document before deleting so
            // the returned outcome (and the route/link cleanup callers) is as
            // precise as the old Room transaction's existingIds().
            val existing = DartProfileStore.profiles(toDelete)
            deleted.addAll(existing.map { it.id })
            groups.addAll(existing.map { it.groupId })
            DartProfileWriter.deleteProfiles(toDelete)
            true
        } catch (e: Exception) {
            Logs.w(e)
            deleted.clear()
            false
        }
        if (DataStore.selectedProxy in deleted) DataStore.selectedProxy = 0L
        for (gid in groups) GroupRepo.postReload(gid)
        val deletedSet = deleted.toHashSet()
        return DeleteOutcome(ok, deleted, requested.filter { it !in deletedSet }, stopping?.takeIf { ok && it.id in deletedSet })
    }

    // ------------------------------------------------------------------------------------------------ test results

    /**
     * Persists the test-result columns of [profile] (not its traffic or data), as one per-column patch.
     *
     * [runBlocking] here is deliberate: callers run on IO threads (TestRunner's
     * persist dispatcher / the speed test service) and are synchronous, so the
     * short channel round-trip is bridged; it never blocks the main thread.
     *
     * Fail closed: with no document owner (after the writer's bounded election
     * window) the write throws [io.flrone.bridge.ProfilesDocumentOwnerUnavailable]
     * instead of silently dropping the result; the test runners' persist loops
     * log it and keep the session's remaining results.
     */
    fun saveTestResult(profile: ProxyEntity) {
        saveTestResults(mapOf(profile.id to testResultPatch(profile)))
    }

    /**
     * The test-result columns of [profile] as one patch. Shared by the single
     * writer and the batch one so the two cannot drift.
     */
    fun testResultPatch(profile: ProxyEntity): Map<String, Any?> = mapOf(
        "latency" to profile.latency,
        "latency_at" to profile.latencyAt,
        "dl_speed" to profile.dlSpeed,
        "ul_speed" to profile.ulSpeed,
        "test_country" to profile.testCountry,
        "ip_out" to profile.ipOut,
        "test_error" to profile.testError,
    )

    /**
     * Persists a whole batch of test results in ONE document write.
     *
     * A group URL test reports its rows in batches (`TestSession.reportUrl`), and
     * the per-result path is a whole-document read-modify-write plus fsync
     * through the channel — 150 separate writes for one batch was the cost this
     * removes. The single-result path delegates here with a one-entry map.
     */
    fun saveTestResults(patches: Map<Long, Map<String, Any?>>) {
        if (patches.isEmpty()) return
        try {
            runBlocking(Dispatchers.IO) { DartProfileWriter.patchProfiles(patches) }
        } catch (e: io.flrone.bridge.ProfilesDocumentOwnerUnavailable) {
            Logs.w("test results for ${patches.size} profile(s) were not persisted: ${e.message}")
            throw e
        }
    }

    /** The speed-test result loop of TestRunner.cpp:614-648; [country] is an ISO code. */
    fun saveSpeedTestResult(
        profileId: Long,
        dl: String,
        ul: String,
        latencyMs: Int,
        country: String,
        error: String,
    ): ProxyEntity? {
        val profile = getProfile(profileId) ?: return null
        profile.applySpeedResult(dl, ul, latencyMs, country, error)
        saveTestResult(profile)
        return profile
    }

    // ------------------------------------------------------------------------------------------------ listeners

    // postUpdate: post to listeners, don't change the DB

    suspend fun postUpdate(profileId: Long, noTraffic: Boolean = false) {
        postUpdate(getProfile(profileId) ?: return, noTraffic)
    }

    suspend fun postUpdate(profile: ProxyEntity, noTraffic: Boolean = false) {
        iterator { onUpdated(profile, noTraffic) }
    }

    suspend fun postUpdate(data: List<TrafficData>) {
        if (data.isEmpty()) return
        iterator { onUpdated(data) }
    }

}
