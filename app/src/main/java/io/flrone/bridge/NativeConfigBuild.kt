package io.flrone.bridge

import io.flrone.core.Core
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
        val deferRuleSets = prepared["deferRuleSets"] == true
        // A UI engine owns the selection document while it is attached. Writing
        // it from here would race Dart's publisher; an automatic start in that
        // window fails closed (the UI can start normally instead).
        if (DartProfileWriter.attached()) {
            Logs.w("nativeConfig: a UI document owner is attached; refusing the headless selection write")
            return@withContext null
        }
        if (!writeSelection(directory, selected, group)) {
            Logs.w("nativeConfig: could not persist the prepared selection")
            return@withContext null
        }
        // Stamp after prepare: prepare can rewrite settings (random port,
        // dashboard port), and the record must describe the inputs Go reads.
        val fingerprint = AppliedConfigStore.fingerprint()
        val action = JSONObject()
            .put("id", "native-boot")
            .put("method", "configBuild")
            .put("data", JSONObject().put("deferRuleSets", deferRuleSets))
            .toString()
        val raw = runCatching { Core.runAction(action) }.getOrElse { error ->
            Logs.w("nativeConfig: configBuild crossing failed: ${error.javaClass.simpleName}")
            return@withContext null
        }
        val built = parseConfigBuild(raw) ?: run {
            Logs.w("nativeConfig: configBuild returned no usable config")
            return@withContext null
        }
        val options = linkedMapOf<String, Any?>(
            "coreConfig" to built.first,
            "involvedProfileIds" to built.second,
            "deferRuleSets" to deferRuleSets,
        )
        AppliedConfigStore.store(fingerprint, options)
        NativeTileStart.from(fingerprint, options)
    }

    /**
     * Parses the `RunAction` envelope. Pure so the wire shape is testable
     * without libcore: success is `{code:0,data:{coreConfig,involvedProfileIds}}`;
     * an error code or a missing/empty config is rejected.
     */
    internal fun parseConfigBuild(raw: String): Pair<String, List<Long>>? {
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
        return coreConfig to ids
    }

    /**
     * The Dart-owned selection document, written only on the headless
     * first-run path. Matches `ProfileSelectionDocument.writeObserved`'s four
     * keys exactly; the atomic writer is the same one settings/markers use.
     */
    private fun writeSelection(directory: String, selected: Long, group: Long): Boolean {
        val file = File(directory, SELECTION_FILE)
        val payload = JSONObject()
            .put("version", SELECTION_VERSION)
            .put("selectedProfileId", selected)
            .put("currentGroupId", group)
            .put("updatedAt", System.currentTimeMillis())
            .toString()
        return runCatching {
            DocumentAtomicWrite.write(file, payload)
            true
        }.getOrDefault(false)
    }
}
