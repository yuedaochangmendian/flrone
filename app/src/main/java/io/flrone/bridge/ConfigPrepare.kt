package io.flrone.bridge

import io.nekohasekai.sagernet.bg.SingBoxDashboard
import io.nekohasekai.sagernet.bg.proto.DeferredRuleSets
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.ProxyEntity
import io.nekohasekai.sagernet.ktx.Logs
import io.nekohasekai.sagernet.ktx.isLoopbackPortFree
import io.nekohasekai.sagernet.ktx.mkPort
import io.nekohasekai.sagernet.ktx.readableMessage
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * `config.prepare`: the Android-side duties that must run once before the Go
 * config builder reads the documents (ADR 0008).
 *
 * The build itself is pure: Go reads profiles.json / settings.json /
 * route_object.json and writes nothing. Everything that writes — the
 * random mixed port, the dashboard's port fallback, secret generation, the
 * dashboard unpack, the empty rule-set placeholder and the deferred-start
 * consent — happens here, synchronously enough that the documents Go reads
 * already contain the result.
 *
 * The selection is resolved from Dart's `profile_selection.json` ONLY (ADR 0008
 * P1-5): the document is the single authority for what the next build runs. The
 * settings mirror ([SelectionMirror]) is derived from it for the platform
 * surfaces; it is never read back here, so the two stores cannot disagree about
 * the built node.
 */
object ConfigPrepare {

    suspend fun prepare(): Map<String, Any?> = withContext(Dispatchers.IO) {
        val profile = resolveProfile()
            ?: error("No profile selected: add or import a profile before starting the core")

        // The per-user mixed port: Android adds UserHandle.hashCode() to the
        // registry default. The Go builder only sees the document, so persist the
        // resolved value once instead of letting it fall back to 2080 for every user.
        DataStore.initGlobal()
        // A fresh mixed port every start, saved so the app's own requests reach it.
        if (DataStore.randomInboundPort) DataStore.inboundSocksPort = mkPort()
        // The dashboard is on by default; another app holding its port must not
        // fail the start, so it moves and the dashboard screen follows the saved port.
        if (DataStore.apiDashboardEnabled && !isLoopbackPortFree(DataStore.coreBoxApiPort)) {
            val port = mkPort()
            Logs.w("sing-box API port ${DataStore.coreBoxApiPort} is in use, the dashboard moves to $port")
            DataStore.coreBoxApiPort = port
        }
        // Both secret getters generate-and-persist when the row is missing: the
        // Go builder must never see an enabled controller without a secret (it
        // would omit the section) and must not generate one itself. They are two
        // different secrets — `coreBoxApiSecret` is the sing-box API secret,
        // `ensureClashApiSecret()` the Clash controller secret — so neither line
        // may be dropped. The check turns the getter's side effect into an
        // assertion: a future refactor to a pure getter fails here instead of
        // silently handing the builder a controller with no secret.
        check(DataStore.coreBoxApiSecret.isNotEmpty()) { "the sing-box API secret was not generated" }
        DataStore.ensureClashApiSecret()

        // The service path's consent: a deferred start leaves uncached rule-sets
        // empty and downloads them after the box is up. It is spent here, so the
        // Go build receives the answer explicitly instead of re-reading the
        // timestamp (a consumed timestamp reads as "not deferred").
        val deferRuleSets = DeferredRuleSets.consume()

        if (DataStore.apiDashboardEnabled) SingBoxDashboard.install()
        // Every remote rule-set carries this file as its initial_path; without
        // it a blocked mirror fails the whole start, deferred or not.
        runCatching { DeferredRuleSets.writeEmptySet() }
            .onFailure { Logs.w("rule-sets: ${it.readableMessage}") }

        mapOf(
            "selectedProfileId" to profile.id,
            // The group holding the selected member: the selection document Dart
            // writes next uses the same id, so a build never rewrites it just
            // because settings.current_group names a browsed tab instead.
            "currentGroupId" to profile.groupId,
            // The service engine resolves `profile_selection.json` beside
            // profiles.json and persists the prepared selection there before Go
            // reads it (ADR 0008 S4). One path fact, no duplicate rule. Attach
            // sets the directory before any start; a missing fact is a host bug,
            // not a reason to guess a path.
            "documentsDir" to (DartProfileStore.directory?.path
                ?: error("The profiles document directory is not set")),
            "deferRuleSets" to deferRuleSets,
            // Upstream `route_auto_update`: minutes between rule-set refreshes.
            // Negative means "on start only", which the retry ladder already does.
            // Prepare has the settings open, so the driver takes the interval from
            // here instead of reading the document again.
            "routeAutoUpdateMinutes" to DataStore.routeAutoUpdate,
        )
    }

    /**
     * Resolves the ProxyEntity to start from the selection document, with the
     * first profile as the fresh-install fallback. B-box's profile cards carry
     * *group* ids and the Flutter preference store carries UI settings only, so
     * a 0, a stale id or a group id is never a valid proxy id: the selected
     * *member* id in `profile_selection.json` is the source of truth.
     *
     * The settings mirror is refreshed from the answer so the widget, tile,
     * notification and dashboard name the same profile the build uses. That is
     * a derived write — the mirror is never consulted here.
     */
    private fun resolveProfile(): ProxyEntity? {
        // A fresh install has no profiles.json yet, and "no document" means "no
        // profiles" here — the caller refuses the start rather than inventing
        // one. Reading strictly would throw ProfilesDocumentUnavailable and
        // surface as a platform error instead of that refusal, which is what
        // the fallback below exists to avoid. A corrupt document still throws.
        if (!DartProfileStore.documentExists()) return null
        val resolvedId = resolveSelection(
            documentMemberId = ProfileSelectionStore.selectedProfileId(DartProfileStore.directory),
            profileExists = { DartProfileStore.profile(it) != null },
            firstProfileId = { DartProfileStore.profiles().firstOrNull()?.id },
        ) ?: return null
        SelectionMirror.write(resolvedId)
        return DartProfileStore.profile(resolvedId)
    }

    /**
     * The selection decision, as a pure function:
     *
     *  * the document's member id when it still names a live profile;
     *  * otherwise the first profile (a fresh install with no document yet);
     *  * otherwise `null` — no profiles at all, so the caller refuses the start
     *    instead of inventing one.
     *
     * Extracted so the ordering is unit-testable without the Android
     * statics: this answer decides which node the built config runs.
     */
    internal fun resolveSelection(
        documentMemberId: Long?,
        profileExists: (Long) -> Boolean,
        firstProfileId: () -> Long?,
    ): Long? = documentMemberId?.takeIf(profileExists) ?: firstProfileId()
}
