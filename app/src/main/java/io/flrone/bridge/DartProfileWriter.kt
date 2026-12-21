package io.flrone.bridge

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.database.ProxyGroup
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import java.util.Collections
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException

/**
 * Kotlin -> Dart write bridge for the profiles/groups document (ADR 0005 final
 * stage, S6 owner cutover). Dart is the **only** writer of that document; every
 * catalog mutation — from the UI relay, the subscription importer, the test
 * runners or a backup restore — funnels through the single `document` channel
 * method. There is deliberately no second write protocol and no Room mirror.
 *
 * Owner election (single-engine): the **UI engine** is the only owner. Its
 * `FlronePlatformBridge.attach()` elects it explicitly ([attachUi]); the UI
 * engine hosts the real `io.flrone/profiles_doc` handler
 * (`flutter/lib/ui_engine.dart` runs the full document op set). The former
 * service-engine fallback is dormant code and is never created by the runtime;
 * [attachService] is refused while a UI owner is attached. One writable channel
 * at a time — a second role cannot steal the owner. When the UI closes, its
 * detach fails every in-flight call and the next call either waits for a
 * returning owner or fails loudly; a structural write is never silently lost.
 *
 * The transport is a small envelope: `invokeMethod("document", {id, method,
 * args})`, where `method` is the Dart document op (`applyDocument`,
 * `configurationWrite`, `nodeList`, …) and `args` is its unchanged payload.
 * The root isolate of the owning engine forwards it to its worker and echoes
 * the id back with the reply. Kotlin keeps the pending continuations keyed by
 * that id; a `ReplyGate` makes detach and a late reply settle exactly once.
 *
 * Every method here is a thin row-mapper/forwarder: no profile logic lives in
 * Kotlin. Callers on a synchronous thread wrap the suspend call in `runBlocking`
 * on an IO thread (ProfileManager/GroupRepo), so the caller's thread is never
 * blocked. The channel invoke itself is `@UiThread` (FlutterJNI), so [call]
 * marshals onto the main thread with a post — never a wait — and the caller
 * resumes on its own dispatcher when Dart replies.
 */
object DartProfileWriter {

    private const val DOCUMENT = "document"
    private const val APPLY = "applyDocument"

    /** Which Dart engine currently owns the profiles document. */
    enum class OwnerRole { NONE, SERVICE, UI }

    /** The small ack Dart replies to an apply, never the whole document. */
    data class WriteResult(
        val nextProfileId: Long,
        val nextGroupId: Long,
        /** Client id (negative) -> id Dart assigned, per table. */
        val profileIds: Map<Long, Long>,
        val groupIds: Map<Long, Long>,
    )

    @Volatile
    private var channel: MethodChannel? = null

    @Volatile
    private var role: OwnerRole = OwnerRole.NONE

    /** The UI engine's messenger, remembered but NOT attached as owner. */
    @Volatile
    private var uiMessenger: BinaryMessenger? = null

    /**
     * Calls waiting for a Dart reply, as `fail(exception)` closures. [detach]
     * fails them explicitly: a write in flight when the owner engine went away
     * otherwise never resumed and its `runBlocking(Dispatchers.IO)` caller
     * parked a thread forever. A closure keeps the cancellation type out of the
     * set's signature.
     */
    private val pending: MutableSet<(Throwable) -> Unit> =
        Collections.newSetFromMap(ConcurrentHashMap<(Throwable) -> Unit, Boolean>())

    /**
     * The envelope's per-call id (KB-10). Atomic: the profile writers run on
     * several IO workers, and a plain `@Volatile var` + `++` loses increments
     * under that concurrency. Dart's `profiles_doc` handler reads `method`/`args`
     * only, so the id is a diagnostic correlator today rather than a reply key —
     * keep it unique and never reuse it for routing.
     */
    private val nextId = AtomicInteger()

    /** Allocates the next envelope id; visible for the JVM concurrency test. */
    internal fun nextEnvelopeId(): Int = nextId.incrementAndGet()

    /** The UI engine hands its messenger over for fallback election. No attach. */
    fun registerUiMessenger(messenger: BinaryMessenger) {
        uiMessenger = messenger
    }

    /** Drops the remembered UI messenger when its engine is destroyed/closed. */
    @Synchronized
    fun clearUiMessenger() {
        uiMessenger = null
    }

    /**
     * Elects the service engine as owner. Refused while a UI owner is
     * attached: the single-engine UI owns the document, and a dormant service
     * engine fallback must never steal ownership from the live one (the
     * reverse of the old election — there is only ever one writer).
     *
     * Kept for the dormant service-engine fallback path: when no UI owner
     * exists (a tile/boot start that built the fallback engine first), the
     * service engine may still take the document over.
     */
    @Synchronized
    fun attachService(messenger: BinaryMessenger): Boolean {
        if (role == OwnerRole.SERVICE && channel != null) return true
        if (role == OwnerRole.UI && channel != null) return false
        drainPending("profiles document owner changed to service")
        channel = MethodChannel(messenger, "io.flrone/profiles_doc")
        role = OwnerRole.SERVICE
        DartProfileStore.invalidate()
        return true
    }

    /**
     * Elects the UI engine as the **primary** owner (single-engine phase 2).
     *
     * The UI engine hosts the document writer itself (`flutter/lib/ui_engine.dart`
     * installs the real `io.flrone/profiles_doc` handler), so it wins the
     * election unconditionally: an existing service fallback is drained and
     * replaced, never kept alongside it. Closing the UI detaches only the UI
     * role; the ownership then falls back to NONE (fail closed) until either a
     * service engine attaches or the UI returns.
     */
    @Synchronized
    fun attachUi(): Boolean {
        if (role == OwnerRole.UI && channel != null) return true
        val messenger = uiMessenger ?: return false
        drainPending("profiles document owner changed to ui")
        channel = MethodChannel(messenger, "io.flrone/profiles_doc")
        role = OwnerRole.UI
        DartProfileStore.invalidate()
        return true
    }

    /** Detaches only the named role; the other owner is left untouched. */
    @Synchronized
    fun detach(owner: OwnerRole) {
        if (role != owner) return
        channel = null
        role = OwnerRole.NONE
        drainPending("profiles_doc engine detached ($owner)")
    }

    /** Detaches whichever role currently owns (tests/legacy callers). */
    @Synchronized
    fun detach() {
        val current = role
        if (current == OwnerRole.NONE) return
        channel = null
        role = OwnerRole.NONE
        drainPending("profiles_doc engine detached ($current)")
    }

    /**
     * The bounded owner-election window a structural write waits through before
     * it is declared unwritable: a boot/prewarm write racing the service
     * engine's attach resolves here instead of failing. Short by design — a
     * genuinely absent engine is reported, not parked. Mutable so a JVM test
     * need not sleep.
     */
    @Volatile
    internal var ownerElectionTimeoutMs: Long = 2_000L

    /** True while a Dart engine is attached to receive writes. */
    fun attached(): Boolean = channel != null || testTransport != null

    fun currentRole(): OwnerRole = role

    /**
     * Resolves the writable channel. The owner election is explicit now: the
     * UI engine is the primary owner (its bridge attaches it at startup), the
     * dormant service engine is the fallback. [ensureOwner] never elects
     * anything implicitly — an unattached election stays unattached (fail
     * closed) rather than silently picking a side.
     */
    private fun ensureOwner(): MethodChannel? {
        channel?.let { return it }
        if (testTransport != null) return null
        return null
    }

    /**
     * Bounded wait for an owner. The service engine's Dart handler is installed
     * a moment after the Kotlin attach, and a prewarm/boot write can race it;
     * the window is short so a genuinely absent engine is reported, not parked.
     */
    suspend fun ensureOwner(timeoutMs: Long = 2_000): Boolean {
        val deadline = System.currentTimeMillis() + timeoutMs
        while (true) {
            if (ensureOwner() != null || testTransport != null) return true
            if (System.currentTimeMillis() >= deadline) return false
            delay(25)
        }
    }

    private fun drainPending(reason: String) {
        val stuck = synchronized(pending) { pending.toList().also { pending.clear() } }
        for (fail in stuck) {
            fail(IllegalStateException(reason))
        }
    }

    /**
     * In-process transport for JVM tests: it stands in for the owning engine's
     * `profiles_doc` handler — `(method, args) -> reply` — so the row mapping,
     * the id allocation and the error paths run without a Flutter engine (and
     * without Room). Production leaves this null and uses the channel.
     */
    @Volatile
    internal var testTransport: (suspend (String, Any?) -> Any?)? = null

    /**
     * Whether a write has somewhere to land right now (the live channel or the
     * test transport). Used as a fast pre-check by the typed writes so a
     * no-owner failure reports the typed error before any document read.
     */
    private fun writableNow(): Boolean = channel != null || testTransport != null

    /**
     * The pre-check for a typed write: when nothing is writable, run the same
     * bounded election wait [callOwner] would and then report the typed error.
     * True means proceed (something writable exists — the election window only
     * matters for the channel path, which [callOwner] guards again anyway).
     */
    private suspend fun writableAfterElection(): Boolean {
        if (writableNow()) return true
        ensureOwner(ownerElectionTimeoutMs)
        return writableNow()
    }

    private fun noOwner(method: String) =
        ProfilesDocumentOwnerUnavailable("profiles document owner is unavailable: $method")

    // ---------------------------------------------------------------------------- row mapping

    /** A ProxyEntity as the Room-column-keyed map the Dart document stores. */
    fun profileRow(p: ProxyEntity): Map<String, Any?> = mapOf(
        "id" to p.id,
        "type" to p.type,
        "name" to p.name,
        "gid" to p.groupId,
        "user_order" to p.userOrder,
        "latency" to p.latency,
        "latency_at" to p.latencyAt,
        "dl_speed" to p.dlSpeed,
        "ul_speed" to p.ulSpeed,
        "test_country" to p.testCountry,
        "ip_out" to p.ipOut,
        "outbound_json" to p.outboundJson,
        "traffic_dl" to p.rx,
        "traffic_up" to p.tx,
        "test_error" to p.testError,
    )

    /** A ProxyGroup as the Room-column-keyed map the Dart document stores. */
    fun groupRow(g: ProxyGroup): Map<String, Any?> = buildMap {
        put("id", g.id)
        put("archive", g.archive)
        put("skip_auto_update", g.skipAutoUpdate)
        put("name", g.name)
        put("url", g.url)
        put("info", g.info)
        put("sub_last_update", g.subLastUpdate)
        put("front_proxy_id", g.frontProxyId)
        put("landing_proxy_id", g.landingProxyId)
        put("column_width_json", g.columnWidthJson)
        put("scroll_last_profile", g.scrollLastProfile)
        put("auto_clear_unavailable", g.autoClearUnavailable)
        put("test_sort_by", g.testSortBy)
        put("traffic_sort_by", g.trafficSortBy)
        put("test_items_to_show", g.testItemsToShow)
        put("type_sort_by", g.typeSortBy)
        put("sub_options_json", g.subOptions.toJsonString())
        put("sub_metadata_json", g.subMetadata.toJsonString())
        put("sort_method", g.sortMethod)
        put("sort_descending", g.sortDescending)
        put("display_order", g.displayOrder)
        put("route_id", g.routeId)
        put("import_sub_route", g.importSubRoute)
        // Document-only extension key (the single-node container). Omitted when
        // unset, so a normal group's row stays exactly the Room columns.
        if (g.single) put("single", true)
    }

    // ---------------------------------------------------------------------------- low level

    /**
     * One document op on the owner. [structural] marks writes whose loss is
     * data loss (a UI relay op, a backup replace-all): with no owner they throw
     * instead of answering null, so the caller cannot mistake success for a
     * no-op. Kotlin's legacy row writes stay inert when no engine is attached
     * (bridge mode), preserving their in-memory-entity behaviour.
     *
     * Fail closed with the bounded owner-election window intact: before an
     * owner is declared unavailable, [ensureOwner] polls for
     * [ownerElectionTimeoutMs] — a prewarm/boot write racing the service
     * engine's attach resolves there instead of failing. Only a genuinely
     * absent owner surfaces [ProfilesDocumentOwnerUnavailable] when
     * [structural] (all document mutations and the relay are structural).
     *
     * @param ownerElectionTimeoutMs the bounded wait before "unavailable".
     */
    suspend fun callOwner(method: String, args: Map<String, Any?>, structural: Boolean = false): Any? {
        val transport = testTransport
        if (transport != null) {
            @Suppress("UNCHECKED_CAST")
            return transport(method, args)
        }
        var ch = ensureOwner()
        if (ch == null) {
            // The owner-election window: a boot write can race the service
            // engine's attach; poll briefly so a short startup race resolves.
            ensureOwner(ownerElectionTimeoutMs)
            testTransport?.let { late ->
                @Suppress("UNCHECKED_CAST")
                return late(method, args)
            }
            ch = ensureOwner()
        }
        if (ch == null) {
            if (structural) {
                throw ProfilesDocumentOwnerUnavailable(
                    "profiles document owner is unavailable: $method",
                )
            }
            return null
        }
        // The reply shape differs per op: applyDocument returns the small id
        // ack map, configurationWrite a group map, the clear/reorder ops a
        // Boolean. Do not assume Map here or a Boolean reply throws a
        // ClassCastException on the generic cast.
        var attempt = 0
        while (true) {
            try {
                val result = kotlinx.coroutines.withTimeout(60_000) {
                    call<Any?>(ch, method, args)
                }
                DartProfileStore.invalidate()
                return result
            } catch (error: IllegalStateException) {
                // A freshly created service engine has a channel before its
                // root isolate has installed the profiles_doc handler. That is
                // a known short startup race, not a failed write: retry before
                // surfacing it. Any handler-installed error that persists is
                // still reported.
                val transient = error.message?.contains("handler is not installed") == true
                if (!transient || ++attempt >= 5) throw error
                kotlinx.coroutines.delay(100)
            }
        }
    }

    /**
     * The UI engine's relay: one opaque document op, forwarded byte-for-byte to
     * the owner. No Kotlin parsing: the owner's [io.flrone.flutter.service_entry]
     * handler dispatches `method` to the Dart `ProfileDocumentService`.
     *
     * The owner's reply (a Map, Boolean or null) is returned unchanged: the Dart
     * relay consumes it (`configurationNodeList` keeps its `{groupId, groupName,
     * nodes}` shape). Returning Unit here would also break StandardMethodCodec.
     */
    suspend fun relay(method: String, args: Map<String, Any?>): Any? =
        callOwner(method, args, structural = true)

    /**
     * The one and only Kotlin row-write request. A single document edit may
     * combine a replace, deletes, row upserts, per-column patches and a reorder;
     * Dart runs them in order against its one in-memory copy and persists
     * atomically. Returns the ack Dart wrote back.
     *
     * Fail closed: with no writable owner — after the bounded owner-election
     * wait in [callOwner] — the mutation throws
     * [ProfilesDocumentOwnerUnavailable] instead of answering null, so a typed
     * write can never silently vanish (the caller's entity would stay in
     * memory only while the document looks unchanged).
     */
    suspend fun applyDocument(
        profiles: List<Map<String, Any?>> = emptyList(),
        groups: List<Map<String, Any?>> = emptyList(),
        replaceAll: Boolean = false,
        nextProfileId: Long? = null,
        nextGroupId: Long? = null,
        deleteProfileIds: Collection<Long> = emptyList(),
        deleteGroupIds: Collection<Long> = emptyList(),
        profilePatches: Map<Long, Map<String, Any?>> = emptyMap(),
        groupPatches: Map<Long, Map<String, Any?>> = emptyMap(),
        allocateIds: Boolean = false,
        reorderGroupId: Long? = null,
        reorderProfileIds: Collection<Long>? = null,
        reorderGroups: Boolean = false,
        trafficDeltas: Map<Long, Pair<Long, Long>> = emptyMap(),
    ): WriteResult {
        // Plain Map/List, not JSONObject: MethodChannel uses StandardMethodCodec,
        // which only accepts the codec's own primitives/maps/lists. Nulls are
        // legal map values here and mean "clear this Room column" on the Dart
        // side (Dart's normalizePlatformValue keeps them).
        val args = HashMap<String, Any?>().apply {
            put("replaceAll", replaceAll)
            put("profiles", profiles)
            put("groups", groups)
            put("deleteProfileIds", deleteProfileIds.toList())
            put("deleteGroupIds", deleteGroupIds.toList())
            put("allocateIds", allocateIds)
            if (profilePatches.isNotEmpty()) {
                put("profilePatches", profilePatches.mapKeys { (id, _) -> id.toString() })
            }
            if (groupPatches.isNotEmpty()) {
                put("groupPatches", groupPatches.mapKeys { (id, _) -> id.toString() })
            }
            if (reorderGroupId != null && reorderProfileIds != null) {
                put("reorderGroupId", reorderGroupId)
                put("reorderProfileIds", reorderProfileIds.toList())
            }
            if (reorderGroups) put("reorderGroups", true)
            if (trafficDeltas.isNotEmpty()) {
                put("trafficDeltas", trafficDeltas.mapValues { (_, delta) ->
                    listOf(delta.first, delta.second)
                })
            }
            if (nextProfileId != null) put("nextProfileId", nextProfileId)
            if (nextGroupId != null) put("nextGroupId", nextGroupId)
        }
        // Every row mutation is data-bearing: a lost write must throw, never
        // answer null (the structural contract of [callOwner]). Dart's
        // applyDocument always acks the id map, so a non-Map reply is a broken
        // owner, not a success.
        val raw = callOwner(APPLY, args, structural = true) as? Map<*, *>
            ?: throw ProfilesDocumentOwnerUnavailable(
                "profiles document write returned no ack: $APPLY",
            )
        return WriteResult(
            nextProfileId = (raw["nextProfileId"] as? Number)?.toLong() ?: 0L,
            nextGroupId = (raw["nextGroupId"] as? Number)?.toLong() ?: 0L,
            profileIds = idMap(raw["profileIds"]),
            groupIds = idMap(raw["groupIds"]),
        )
    }

    // ---------------------------------------------------------------------------- typed writes

    /** Inserts [profiles] as new rows in [gid], assigning dense user_order
     * positions after the current members. Because Dart owns the id counter the
     * rows are sent with a temporary negative id and the real id is written back
     * into the entities from the ack. Throws [ProfilesDocumentOwnerUnavailable]
     * when no owner can be elected (the ids are restored first, so the caller's
     * entities stay untouched). */
    suspend fun addProfiles(profiles: List<ProxyEntity>, gid: Long): List<ProxyEntity> {
        if (profiles.isEmpty()) return profiles
        // Fail closed before the store read: with no owner the member lookup
        // would surface the reader's ProfilesDocumentUnavailable and mask the
        // real cause (no writer). The bounded election window below still
        // applies to the write itself.
        if (!writableAfterElection()) throw noOwner("addProfiles")
        // A fresh install has no document yet, and this is the write that seeds
        // it: an absent document has no members, so the lookup must answer empty
        // instead of throwing the reader's ProfilesDocumentUnavailable and
        // masking the create. A corrupt document still throws.
        val existing = if (DartProfileStore.documentExists()) {
            DartProfileStore.memberIds(gid)
        } else {
            emptyList()
        }
        // Captured BEFORE the ids are rewritten to temporary negatives — the
        // old order captured after the rewrite, so the failure path "restored"
        // -1/-2 and leaked them into the caller's entities.
        val originalIds = profiles.map { it.id }
        var temp = -1L
        val rows = ArrayList<Map<String, Any?>>(profiles.size)
        profiles.forEachIndexed { index, p ->
            p.id = temp--
            p.groupId = gid
            p.userOrder = (existing.size + index).toLong()
            rows.add(profileRow(p))
        }
        val ack = try {
            applyDocument(profiles = rows, allocateIds = true)
        } catch (cancelled: CancellationException) {
            // `callOwner` bounds the crossing with withTimeout(60s), and a timeout
            // throws TimeoutCancellationException — a CancellationException. This
            // used to restore the ids and RETURN NORMALLY, so a timed-out write
            // looked like a success: the caller went on with the temporary
            // negative ids (a group id of -1, a profile id of 0) while Dart may
            // still have committed the rows, and a retry appended them twice.
            // Only a genuine caller cancellation may return quietly; a timeout
            // must fail loudly like any other lost write.
            profiles.forEachIndexed { i, p -> p.id = originalIds[i] }
            if (cancelled is kotlinx.coroutines.TimeoutCancellationException) {
                throw ProfilesDocumentOwnerUnavailable(
                    "profiles document write timed out; it may still land, so a retry can duplicate it",
                )
            }
            return profiles
        } catch (failure: Throwable) {
            profiles.forEachIndexed { i, p -> p.id = originalIds[i] }
            throw failure
        }
        if (ack == null) {
            // Unreachable while applyDocument fails closed; kept as a guard so a
            // future ack-less path cannot hand out temporary negative ids.
            profiles.forEachIndexed { i, p -> p.id = originalIds[i] }
            throw ProfilesDocumentOwnerUnavailable("profiles document write returned no ack")
        }
        val ids = ack.profileIds
        for (p in profiles) {
            ids[p.id]?.let { p.id = it }
        }
        return profiles
    }

    /** Inserts groups with a temporary negative id (Dart assigns the real one).
     * Throws [ProfilesDocumentOwnerUnavailable] when no owner can be elected
     * (the ids are restored first). */
    suspend fun addGroups(groups: List<ProxyGroup>): List<ProxyGroup> {
        if (groups.isEmpty()) return groups
        val originalIds = groups.map { it.id }
        var temp = -1L
        val rows = ArrayList<Map<String, Any?>>(groups.size)
        for (g in groups) {
            g.id = temp--
            rows.add(groupRow(g))
        }
        val ack = try {
            applyDocument(groups = rows, allocateIds = true)
        } catch (cancelled: CancellationException) {
            // Same timeout hazard as addProfiles: a timed-out write used to
            // return normally, so the caller went on with the temporary negative
            // id. `defaultGroup()` passes it to addProfiles as a group id.
            groups.forEachIndexed { i, g -> g.id = originalIds[i] }
            if (cancelled is kotlinx.coroutines.TimeoutCancellationException) {
                throw ProfilesDocumentOwnerUnavailable(
                    "profiles document write timed out; it may still land, so a retry can duplicate it",
                )
            }
            return groups
        } catch (failure: Throwable) {
            groups.forEachIndexed { i, g -> g.id = originalIds[i] }
            throw failure
        }
        if (ack == null) {
            groups.forEachIndexed { i, g -> g.id = originalIds[i] }
            throw ProfilesDocumentOwnerUnavailable("profiles document write returned no ack")
        }
        val ids = ack.groupIds
        for (g in groups) {
            ids[g.id]?.let { g.id = it }
        }
        return groups
    }

    suspend fun updateProfiles(profiles: Collection<ProxyEntity>) {
        if (profiles.isEmpty()) return
        applyDocument(profiles = profiles.map(::profileRow))
    }

    suspend fun updateGroups(groups: Collection<ProxyGroup>) {
        if (groups.isEmpty()) return
        applyDocument(groups = groups.map(::groupRow))
    }

    suspend fun patchProfiles(patches: Map<Long, Map<String, Any?>>) {
        if (patches.isEmpty()) return
        applyDocument(profilePatches = patches)
    }

    suspend fun patchGroups(patches: Map<Long, Map<String, Any?>>) {
        if (patches.isEmpty()) return
        applyDocument(groupPatches = patches)
    }

    suspend fun addTraffic(deltas: Map<Long, Pair<Long, Long>>) {
        if (deltas.isEmpty()) return
        applyDocument(trafficDeltas = deltas)
    }

    suspend fun deleteProfiles(ids: Collection<Long>) {
        if (ids.isEmpty()) return
        applyDocument(deleteProfileIds = ids)
    }

    suspend fun deleteGroups(ids: Collection<Long>) {
        if (ids.isEmpty()) return
        applyDocument(deleteGroupIds = ids)
    }

    suspend fun reorderGroup(gid: Long, ids: List<Long>) {
        applyDocument(reorderGroupId = gid, reorderProfileIds = ids)
    }

    /** Full replacement (used by a Kotlin-side restore that rewrites both tables). */
    suspend fun replaceAll(
        profiles: List<ProxyEntity>,
        groups: List<ProxyGroup>,
        nextProfileId: Long,
        nextGroupId: Long,
    ) {
        applyDocument(
            profiles = profiles.map(::profileRow),
            groups = groups.map(::groupRow),
            replaceAll = true,
            nextProfileId = nextProfileId,
            nextGroupId = nextGroupId,
        )
    }

    // ---------------------------------------------------------------------------- channel plumbing

    /**
     * `MethodChannel.invokeMethod` is `@UiThread`: FlutterJNI.dispatchPlatformMessage
     * asserts the main looper. The profile writers run on IO workers, so [call]
     * marshals onto the main thread (a post, never a blocking wait) while the
     * caller keeps suspending on its own dispatcher. Injectable for JVM tests.
     */
    @Volatile
    internal var isMainThread: () -> Boolean = {
        runCatching { Looper.myLooper() == Looper.getMainLooper() }.getOrDefault(true)
    }

    /** Posts [runnable] to the main looper; false when there is no main looper (JVM tests). */
    @Volatile
    internal var postToMain: (Runnable) -> Boolean = { runnable ->
        runCatching { Handler(Looper.getMainLooper()).post(runnable) }.getOrDefault(false)
    }

    /** Dart serialises the id maps with string keys; decode either representation. */
    private fun idMap(value: Any?): Map<Long, Long> {
        if (value !is Map<*, *>) return emptyMap()
        val out = HashMap<Long, Long>()
        value.forEach { (key, v) ->
            val client = (key as? Number)?.toLong() ?: key.toString().toLongOrNull() ?: return@forEach
            val real = (v as? Number)?.toLong() ?: return@forEach
            out[client] = real
        }
        return out
    }

    private suspend fun <T> call(ch: MethodChannel, method: String, args: Any?): T? =
        suspendCancellableCoroutine { cont ->
            val id = nextEnvelopeId()
            // The envelope is what the owning engine's root isolate forwards to
            // its worker; it carries the call `id` for diagnostics (Dart reads
            // only `method`/`args` today and answers through the channel
            // callback). A single gate settles the continuation: detach, late
            // reply, cancel and invoke failure all claim it first.
            val envelope = mapOf<String, Any?>("id" to id, "method" to method, "args" to args)
            val gate = ReplyGate()
            val failHolder = arrayOfNulls<(Throwable) -> Unit>(1)
            val fail: (Throwable) -> Unit = { error ->
                if (gate.claim()) {
                    pending.remove(failHolder[0])
                    cont.resumeWithException(error)
                }
            }
            failHolder[0] = fail
            pending.add(fail)
            fun settle() {
                if (gate.claim()) pending.remove(fail)
            }
            cont.invokeOnCancellation { settle() }
            dispatchToMain(isMainThread(), postToMain) {
                if (!cont.isActive) {
                    settle()
                    return@dispatchToMain
                }
                // The owner may have been replaced between the channel read and
                // the main-thread post. Calling an old messenger would throw on
                // a destroyed engine and the caller would wait forever.
                if (channel !== ch) {
                    fail(IllegalStateException("profiles_doc owner changed"))
                    return@dispatchToMain
                }
                runCatching {
                    ch.invokeMethod(DOCUMENT, envelope, object : MethodChannel.Result {
                        override fun success(result: Any?) {
                            if (!gate.claim()) return
                            pending.remove(fail)
                            @Suppress("UNCHECKED_CAST")
                            cont.resume(result as T?)
                        }

                        override fun error(code: String, message: String?, details: Any?) {
                            if (!gate.claim()) return
                            pending.remove(fail)
                            cont.resumeWithException(
                                IllegalStateException("profiles_doc.$method: $code ${message.orEmpty()}")
                            )
                        }

                        override fun notImplemented() {
                            if (!gate.claim()) return
                            pending.remove(fail)
                            // Attached messenger without a Dart handler is not a
                            // successful no-op: this is exactly the boot race /
                            // wrong-engine fallback that would otherwise lose a
                            // structural write silently.
                            cont.resumeWithException(
                                IllegalStateException("profiles_doc handler is not installed")
                            )
                        }
                    })
                }.onFailure { failure ->
                    if (gate.claim()) {
                        pending.remove(fail)
                        cont.resumeWithException(failure)
                    }
                }
            }
        }
}

/**
 * Thrown when a document mutation has no writable owner — the caller must
 * surface a clear error rather than treat the mutation as a successful no-op
 * (a lost typed write is silent data loss: the entity stays in memory only).
 */
class ProfilesDocumentOwnerUnavailable(message: String) : IllegalStateException(message)

/** A one-shot settlement flag for a channel reply. [claim] is true exactly once. */
internal class ReplyGate {
    private val settled = java.util.concurrent.atomic.AtomicBoolean(false)

    fun claim(): Boolean = settled.compareAndSet(false, true)
}

/**
 * Runs [block] on the main thread: inline when already there, otherwise through
 * [post]; a [post] that cannot reach a main looper runs the block in place.
 * Top-level so a plain JVM test can drive every branch without loading
 * [DartProfileWriter] (whose default hooks mention `Looper`/`Handler`).
 */
internal inline fun dispatchToMain(
    isMain: Boolean,
    post: (Runnable) -> Boolean,
    crossinline block: () -> Unit,
) {
    if (isMain) {
        block()
    } else if (!post(Runnable { block() })) {
        block()
    }
}
