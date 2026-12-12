package io.flrone.bridge

import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsRegistry
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.Authenticator
import okhttp3.Call
import okhttp3.Credentials
import okhttp3.Dns
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.Route
import org.json.JSONObject
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Proxy
import java.net.UnknownHostException
import java.util.Locale
import java.util.concurrent.Callable
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit
import java.util.concurrent.TimeoutException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * The timeouts each stage of one egress probe may use.
 *
 * `internal` so the JVM test pins the trade: the whole probe cannot outlive 8 s,
 * the cleartext source is held back for [primaryMs] while HTTPS sources answer
 * (KB-01), and the location overlay has its own window. [identityGraceMs] is a
 * legacy arithmetic constant — the race is first-success and no path consumes it.
 */
internal data class ProbeBudget(
    val primaryMs: Long,
    val totalMs: Long,
    val locationMs: Long,
    val identityGraceMs: Long,
) {
    /** Time left in the whole probe after [elapsedMs], never negative. */
    fun remainingAfter(elapsedMs: Long): Long = (totalMs - elapsedMs).coerceAtLeast(0L)

    /** The location overlay may use what is left of its own window or of the probe. */
    fun locationAfter(elapsedMs: Long): Long = minOf(locationMs, remainingAfter(elapsedMs))

    /** The identity grace is likewise bounded by the whole probe. */
    fun identityAfter(elapsedMs: Long): Long = minOf(identityGraceMs, remainingAfter(elapsedMs))
}

/**
 * Waits for the race's first answer, and gives up **as soon as every source has finished
 * without one**.
 *
 * The plain `withTimeoutOrNull(window) { answers.receive() }` this replaces had no way to
 * learn that the race was already lost: when every source failed fast (a blocked cleartext
 * source, a rate-limited fallback, a refused TLS handshake) the channel stayed empty and the
 * card sat on its skeleton for the whole [FlroneEgress.PROBE_BUDGET_MS] before painting the
 * failure — the "IP always takes 8 seconds" the card showed on routes where no source
 * answers. Closing the channel once all source jobs are done makes `receiveCatching` return
 * at once; the recorded failure reason still reaches the card.
 *
 * [jobs] are the race's source jobs (owned by the caller's scope); [windowMs] is the
 * remaining probe budget. A value already buffered before the close is still delivered — a
 * source that answered just before the last failure wins, as the race promises.
 */
internal suspend fun <T> awaitFirstAnswer(
    answers: Channel<T>,
    jobs: List<Job>,
    windowMs: Long,
): T? = coroutineScope {
    val closer = launch {
        jobs.forEach { it.join() }
        answers.close()
    }
    try {
        withTimeoutOrNull(windowMs) { answers.receiveCatching().getOrNull() }
    } finally {
        closer.cancel()
    }
}

/**
 * The cleartext source's hold (KB-01): wait up to [windowMs], but return as soon as
 * [released] completes — the race releases it once every HTTPS source has finished
 * **without an answer**, because there is then nothing left to protect by keeping the
 * exit identity off the cleartext wire. An HTTPS *answer* is not a release: the race
 * cancels the held leg instead, and [raceFirstAnswer] re-checks the answer flag before
 * asking. Split out so the JVM test pins both halves: the hold stands while HTTPS is in
 * flight, and it ends early when HTTPS is exhausted.
 */
internal suspend fun holdCleartext(released: CompletableDeferred<Unit>, windowMs: Long) {
    withTimeoutOrNull(windowMs) { released.await() }
}

/** Whether the cleartext source is held back: always, except when the operator asked for it by name. */
internal fun holdsCleartext(provider: String): Boolean = provider != "ip-api"

/**
 * One leg of the egress race: the URL that names it and how one request is performed.
 * Split out from [FlroneEgress.race] so the JVM test drives the real race with fake legs
 * — no OkHttp, no DataStore and no network.
 */
internal class EgressRaceSource<T : Any>(val url: String, val fetch: suspend () -> T?) {
    /** ip-api is the only plaintext source; everything else is expected to be HTTPS (KB-01). */
    val isCleartext: Boolean get() = url.startsWith("http://")
}

/**
 * Runs the race: every source at once, the first answer wins.
 *
 * HTTPS legs are launched first, and a cleartext leg is held back (KB-01) until either
 * every HTTPS leg has finished **without an answer** or [holdMs] has passed. The hold is
 * never released by an HTTPS answer: the wait for the first answer ends on that answer and
 * the remaining legs are cancelled before they can ask, and the held leg re-checks the
 * answer flag immediately before its request so a window that expires while an HTTPS answer
 * is in flight cannot put the exit identity on the plaintext wire after HTTPS has answered.
 * [windowMs] caps the wait for the first answer; a race where every source failed ends at
 * once instead of waiting out [windowMs] ([awaitFirstAnswer]).
 */
internal suspend fun <T : Any> raceFirstAnswer(
    sources: List<EgressRaceSource<T>>,
    windowMs: Long,
    holdMs: Long,
    deferCleartext: Boolean,
): T? = coroutineScope {
    val answers = Channel<T>(Channel.UNLIMITED)
    val answered = AtomicBoolean(false)
    val httpsSources = sources.filterNot { it.isCleartext }
    val cleartextSources = sources.filter { it.isCleartext }
    val held = deferCleartext && httpsSources.isNotEmpty()
    val jobs = mutableListOf<Job>()
    val httpsJobs = httpsSources.map { source ->
        launch {
            source.fetch()?.let { answer ->
                answered.set(true)
                answers.send(answer)
            }
        }
    }
    jobs += httpsJobs
    val cleartextReleased = CompletableDeferred<Unit>()
    if (held) {
        launch {
            httpsJobs.forEach { it.join() }
            // Only exhaustion frees the plaintext leg. When an HTTPS leg answered there is
            // nothing left to fall back to, so the hold is not completed and the leg dies
            // with the rest once [awaitFirstAnswer] returns.
            if (!answered.get()) cleartextReleased.complete(Unit)
        }
    }
    cleartextSources.forEach { source ->
        jobs += launch {
            if (held) holdCleartext(cleartextReleased, holdMs)
            if (!answered.get()) {
                source.fetch()?.let { answer ->
                    answered.set(true)
                    answers.send(answer)
                }
            }
        }
    }
    try {
        awaitFirstAnswer(answers, jobs, windowMs)
    } finally {
        // A leg that has not asked yet (a held cleartext one, or any sibling that lost the
        // race) must never ask: cancel them all before the caller reports the answer.
        jobs.forEach { it.cancel() }
    }
}

/** Whether an answer carries operator/AS fields; the freeipapi fallback is location only. */
internal fun FlroneEgress.Info.hasIdentityFields(): Boolean =
    !isp.isNullOrBlank() || !organization.isNullOrBlank() || !asn.isNullOrBlank()

/**
 * The outbound identity the status card shows.
 *
 * A libbox client asks its core for the routed egress; Throne exposes the same thing as the local mixed inbound, so the probe
 * sends an HTTP request through `mixedPort` and reads what the far end sees. With the service stopped nothing answers
 * that port, so the same request goes out over the phone's own connection instead and reports the direct address.
 * A connected session whose mixed inbound is not reachable (disabled in VPN mode, no port) has no routed route at all:
 * the probe then fails rather than sending the request over the device network, because that answer would be the
 * phone's own address dressed up as the tunnel's exit. Several public endpoints are asked at once because any of them
 * can rate-limit a shared exit or be blocked.
 */
object FlroneEgress {

    data class Info(
        val ip: String? = null,
        // country is the ISO code (US), countryName the human name (United States); the former is all the
        // card needs for its flag, the latter what a richer card shows beside the city and carrier.
        val country: String? = null,
        val countryName: String? = null,
        val region: String? = null,
        val city: String? = null,
        val isp: String? = null,
        val organization: String? = null,
        val asn: String? = null,
        val type: String? = null,
        // The endpoint that answered, so the details screen names the source it actually used
        // rather than the one that was preferred.
        val source: String? = null,
    ) {
        val isEmpty: Boolean get() = ip.isNullOrBlank()

        /**
         * Replaces the location fields with the edge-location answer, keeping this answer's identity
         * (ISP/organization/ASN). The location source wins whenever it has a value; when the two countries
         * disagree the identity city/region are dropped instead of being paired with the new flag, because
         * they came from the ASN holder's registration and would name a place in the old country. When the
         * countries agree, identity still fills whatever the location answer omitted.
         */
        internal fun withLocationFrom(location: Info?): Info {
            if (location == null) return this
            val locationCountry = location.country?.trim()?.takeIf { it.isNotEmpty() } ?: return this
            val countryMoved = country != null && !locationCountry.equals(country, ignoreCase = true)
            fun keepOrDrop(identity: String?): String? =
                identity?.trim()?.takeIf { it.isNotEmpty() && !countryMoved }
            return copy(
                country = locationCountry,
                countryName = location.countryName?.trim()?.takeIf { it.isNotEmpty() }
                    ?: keepOrDrop(countryName),
                region = location.region?.trim()?.takeIf { it.isNotEmpty() } ?: keepOrDrop(region),
                city = location.city?.trim()?.takeIf { it.isNotEmpty() } ?: keepOrDrop(city),
                type = type ?: location.type,
            )
        }
    }

    private fun ipApiEndpoint(): Pair<String, (JSONObject) -> Info> {
        val zh = Locale.getDefault().language.equals("zh", ignoreCase = true)
        // Ask only for the fields the card parses: the default answer carries coordinates,
        // timezone, currency and more, which costs parse time and bytes on every probe.
        val fields = "status,country,countryCode,regionName,city,isp,org,as,query"
        val base = if (zh) "http://ip-api.com/json/?lang=zh-CN" else "http://ip-api.com/json"
        val separator = if (zh) "&" else "?"
        return "$base${separator}fields=$fields" to ::parseIpApi
    }

    // Location sources only. ip-api reports the address's edge location while ipwho,
    // ipinfo and ipapi.co answer the organization's registered country for non-native
    // (anycast / leased) blocks — Cloudflare 104.28.0.1 is CA/Toronto on ip-api and
    // freeipapi but US/San Francisco on ipwho. Those organization-heavy providers stay
    // selectable through the Lookup provider setting, never as automatic fallbacks, and
    // `race` overlays ip-api's edge location on their answer so the flag cannot follow the
    // ASN holder's country.
    private val defaultEndpoints: List<Pair<String, (JSONObject) -> Info>>
        get() = listOf(
            ipApiEndpoint(),
            FREEIPAPI_URL to ::parseFreeIpApi,
            IP_SB_URL to ::parseIpSb,
        )

    /**
     * The source the speed-test screen's "Lookup provider" picks, moved to the front of the race.
     *
     * That setting was written to `exit_lookup_provider` and read by nothing, so changing it did
     * nothing at all. A provider this build has no parser for — ip2location needs a key, cloudflare
     * answers plain text — falls back to the default order rather than to nothing.
     *
     * `internal` (rather than private) so `FlroneEgressParseTest` can pin the ordering.
     */
    internal fun endpointsFor(provider: String): List<Pair<String, (JSONObject) -> Info>> {
        val endpoints = defaultEndpoints
        val chosen: Pair<String, (JSONObject) -> Info> = when (provider) {
            "ip-api" -> ipApiEndpoint()
            "ipwho" -> "https://ipwho.is/" to ::parseIpWhoIs
            "ipinfo" -> "https://ipinfo.io/json" to ::parseIpInfo
            "ipapi-co" -> "https://ipapi.co/json/" to ::parseIpApiCo
            "freeipapi" -> FREEIPAPI_URL to ::parseFreeIpApi
            else -> return endpoints
        }
        return listOf(chosen) + endpoints.filter { it.first != chosen.first }
    }

    /**
     * The whole probe must answer within this budget, however many sources are slow. The race is
     * first-success, so a healthy link still answers in a few hundred milliseconds and only a slow
     * or half-open route waits this long; the budget was raised from 4 s to 8 s because a reachable
     * but high-latency node (TLS + proxy CONNECT + a rate-limited free source) could otherwise
     * exhaust the old window and be painted "Check failed" even though it connects. This ceiling
     * only lengthens the worst case, never the fast path.
     */
    internal const val PROBE_BUDGET_MS = 8_000L

    /**
     * How long the cleartext source is held back while the HTTPS sources answer.
     *
     * This is a privacy window, not a speed knob (KB-01): the exit's IP/ISP/location must not
     * leave the device in plain text while an HTTPS source can still answer. It stays at the
     * reviewed 700 ms — the pre.59 cut to 300 ms let the cleartext request fire before any
     * HTTPS answer on exactly the slow/rate-limited routes this guard exists for. The speed
     * concern it was cut for is handled instead by releasing the hold early once every HTTPS
     * source has failed (see [race]): nothing is left to protect then, and the card does not
     * wait out the window for a race that is already lost.
     */
    internal const val PRIMARY_BUDGET_MS = 700L

    /**
     * How long the location overlay may hold the answer after the identity source has replied. It runs in
     * parallel from the start, so in the common case it is already done; a miss falls back to the provider's
     * own location fields. Unchanged: the overlay is what keeps country/region correct for ASN-heavy
     * providers.
     */
    internal const val LOCATION_BUDGET_MS = 1_200L

    /**
     * Legacy grace constant, kept for the budget's arithmetic contract only. The race is
     * first-success since 31c09831: no code path waits for a richer answer after a
     * location-only one lands, so this value has no runtime effect. Restored to the reviewed
     * 500 ms (primary + grace = the old 1.2 s window) rather than the pre.59 900 ms, which
     * claimed a precision guarantee the race does not implement.
     */
    internal const val IDENTITY_GRACE_MS = 500L

    internal val probeBudget = ProbeBudget(
        primaryMs = PRIMARY_BUDGET_MS,
        totalMs = PROBE_BUDGET_MS,
        locationMs = LOCATION_BUDGET_MS,
        identityGraceMs = IDENTITY_GRACE_MS,
    )

    /**
     * freeipapi moved its free API to `free.freeipapi.com/api/v1/json` (same JSON field names,
     * verified live). The old host answers a 307 to it after several seconds — the follow-up
     * request then has to fit in what is left of [PROBE_BUDGET_MS], so the old URL was a
     * fallback that could not answer in time on a slow route.
     */
    private const val FREEIPAPI_URL = "https://free.freeipapi.com/api/v1/json"

    /** HTTPS JSON fallback for networks where ip-api's cleartext endpoint is blocked. */
    internal const val IP_SB_URL = "https://api.ip.sb/geoip"

    /**
     * Providers that answer the ASN holder's registered country for non-native or anycast blocks. Selecting
     * one for its ISP/ASN detail must not move the flag, so their answer is overlaid with ip-api's edge
     * location (the same source `auto` already prefers).
     */
    private val organizationHeavyProviders = setOf("ipwho", "ipinfo", "ipapi-co")

    /**
     * Why a connected session could not be probed through the tunnel. The card shows it instead of an address, because
     * the only alternative answer available would be the phone's own egress wearing the tunnel's label.
     */
    internal const val NO_TUNNEL_ROUTE = "No route through the tunnel: the mixed inbound is not serving requests"

    /** Where the mixed inbound answers, with its credentials when inbound auth is on. */
    internal data class TunnelRoute(
        val port: Int,
        val host: String,
        val user: String = "",
        val password: String = "",
    ) {
        /** Distinguishes two routes that differ only in their credentials, so a changed password rebuilds the client. */
        val authKey: String get() = "$user:$password"
    }

    @Volatile
    private var cached: Info = Info()

    @Volatile
    private var cachedAt = 0L

    // The tunnel answer and the phone's own answer are different addresses; sharing one slot would show the exit
    // of a connection that is no longer in use right after a start or stop.
    @Volatile
    private var cachedDirect: Info = Info()

    @Volatile
    private var cachedDirectAt = 0L

    /**
     * An exit address rarely changes within a session; a route change forces a fresh probe, so a
     * long TTL only spares the card a needless round trip when it is reopened.
     */
    private const val TTL_MS = 300_000L

    // One network probe per route. The card asks on every state change and the
    // prewarm fires on three more; calls for the same route now join the answer
    // already in flight instead of cancelling it and paying the budget again.
    private val probeGate = EgressProbeGate()

    // Prewarm is a cache fill, not a card request: IO scope, bounded, silent.
    private val prewarmScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val prewarmer = EgressPrewarmer(prewarmScope, PROBE_BUDGET_MS) { direct ->
        probe(force = false, direct = direct)
    }

    /** Called on Connected, on a route-version move and on a foreground resume. */
    fun prewarm(direct: Boolean) = prewarmer.trigger(direct)

    /** Host shutdown: stop an outstanding cache fill. */
    fun cancelPrewarm() = prewarmer.cancel()

    // Clients are per route, not per probe: building one spawns a dispatcher and a
    // pool, and shutting it down immediately after throws both away.
    @Volatile
    private var tunnelClient: OkHttpClient? = null

    @Volatile
    private var tunnelClientPort = -1

    @Volatile
    private var tunnelClientHost = ""

    @Volatile
    private var tunnelClientAuth = ""

    @Volatile
    private var directClient: OkHttpClient? = null

    /**
     * Serializes the per-route client cache. The egress probe and its prewarm can
     * arrive on different threads, and two callers that both saw an empty cache
     * would each build a client and leak one; the lock keeps exactly one shared
     * client per route no matter which path asks first.
     */
    private val clientLock = Any()

    fun cached(direct: Boolean = false): Info = if (direct) cachedDirect else cached

    /**
     * The answer when a connected session has no route through the tunnel. The previous tunnel address is an exit
     * this connection cannot reach, so it is cleared rather than served again; an empty answer makes egressWire
     * surface [NO_TUNNEL_ROUTE] instead of a stale IP. `internal` so the route test can pin it without DataStore.
     */
    internal fun noTunnelRouteAnswer(direct: Boolean): Info {
        if (!direct) {
            cached = Info()
            cachedAt = 0L
        }
        return Info()
    }

    /** When [cached] was measured; 0 when there is none. A served-from-cache answer carries its real time, so the card's "last checked" stays honest. */
    fun cachedAt(direct: Boolean = false): Long = if (direct) cachedDirectAt else cachedAt

    /** A manual IP-card tap counts as a fresh check even when the address is unchanged. */
    fun touch(direct: Boolean = false) {
        if (direct) cachedDirectAt = System.currentTimeMillis() else cachedAt = System.currentTimeMillis()
    }

    /**
     * Probes the egress, through the mixed inbound unless [direct]. Returns the cached answer while it is fresh unless
     * [force]; a failure keeps the previous answer and reports the error through [onError].
     *
     * Every source is asked in parallel and the preferred one is waited for first, so the card answers as soon as the
     * rich source replies and still gets an answer when that source is blocked — the old sequential loop spent up to
     * 12 s per endpoint before giving up.
     *
     * A second request for the same route joins the probe already running; a tap with [force] upgrades that answer
     * instead of cancelling it and restarting a five-source race. A route flip is the only case that cancels, because
     * the answer in flight cannot describe the new exit.
     */
    suspend fun probe(force: Boolean = false, direct: Boolean = false, onError: (String) -> Unit = {}): Info {
        // A cache hit must not open a gate entry: a later forced tap has to run a
        // real check rather than join an answer that was already cached before it.
        if (!force && isFresh(direct)) return cached(direct)
        return probeGate.run(direct, force) { calls -> probeLocked(force, direct, onError, calls) }
    }

    /** Whether the cache may still answer without a network check. */
    internal fun isFresh(direct: Boolean): Boolean {
        val now = System.currentTimeMillis()
        return if (direct) {
            now - cachedDirectAt < TTL_MS && !cachedDirect.isEmpty
        } else {
            now - cachedAt < TTL_MS && !cached.isEmpty
        }
    }

    /** Cancels the calls of the probe currently in flight; the probe returns on its own. */
    fun cancelActive() = probeGate.cancelActive()

    /** The client a probe runs on, or null when the tunnel has no route to run it over. */
    private suspend fun probeLocked(
        force: Boolean,
        direct: Boolean,
        onError: (String) -> Unit,
        calls: EgressProbeGate.Calls,
    ): Info {
        if (!force && isFresh(direct)) return cached(direct)
        val http = clientFor(direct)
        if (http == null) {
            // Connected without a mixed inbound: nothing can carry the tunnel probe, and asking over the device
            // network would put the phone's own address on the card labelled as the tunnel's exit. A stale tunnel
            // answer from an earlier session is just as wrong — it names an exit the current connection cannot
            // reach — so drop it and report the error; egressWire turns the empty answer into the card's error.
            // A stop makes the next probe direct, which has a route by definition.
            onError(NO_TUNNEL_ROUTE)
            return noTunnelRouteAnswer(direct)
        }
        val failure = AtomicReference<String?>(null)
        val answer = race(http, failure, calls)
        if (answer != null && !answer.isEmpty) {
            // A route flip may have invalidated while the race ran: a late answer must not
            // repopulate the cache the invalidation just cleared.
            calls.publish {
                if (direct) {
                    cachedDirect = answer
                    cachedDirectAt = System.currentTimeMillis()
                } else {
                    cached = answer
                    cachedAt = System.currentTimeMillis()
                }
            }
            return answer
        }
        onError(failure.get() ?: "Unreachable")
        return cached(direct)
    }

    /**
     * Asks every source at once; the first answer wins. Nothing may outlive [PROBE_BUDGET_MS],
     * and a race where every source fails ends as soon as the last one finishes
     * ([awaitFirstAnswer]) instead of burning the budget.
     *
     * Some providers (ipwho, ipinfo, ipapi.co) answer the ASN holder's registered country for non-native or
     * anycast blocks — the flag would then show the carrier's headquarters instead of the exit. When one of them is
     * selected, ip-api runs in parallel as a location overlay: the chosen provider still supplies
     * ISP/ASN, but country/region/city come from the edge-location answer once it lands;
     * [Info.withLocationFrom] drops the identity city when the two countries disagree, so the card never
     * pairs a city with the wrong flag. `auto` and `ip-api` need no overlay — ip-api is already their source.
     *
     * ip-api is also the one source with no HTTPS endpoint. Outside an explicit `ip-api` choice its
     * request is held back for [PRIMARY_BUDGET_MS] (KB-01), so the exit identity is not put on the wire in
     * cleartext while the HTTPS sources answer. The hold is released early once every HTTPS source has
     * failed — nothing is left to protect then — and in any case the deferred source answers inside the
     * probe budget.
     */
    private suspend fun race(
        http: OkHttpClient,
        failure: AtomicReference<String?>,
        calls: EgressProbeGate.Calls,
    ): Info? = coroutineScope {
        val startedAt = System.currentTimeMillis()
        val budget = probeBudget
        var locationJob: Deferred<Info?>? = null
        try {
            val provider = DataStore.exitLookupProvider
            val allSources = endpointsFor(provider)
            val locationEndpoint = ipApiEndpoint()
            val locationEnabled = provider in organizationHeavyProviders &&
                allSources.first().first != locationEndpoint.first
            val sources = if (locationEnabled) {
                allSources.filter { it.first != locationEndpoint.first }
            } else {
                allSources
            }
            if (locationEnabled) {
                locationJob = async {
                    fetch(http, locationEndpoint.first, locationEndpoint.second, calls, failure)
                }
            }
            // First successful answer wins: every source is in flight, and the card
            // should paint the first address that actually answered instead of
            // waiting out the preferred source's whole head start. `awaitFirstAnswer`
            // also ends the wait the moment every source has failed, so a route where
            // nothing answers paints the failure instead of an 8 s skeleton.
            val identity = raceFirstAnswer(
                sources = sources.map { (url, parse) ->
                    EgressRaceSource<Info>(url) { fetch(http, url, parse, calls, failure) }
                },
                windowMs = budget.remainingAfter(System.currentTimeMillis() - startedAt),
                holdMs = budget.primaryMs,
                deferCleartext = holdsCleartext(provider),
            )
            val remaining = budget.remainingAfter(System.currentTimeMillis() - startedAt)
            val location = locationJob?.let { job ->
                if (remaining <= 0) {
                    null
                } else {
                    val window = budget.locationAfter(System.currentTimeMillis() - startedAt)
                    withTimeoutOrNull(window) { job.await() }
                        .also { if (it == null) job.cancel() }
                }
            }
            identity?.withLocationFrom(location) ?: location
        } finally {
            // Whatever is still in flight is no longer wanted: cancelling the calls unblocks the
            // threads that a cancelled coroutine cannot interrupt on its own.
            calls.cancel()
        }
    }

    /** One source's request. Records why it failed so a total failure can say what went wrong. */
    private suspend fun fetch(
        http: OkHttpClient,
        url: String,
        parse: (JSONObject) -> Info,
        calls: EgressProbeGate.Calls,
        failure: AtomicReference<String?>,
    ): Info? = withContext(Dispatchers.IO) {
        try {
            val call = http.newCall(Request.Builder().url(url).header("Accept", "application/json").build())
            // An invalidated probe must not ask: add() cancels the call itself when closed.
            if (!calls.add(call)) return@withContext null
            runCall(call)?.use { response ->
                if (!response.isSuccessful) {
                    failure.set("HTTP ${response.code}")
                    return@use null
                }
                val info = parse(JSONObject(response.body?.string().orEmpty()))
                if (info.isEmpty) failure.set("Empty answer")
                info.takeUnless { it.isEmpty }?.copy(source = url)
            }
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            failure.set(e.message ?: e.javaClass.simpleName)
            null
        }
    }

    /**
     * [Call.execute] on the caller IO thread, with coroutine cancellation routed to [Call.cancel].
     *
     * The blocking read ignores cancellation and would otherwise run to the OkHttp call timeout, so
     * the probe budget could not cut it short and a superseded probe kept its gate and its thread.
     * Cancelling the call is the documented way to unblock it.
     */
    private suspend fun runCall(call: Call): Response? = suspendCancellableCoroutine { continuation ->
        continuation.invokeOnCancellation { runCatching { call.cancel() } }
        try {
            val response = call.execute()
            if (continuation.isActive) {
                continuation.resumeWith(Result.success(response))
            } else {
                // Cancelled between the response and the resume: nobody will `use` it now, so
                // closing here is what keeps the socket from leaking.
                runCatching { response.close() }
            }
        } catch (e: Throwable) {
            // A cancelled continuation is already finished; a genuine failure reaches the fetch catch.
            if (continuation.isActive) continuation.resumeWith(Result.failure(e))
        }
    }

    /** The client for one route; a direct probe runs on the device network, a tunnel probe only over the mixed inbound. */
    private fun clientFor(direct: Boolean): OkHttpClient? =
        clientFor(direct, if (direct) null else tunnelRoute())

    /**
     * The client for [route]. A tunnel probe ([direct] false) without a reachable mixed inbound gets null — never the
     * no-proxy client, whose answer is the phone's own address while the card would call it the tunnel's exit.
     * `internal` (with [TunnelRoute]) so `FlroneEgressRouteTest` pins that contract without DataStore.
     */
    internal fun clientFor(direct: Boolean, route: TunnelRoute?): OkHttpClient? = synchronized(clientLock) {
        if (direct) return@synchronized directClient ?: newClient(null).also { directClient = it }
        if (route == null || route.port <= 0) return@synchronized null
        val cached = tunnelClient
        if (cached != null && tunnelClientPort == route.port && tunnelClientHost == route.host &&
            tunnelClientAuth == route.authKey
        ) {
            return@synchronized cached
        }
        val client = newClient(route)
        cached?.let(::closeClient)
        tunnelClient = client
        tunnelClientPort = route.port
        tunnelClientHost = route.host
        tunnelClientAuth = route.authKey
        client
    }

    /** Where the mixed inbound answers, with its credentials when inbound auth is on; null while nothing serves it. */
    internal fun tunnelRoute(): TunnelRoute? {
        val port = DataStore.inboundSocksPort
        if (!hasTunnelRoute(DataStore.serviceState.connected, DataStore.mixedInboundDisabled, port)) return null
        val host = DataStore.inboundAddress.let { if (it == "::") SettingsRegistry.LOOPBACK_ADDRESS else it }
        val auth = DataStore.inboundAuth
        return TunnelRoute(
            port = port,
            host = host,
            user = if (auth) DataStore.inboundUser else "",
            password = if (auth) DataStore.inboundPass else "",
        )
    }

    /**
     * Whether a connected session has a route for the tunnel probe.
     *
     * A plain function of the three settings that decide it, so the guard is exercised on the JVM. `port <= 0` means
     * the mixed inbound never bound and `mixedInboundDisabled` means a VPN that carries the app's traffic only: both
     * leave the tunnel probe without a proxy endpoint, so it must fail rather than fall back to the device network.
     */
    internal fun hasTunnelRoute(connected: Boolean, mixedInboundDisabled: Boolean, port: Int): Boolean =
        connected && !mixedInboundDisabled && port > 0

    private fun closeClient(client: OkHttpClient) {
        runCatching { client.dispatcher.cancelAll() }
        runCatching { client.connectionPool.evictAll() }
        runCatching { client.cache?.close() }
        runCatching { client.dispatcher.executorService.shutdown() }
    }

    /**
     * Points [builder] at [route]: the mixed inbound as an HTTP proxy, with its credentials when inbound auth is on
     * (the same trade `Nets.appHttpClient` makes; without them a probe would take the inbound's 407). A null [route]
     * leaves the client on the device network.
     */
    internal fun applyRoute(builder: OkHttpClient.Builder, route: TunnelRoute?): OkHttpClient.Builder {
        if (route == null) return builder
        builder.proxy(Proxy(Proxy.Type.HTTP, InetSocketAddress(route.host, route.port)))
        if (route.user.isEmpty() && route.password.isEmpty()) return builder
        val credential = Credentials.basic(route.user, route.password)
        return builder.proxyAuthenticator(object : Authenticator {
            override fun authenticate(route: Route?, response: Response): Request? {
                // Answer the challenge once; a second 407 means the credentials are wrong, not that they need resending.
                if (response.request.header("Proxy-Authorization") != null) return null
                return response.request.newBuilder().header("Proxy-Authorization", credential).build()
            }
        })
    }

    private fun newClient(route: TunnelRoute?): OkHttpClient {
        val builder = OkHttpClient.Builder()
            .dns(timedDns)
            // Keep every per-call timeout above PROBE_BUDGET_MS so the probe budget, not a
            // client timeout, decides when a slow-but-reachable source gives up.
            .connectTimeout(8, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .callTimeout(15, TimeUnit.SECONDS)
            .retryOnConnectionFailure(false)
        return applyRoute(builder, route).build()
    }

    /**
     * The pool's ceiling. A cached pool spawns a thread per stuck lookup and the task cannot be
     * interrupted either, so a burst of unresolvable names grew the process without bound; past
     * this many stuck lookups a name fails fast instead of adding another thread.
     */
    private const val MAX_DNS_THREADS = 32

    /**
     * `Dns.SYSTEM` blocks inside `getaddrinfo`, which nothing can interrupt: a name that does not
     * resolve holds its call — and therefore the whole race, which waits for its children — for as
     * long as the platform takes to give up. In the report `get.geojs.io` cost 48 seconds, and the
     * card sat on a skeleton the entire time even though other sources had answered.
     *
     * Two seconds is longer than any usable answer takes. The lookup runs on its own pool because
     * the thread cannot be cancelled either; it is left to die when the resolver returns.
     */
    private val dnsPool = ThreadPoolExecutor(
        0,
        MAX_DNS_THREADS,
        60L,
        TimeUnit.SECONDS,
        SynchronousQueue<Runnable>(),
        { runnable -> Thread(runnable, "flrone-egress-dns").apply { isDaemon = true } },
    )

    private val timedDns: Dns = object : Dns {
        override fun lookup(hostname: String): List<InetAddress> {
            val task = try {
                dnsPool.submit(Callable<List<InetAddress>> { Dns.SYSTEM.lookup(hostname) })
            } catch (_: RejectedExecutionException) {
                // Every resolver thread is stuck in a lookup nothing can cancel: fail this name
                // the way an unresolvable one fails rather than growing the pool.
                throw UnknownHostException("${hostname}: no resolver thread available")
            }
            return try {
                task.get(2, TimeUnit.SECONDS)
            } catch (e: TimeoutException) {
                task.cancel(true)
                throw UnknownHostException("$hostname: no answer in 2s")
            }
        }
    }

    fun invalidate() {
        // The route (or the connection) moved: an answer in flight describes the
        // old exit. Cancel its calls so it releases the gate for the next probe.
        probeGate.cancelActive()
        cached = Info()
        cachedAt = 0L
        cachedDirect = Info()
        cachedDirectAt = 0L
        // The route changed, so the pooled sockets of the previous route are worthless.
        // Cancelling here (never shutting down) cancels a quality probe session whose answer
        // describes the old exit while keeping the client reusable if the route returns; a
        // session opened after the move runs on a different client and is never touched.
        synchronized(clientLock) {
            for (client in listOfNotNull(tunnelClient, directClient)) {
                runCatching { client.dispatcher.cancelAll() }
                runCatching { client.connectionPool.evictAll() }
            }
        }
    }

    /**
     * Host shutdown: release the dispatchers and pools of the shared probe clients this object
     * owns. Probe sessions never close a client themselves; the owner disposes them here once.
     */
    fun shutdown() {
        val owned = synchronized(clientLock) {
            val clients = listOfNotNull(tunnelClient, directClient)
            tunnelClient = null
            directClient = null
            tunnelClientPort = -1
            tunnelClientHost = ""
            tunnelClientAuth = ""
            clients
        }
        owned.forEach(::closeClient)
    }

    private val taiwanAliases = setOf(
        "tw", "twn", "taiwan", "taiwan (china)", "taiwan, china",
        "taiwan, province of china", "republic of china",
        "republic of china (taiwan)", "taiwan (roc)", "taiwan, roc", "roc",
        "台湾", "台灣", "臺灣", "台湾省", "臺灣省", "台湾 (中国)", "台灣 (中国)",
        "臺灣 (中国)", "中国台湾", "中國台灣", "中國臺灣", "中华民国", "中華民國",
    )

    private val hongKongAliases = setOf(
        "hk", "hkg", "hong kong", "hongkong", "香港", "中国香港", "中國香港",
    )

    private val macauAliases = setOf(
        "mo", "mac", "macau", "macao", "澳门", "澳門", "中国澳门", "中國澳門",
    )

    private fun matchesAlias(text: String?, aliases: Set<String>): Boolean {
        val value = text?.trim().orEmpty()
        if (value.isEmpty()) return false
        val lower = value.lowercase(Locale.ROOT)
        if (lower in aliases) return true
        return aliases.any { it.isNotEmpty() && it.first() > '\u007f' && value.contains(it) }
    }

    /**
     * Bettbox's country-code normalization. Domestic providers answer `CN` for a
     * Hong Kong, Macau or Taiwan address, and some answer only the region text; the flag and
     * country row must follow the address's actual region. Kept free of Android APIs so the
     * JVM parser test can pin it.
     */
    internal fun normalizeCountryCode(
        countryCode: String?,
        country: String?,
        province: String?,
    ): String {
        val clean = countryCode?.trim()?.uppercase(Locale.ROOT).orEmpty()
        if (clean.length == 2 && clean.all { it in 'A'..'Z' }) {
            if (clean == "CN") {
                if (matchesAlias(province, taiwanAliases) || matchesAlias(country, taiwanAliases)) return "TW"
                if (matchesAlias(province, hongKongAliases) || matchesAlias(country, hongKongAliases)) return "HK"
                if (matchesAlias(province, macauAliases) || matchesAlias(country, macauAliases)) return "MO"
            }
            return clean
        }
        if (matchesAlias(clean, taiwanAliases) || matchesAlias(country, taiwanAliases) ||
            matchesAlias(province, taiwanAliases)
        ) {
            return "TW"
        }
        if (matchesAlias(clean, hongKongAliases) || matchesAlias(country, hongKongAliases) ||
            matchesAlias(province, hongKongAliases)
        ) {
            return "HK"
        }
        if (matchesAlias(clean, macauAliases) || matchesAlias(country, macauAliases) ||
            matchesAlias(province, macauAliases)
        ) {
            return "MO"
        }
        return clean
    }

    /** The country name matching [normalizeCountryCode]'s Taiwan correction. */
    internal fun normalizeCountry(
        country: String?,
        countryCode: String,
        province: String?,
    ): String? {
        val value = country?.trim().orEmpty()
        if (countryCode == "TW" &&
            (value.isEmpty() || matchesAlias(value, taiwanAliases) ||
                value == "中国" || value == "中國")
        ) {
            return "台湾 (中国)"
        }
        return value.takeIf { it.isNotEmpty() }
    }

    private fun parseIpInfo(json: JSONObject): Info {
        val org = json.optString("org").takeIf { it.isNotBlank() }
        val asn = org?.substringBefore(' ')?.takeIf { it.startsWith("AS") }
        return Info(
            ip = json.optString("ip").takeIf { it.isNotBlank() },
            country = json.optString("country").takeIf { it.isNotBlank() },
            organization = if (asn != null) org?.substringAfter(' ') else org,
            asn = asn,
            type = if (json.optString("ip").contains(':')) "IPv6" else "IPv4",
        )
    }

    /** ip-api.com keys the AS number and the operator together in `as`, and repeats the ISP in `isp`. */
    internal fun parseIpApi(json: JSONObject): Info {
        if (json.optString("status") != "success") return Info()
        val asField = json.optString("as")
        val ip = json.optString("query").takeIf { it.isNotBlank() }
        return Info(
            ip = ip,
            country = json.optString("countryCode").takeIf { it.isNotBlank() },
            countryName = json.optString("country").takeIf { it.isNotBlank() },
            region = json.optString("regionName").takeIf { it.isNotBlank() },
            city = json.optString("city").takeIf { it.isNotBlank() },
            isp = json.optString("isp").takeIf { it.isNotBlank() },
            organization = json.optString("org").takeIf { it.isNotBlank() },
            asn = asField.substringBefore(' ').takeIf { it.startsWith("AS") },
            // ip-api does not name the address family; the card's type chip needs one.
            type = if (ip?.contains(':') == true) "IPv6" else "IPv4",
        )
    }

    /** ipapi.co names the country twice (`country` is the ISO code) and packs the AS into `org`. */
    internal fun parseIpApiCo(json: JSONObject): Info {
        val org = json.optString("org").takeIf { it.isNotBlank() }
        val asn = org?.substringBefore(' ')?.takeIf { it.startsWith("AS") }
        return Info(
            ip = json.optString("ip").takeIf { it.isNotBlank() },
            country = json.optString("country").takeIf { it.isNotBlank() },
            countryName = json.optString("country_name").takeIf { it.isNotBlank() },
            region = json.optString("region").takeIf { it.isNotBlank() },
            city = json.optString("city").takeIf { it.isNotBlank() },
            // Strip the leading AS number only when there is one; otherwise `org`
            // is the whole operator name and dropping its first word would be wrong.
            organization = if (asn != null) org?.substringAfter(' ') else org,
            asn = asn,
        )
    }

    /** freeipapi.com answers location only: no operator, no AS number. */
    internal fun parseFreeIpApi(json: JSONObject): Info = Info(
        ip = json.optString("ipAddress").takeIf { it.isNotBlank() },
        country = json.optString("countryCode").takeIf { it.isNotBlank() },
        countryName = json.optString("countryName").takeIf { it.isNotBlank() },
        region = json.optString("regionName").takeIf { it.isNotBlank() },
        city = json.optString("cityName").takeIf { it.isNotBlank() },
        type = if (json.optInt("ipVersion") == 6) "IPv6" else "IPv4",
    )

    /** ip.sb answers a compact location document over HTTPS; it has no operator fields. */
    internal fun parseIpSb(json: JSONObject): Info = Info(
        ip = json.optString("ip").takeIf { it.isNotBlank() },
        country = json.optString("country_code").takeIf { it.isNotBlank() }
            ?: json.optString("country").takeIf { it.isNotBlank() },
        countryName = json.optString("country").takeIf { it.isNotBlank() },
        region = json.optString("region").takeIf { it.isNotBlank() },
        city = json.optString("city").takeIf { it.isNotBlank() },
        isp = json.optString("isp").takeIf { it.isNotBlank() },
        organization = json.optString("org").takeIf { it.isNotBlank() },
        asn = json.optString("asn").takeIf { it.startsWith("AS") },
        type = if (json.optString("ip").contains(':')) "IPv6" else "IPv4",
    )

    private fun parseIpWhoIs(json: JSONObject): Info {
        val connection = json.optJSONObject("connection")
        val asn = connection?.optInt("asn", -1)?.takeIf { it > 0 }?.let { "AS$it" }
        return Info(
            ip = json.optString("ip").takeIf { it.isNotBlank() },
            country = json.optString("country_code").takeIf { it.isNotBlank() },
            countryName = json.optString("country").takeIf { it.isNotBlank() },
            region = json.optString("region").takeIf { it.isNotBlank() },
            city = json.optString("city").takeIf { it.isNotBlank() },
            isp = connection?.optString("isp")?.takeIf { it.isNotBlank() },
            organization = connection?.optString("org")?.takeIf { it.isNotBlank() },
            asn = asn,
            type = json.optString("type").takeIf { it.isNotBlank() },
        )
    }
}
