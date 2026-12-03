package io.flrone.bridge

import io.flrone.core.Core
import io.nekohasekai.sagernet.bg.CoreRuntime
import io.nekohasekai.sagernet.ktx.Logs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * The first-run half of the native cold start.
 *
 * A tile / boot / always-on start can arrive before any UI has ever built and
 * accepted a config. With the service engine gone there is no Dart isolate to
 * call `config.prepare` + `configBuild`, so this object performs the same two
 * steps in Kotlin:
 *
 *  1. `ConfigPrepare.prepare()` runs the Android-side duties and resolves the
 *     selected profile (the same call the Dart driver makes).
 *  2. The prepared selection is written to `profile_selection.json` — the
 *     document Go's build reads — with the same four-key shape Dart's
 *     projector writes. This is the one headless-only write to that document:
 *     no UI engine exists to publish it, and without it Go refuses the build.
 *     It runs under Dart's `$path.lock` and re-checks the owner inside the
 *     lock, so a UI attach during prepare cannot race it (D-04).
 *  3. `Core.runAction("configBuild")` builds the exact `coreConfig` and the
 *     involved profile ids. The accepted record is stored under the current
 *     A15 fingerprint so the next startup can use the fast snapshot path.
 *
 * Every failure is a null result, never a guessed config. The caller stops the
 * service instead of starting a service engine.
 */
internal object NativeConfigBuild {

    private const val SELECTION_VERSION = 1
    private const val SELECTION_FILE = "profile_selection.json"

    /**
     * How far ahead of this build's prepare start a document stamp may sit and
     * still count as a newer UI selection. The same 60 s bound as Dart's
     * `PreparedSelectionProjector.stampDriftTolerance` (FD-09); a larger gap is
     * a wall-clock jump and must not pin the document's stale selection
     * forever.
     */
    private const val STAMP_DRIFT_TOLERANCE_MS = 60_000L

    /**
     * Builds and records one config, or null when no profile/catalog exists or
     * the Go builder refuses it. Must run off the main thread: ConfigPrepare
     * does disk work and Core.runAction is synchronous.
     */
    suspend fun build(): NativeTileStart.Accepted? = withContext(Dispatchers.IO) {
        // The tile path may be the first caller after process start; the
        // library preload thread has no ordering guarantee.
        if (runCatching { System.loadLibrary("throne") }.isFailure) {
            Logs.w("nativeConfig: libthrone is unavailable")
            return@withContext null
        }
        // The freshness boundary of this whole build: a selection document
        // stamped at or after this instant was published while (or after)
        // prepare resolved the inputs, so it is newer intent than the answer
        // below — the same reference point Dart's projector uses (ATOM-1).
        val prepareStartedAt = System.currentTimeMillis()
        val prepared = runCatching { ConfigPrepare.prepare() }.getOrElse { error ->
            Logs.w("nativeConfig: config.prepare failed: ${error.javaClass.simpleName}")
            return@withContext null
        }
        val directory = prepared["documentsDir"] as? String
        val selected = (prepared["selectedProfileId"] as? Number)?.toLong() ?: 0L
        val group = (prepared["currentGroupId"] as? Number)?.toLong() ?: 0L
        if (directory.isNullOrEmpty() || selected <= 0L || group < 0L) {
            Logs.w("nativeConfig: config.prepare answered no usable selection")
            return@withContext null
        }
        val requestedDeferRuleSets = prepared["deferRuleSets"] == true
        // A UI engine owns the selection document while it is attached. Writing
        // it from here would race Dart's publisher; an automatic start in that
        // window fails closed. writeSelection repeats the check inside the
        // lock, because attach can land during prepare() or the write itself.
        if (DartProfileWriter.attached()) {
            Logs.w("nativeConfig: a UI document owner is attached; refusing the headless selection write")
            return@withContext null
        }
        if (!writeSelection(directory, selected, group, prepareStartedAt)) {
            Logs.w("nativeConfig: could not persist the prepared selection")
            return@withContext null
        }
        // Stamp after prepare: prepare can rewrite settings (random port,
        // dashboard port), and the record must describe the inputs Go reads.
        val fingerprint = AppliedConfigStore.fingerprint()
        val action = JSONObject()
            .put("id", "native-boot")
            .put("method", "configBuild")
            .put("data", JSONObject().put("deferRuleSets", requestedDeferRuleSets))
            .toString()
        // CORE-07/T7-12: configBuild reads the Go base/working/temp paths that
        // CoreRuntime's off-main setup installs. A tile/boot start can race that
        // setup; wait for it (bounded) so the build never runs against an unset
        // working dir. The gate is already open for every later start.
        CoreRuntime.awaitReady()
        val raw = runCatching { Core.runAction(action) }.getOrElse { error ->
            Logs.w("nativeConfig: configBuild crossing failed: ${error.javaClass.simpleName}")
            return@withContext null
        }
        val built = parseConfigBuild(raw) ?: run {
            Logs.w("nativeConfig: configBuild returned no usable config")
            return@withContext null
        }
        // C-09: the reply echoes the value the builder actually used — the request
        // override applied, and false for a custom full config that already carries
        // its own rule-sets — while the pre-build answer is what config.prepare
        // spent. The accepted record (and the post-start NativeRuleSetUpdate it
        // drives) must follow the builder's decision, not the stale consent.
        val appliedDeferRuleSets = built.deferRuleSets ?: requestedDeferRuleSets
        val options = linkedMapOf<String, Any?>(
            "coreConfig" to built.coreConfig,
            "involvedProfileIds" to built.involvedProfileIds,
            "deferRuleSets" to appliedDeferRuleSets,
        )
        AppliedConfigStore.store(fingerprint, options)
        NativeTileStart.from(fingerprint, options)
    }

    /**
     * The accepted half of a `configBuild` reply.
     *
     * [deferRuleSets] is the builder's own answer (`configBuildReply`), not the
     * request's: it is null only when an older/partial reply omits the field, in
     * which case the caller keeps the request value it sent (C-09).
     */
    internal data class BuiltConfig(
        val coreConfig: String,
        val involvedProfileIds: List<Long>,
        val deferRuleSets: Boolean?,
    )

    /**
     * Parses the `RunAction` envelope. Pure so the wire shape is testable
     * without libcore: success is
     * `{code:0,data:{coreConfig,involvedProfileIds,deferRuleSets}}`; an error
     * code or a missing/empty config is rejected. The involved ids and the
     * rule-set flag stay optional so an older reply still parses.
     */
    internal fun parseConfigBuild(raw: String): BuiltConfig? {
        val answer = runCatching { JSONObject(raw) }.getOrNull() ?: return null
        if (answer.optInt("code", -1) != 0) return null
        val data = when (val value = answer.opt("data")) {
            is JSONObject -> value
            is String -> runCatching { JSONObject(value) }.getOrNull()
            else -> null
        } ?: return null
        val coreConfig = data.optString("coreConfig", "")
        if (coreConfig.isEmpty()) return null
        val ids = mutableListOf<Long>()
        val array = data.optJSONArray("involvedProfileIds")
        if (array != null) {
            for (index in 0 until array.length()) {
                when (val value = array.opt(index)) {
                    is Number -> ids += value.toLong()
                    is String -> value.toLongOrNull()?.let(ids::add)
                }
            }
        }
        // Only a real boolean is the builder's answer: absent or malformed
        // (a partial/older reply) stays null so the caller keeps the request
        // value instead of silently overriding it with a default false.
        val deferRuleSets = data.opt("deferRuleSets") as? Boolean
        return BuiltConfig(coreConfig, ids, deferRuleSets)
    }

    /**
     * The headless-only write to the Dart-owned selection document, now under
     * the SAME `$path.lock` + observe-compare-write protocol as Dart's
     * `writeObserved` (D-04). [isOwnerAttached] is injectable so a JVM test can
     * flip the "UI attached" answer without a real engine; production passes
     * `DartProfileWriter.attached()`. [prepareStartedAt] defaults to now; the
     * production caller passes the instant it started `ConfigPrepare.prepare`.
     *
     * The check is repeated INSIDE the lock: `ConfigPrepare.prepare()` can take
     * long enough for a UI engine to attach between the outer check in [build]
     * and this write. The comparison follows Dart's
     * `PreparedSelectionProjector.project` rule for rule (ATOM-1), including the
     * direction of the stamp test:
     *
     *  1. The document already holds this exact selection: no write. The stamp
     *     (and the applied-config fingerprint derived from it) survives an
     *     automatic boot re-prepare.
     *  2. A stamp in `[0, STAMP_DRIFT_TOLERANCE_MS)` ahead of [prepareStartedAt]:
     *     a UI selection landed while (or after) prepare ran — newer intent than
     *     this whole build, so it is left in place and Go builds what the
     *     document says.
     *  3. Anything else — a stamp older than this build, or one further ahead
     *     than the tolerance (a wall-clock jump, not a real newer selection) —
     *     is stale input for this build and is projected over. The old code
     *     treated every stamp at or after `now - tolerance` as "newer", which
     *     both skipped legitimate updates for 60 s and let a future stamp pin
     *     the document indefinitely.
     */
    internal fun writeSelection(
        directory: String,
        selected: Long,
        group: Long,
        prepareStartedAt: Long = System.currentTimeMillis(),
        isOwnerAttached: () -> Boolean = { DartProfileWriter.attached() },
    ): Boolean {
        val file = File(directory, SELECTION_FILE)
        val updatedAt = System.currentTimeMillis()
        val payload = JSONObject()
            .put("version", SELECTION_VERSION)
            .put("selectedProfileId", selected)
            .put("currentGroupId", group)
            .put("updatedAt", updatedAt)
            .toString()
        return SelectionDocumentLock.withLock(file) {
            if (isOwnerAttached()) {
                Logs.w("nativeConfig: a UI document owner attached inside the selection lock; refusing the headless write")
                return@withLock false
            }
            val current = readSelection(file)
            if (current != null) {
                if (current.selected == selected && current.group == group) {
                    // Same selection already published: the document is not
                    // older than this build, and rewriting it would only churn
                    // the stamp/fingerprint.
                    return@withLock true
                }
                val ahead = current.updatedAt - prepareStartedAt
                if (ahead in 0 until STAMP_DRIFT_TOLERANCE_MS) {
                    // A UI selection landed while config.prepare was running:
                    // newer intent than this whole build. Leave it; the build
                    // that consumes the document reads what the user chose.
                    Logs.i("nativeConfig: the document holds a newer UI selection; leaving it in place")
                    return@withLock true
                }
            }
            runCatching {
                DocumentAtomicWrite.write(file, payload)
                true
            }.getOrDefault(false)
        }
    }

    /** The four-key envelope, read with the same validity rules as Dart. */
    private fun readSelection(file: File): SelectionState? {
        if (!file.isFile) return null
        val value = runCatching { JSONObject(file.readText(Charsets.UTF_8)) }.getOrNull() ?: return null
        val version = value.optInt("version", 0)
        val selected = value.optLong("selectedProfileId", 0L)
        val group = value.optLong("currentGroupId", -1L)
        val updatedAt = value.optLong("updatedAt", 0L)
        if (version != SELECTION_VERSION || selected <= 0L || group < 0L || updatedAt <= 0L) {
            return null
        }
        return SelectionState(selected, group, updatedAt)
    }

    private data class SelectionState(val selected: Long, val group: Long, val updatedAt: Long)
}
