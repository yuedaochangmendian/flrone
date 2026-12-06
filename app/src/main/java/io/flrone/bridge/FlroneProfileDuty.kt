package io.flrone.bridge

import io.nekohasekai.sagernet.group.GroupRevisions
import io.nekohasekai.sagernet.group.SubscriptionScheduler
import io.nekohasekai.sagernet.ktx.Logs
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The profile editor's platform duties, behind ONE channel arm.
 *
 * ADR 0005 final stage: profiles and groups are Dart-owned data. Every mutation
 * goes through `profiles.applyDocument` into Dart's `ProfileStore`, and Dart's
 * document is what Kotlin (`DartProfileStore`) and Go (`profiles_doc.go`) read
 * to build the core config and the outbound picker. There is no Room writer for
 * either table.
 *
 * What still needs the host is not data ownership but the Go profile codec and
 * the Android platform:
 *
 *  * **the node editor's codec** — `FlroneProfileActions` calls the Go
 *    `profileImport`/`profileNormalize`/`profileValidate`/`profileExport`
 *    actions; there is no Kotlin outbound model any more;
 *  * **the subscription queue** — the Dart owner queues the fetch; the host
 *    keeps the `subscription.fetch` seam and the foreground hold;
 *  * **selection side effects** — `DataStore.selectedProxy`/`currentProfile`
 *    are settings (Kotlin-owned) and a running service must hot-switch;
 *  * **group deletion** — stops the service and drops the routing profile the
 *    subscription provided;
 *  * **the auto-selector runtime** — it runs inside the kernel;
 *  * **narrow document side effects** — a document write cannot perform them
 *    itself: the GroupSort reposition after a test-result clear
 *    (`sort.reposition`), the newest-intent bump before a configuration save
 *    (`revision.edit`) and the subscription poller re-plan after a URL edit
 *    (`subscription.schedule`).
 *
 * The document-only ops that used to live here — `stats`, `reorder`,
 * `clearTestResults`, `nodeList`, `nodeReorder`, and the configuration
 * editor's `config`/`read`/`write` — are Dart-owned now
 * (`ConfigurationDocumentService`,
 * `flutter/lib/data/configuration_document_service.dart`).
 * S7 moved the auto-selector editor's document ops there as well
 * (`autoSelectorInfo`/`Save`/`Pin`/`Create`); only the runtime shadow
 * (`autoSelectorStatus`, `autoSelectorRuntimePin`, `autoSelectorRecheck`) stays
 * on this boundary. They never needed the Throne model for the read/write
 * itself, only the same `profiles.json` document Dart owns. What remains as
 * narrow duties are the side effects a document write cannot perform itself:
 * the GroupSort reposition after a test-result clear (`sort.reposition`), the
 * newest-intent bump before a configuration save (`revision.edit`,
 * `GroupRevisions.edit`) and the subscription poller re-plan after a URL edit
 * (`subscription.schedule`).
 *
 * `FlronePlatformBridge` used to carry 28 named `profiles.*` arms for these. They
 * are one `profiles.platform` call now, with `{op, payload}` and exactly the
 * payload keys the old arms read. `tools/diagnostics/platform_duty_audit.py`
 * holds this table to the Dart call sites, so an op cannot drift or go dead; it
 * also holds the eight Dart-owned ops out of this table explicitly.
 */
object FlroneProfileDuty {

    private typealias Handler = suspend (Map<String, Any?>) -> Any?

    private val handlers: LinkedHashMap<String, Handler> = linkedMapOf(
        // --- group card and selection -------------------------------------
        // Selection is Dart-owned (ADR 0008 S4): Dart resolves the member/group
        // from the profiles document, writes profile_selection.json, and asks the
        // host to mirror the settled choice into settings for widgets/service.
        "selection.mirror" to { payload ->
            FlroneCommands.mirrorSelection(
                payload.requireLong("profileId"),
                payload.requireLong("groupId"),
            )
        },
        "delete" to { payload ->
            FlroneCommands.deleteProfile(payload.requireLong("id"))
            null
        },
        "update" to { payload ->
            FlroneCommands.updateSubscription(payload.requireLong("id"))
            null
        },
        // The narrow GroupSort remainder of the old clearTestResults: Dart
        // cleared the document, Kotlin repositions rows in a group kept sorted
        // by test result. Payload `id` is the group id.
        "sort.reposition" to { payload ->
            FlroneProfiles.repositionTestResults(payload.requireLong("id"))
            null
        },
        // The narrow remainders of the old configuration `write` (the document
        // edit is Dart's now). `revision.edit` is the user-save intent bump
        // (`GroupRevisions.edit`) and must run BEFORE Dart's document write: a
        // subscription answer already downloading for the group is stale from
        // that moment on. `subscription.schedule` is the document service's
        // URL-edit hook; there is no poller to re-plan any more (the 24 h
        // foreground timer lives in the UI engine), so it is a no-op.
        "revision.edit" to { payload ->
            GroupRevisions.edit(payload.requireLong("id"))
            null
        },
        // The newest-intent guard: a refresh captures a ticket before its
        // download and asks again before applying. A user save between the two
        // bumps the counter, so the late answer is discarded.
        "revision.ticket" to { payload -> GroupRevisions.ticket(payload.requireLong("id")) },
        "revision.holds" to { payload ->
            GroupRevisions.holds(payload.requireLong("id"), payload.requireLong("ticket"))
        },
        // No-op, kept only for the Dart call-site audit (see above); drop it once
        // Dart stops sending it.
        "subscription.schedule" to { _ -> null },
        // Bettbox's missed-update catch-up: the UI asks on resume which
        // subscriptions are past their interval and refreshes them through its
        // own queue. The host only owns the interval arithmetic (the group rows
        // and sub_auto_update settings), never the download. The document read
        // is disk work, so it stays off the platform thread.
        "subscription.due" to { _ ->
            withContext(Dispatchers.IO) {
                val gids = SubscriptionScheduler.dueNow()
                if (gids.isNotEmpty()) {
                    Logs.i("subscription: resume catch-up selected ${gids.size} due group(s)")
                }
                mapOf("gids" to gids)
            }
        },
        // --- group editor -------------------------------------------------
        "save" to { payload -> FlroneProfiles.save(payload) },
        "decodeIntent" to { payload -> FlroneProfiles.decodeIntent(payload.string("uri")) },

        // --- nodes ---------------------------------------------------------
        "nodeLink" to { payload ->
            FlroneProfiles.nodeLink(payload.string("group"), payload.string("tag"), payload["json"] == true)
        },
        // The merge reads profiles.json inside the kernel (profile_merge_actions.go)
        // and answers the merged document; Dart creates the merged profile row
        // through its own document service, so this stays a read on the boundary.
        "profileMerge" to { payload ->
            when (val merged = FlroneProfileActions.mergeProfiles(
                payload.longList("ids"),
                payload.string("name"),
            )) {
                is FlroneProfileActions.MergeOutcome.Supported -> mapOf(
                    "supported" to true,
                    "json" to merged.merge.json,
                    "warnings" to merged.merge.warnings,
                    "outbounds" to merged.merge.outbounds,
                    "rules" to merged.merge.rules,
                )
                is FlroneProfileActions.MergeOutcome.Refused -> error(merged.reason)
                is FlroneProfileActions.MergeOutcome.Unavailable ->
                    error("The profile codec is unavailable: ${merged.message}")
            }
        },
        "nodeConfig" to { payload ->
            FlroneProfiles.nodeConfig(
                payload.requireLong("id"),
                stripUnsupported = payload["stripUnsupported"] == true,
            )
        },
        "nodeCreate" to { payload -> FlroneProfiles.commitNode(payload) },
        "nodeCreateBatch" to { payload ->
            FlroneProfiles.commitNodes(mapOf("nodes" to payload["nodes"]))
        },
        "createNode" to { payload -> FlroneProfiles.createNode(payload.string("type")) },
        "nodeParse" to { payload -> FlroneProfiles.parseNodeText(payload.string("text")) },
        "nodeUpdate" to { payload ->
            FlroneProfiles.updateNode(
                payload.requireLong("id"),
                payload["name"] as? String,
                payload["content"] as? String,
                stripUnsupported = payload["stripUnsupported"] == true,
            )
        },
        "nodeDelete" to { payload ->
            FlroneProfiles.deleteNode(payload.requireLong("id"))
            null
        },
        "nodeTuningInfo" to { payload -> FlroneNodeTuning.info(payload.requireLong("id")) },
        "nodeTuningSave" to { payload ->
            FlroneNodeTuning.save(payload.requireLong("id"), payload.valueMap("value"))
        },

        // --- auto selector ---------------------------------------------------
        // The editor's document ops (info/save/pin/create) are Dart-owned now
        // (S7, ProfileDocumentService): the selector row is the same
        // `profiles.json` Dart writes. Only the runtime shadow stays here —
        // the live status, the pin notice and a recheck request.
        "autoSelectorStatus" to { _ -> FlroneProfiles.autoSelectorStatus() },
        "autoSelectorRuntimePin" to { payload ->
            FlroneProfiles.autoSelectorRuntimePin(payload.requireLong("memberId"))
            null
        },
        "autoSelectorRecheck" to { _ ->
            FlroneProfiles.autoSelectorRecheck()
            null
        },
    )

    /** The ops this boundary answers; the duty audit compares it with Dart. */
    val names: Set<String> get() = handlers.keys

    /**
     * Ops whose Kotlin body persists rows through `DartProfileWriter`. The
     * Dart document owner is the UI engine; make sure it is attached before
     * the body runs so a write cannot fall into the bridge-mode no-op.
     */
    private val documentWriteOps: Set<String> = setOf(
        "save", "update", "delete",
        "nodeCreate", "nodeCreateBatch", "nodeUpdate", "nodeDelete", "nodeTuningSave",
    )

    /**
     * Ops whose Kotlin body crosses the synchronous Go `Core.runAction` JNI.
     * They must not run on the platform thread that dispatched the channel call:
     * `profileMerge` parses and re-serialises whole sing-box documents (hundreds
     * of outbounds) inside the kernel. The dispatcher switch lives here, at the
     * duty boundary, so every caller — the UI channel and the service-side duty
     * invoker — gets the same guarantee without changing reply threading.
     */
    private val blockingJniOps: Set<String> = setOf("profileMerge")

    /**
     * Runs [op] against [payload]. An unknown op fails loudly: a typo on the
     * Dart side must not look like "nothing to do".
     */
    suspend fun invoke(op: String, payload: Map<String, Any?>): Any? {
        val handler = handlers[op] ?: error("unknown profile platform duty: $op")
        if (op in documentWriteOps && !DocumentOwnerGate.beforeWrite()) {
            error("profiles document owner is unavailable: $op")
        }
        // One coroutine per channel call, so switching dispatcher here does not
        // reorder that call's answer relative to its own payload; the channel
        // still replies on its own dispatcher.
        return if (op in blockingJniOps) withContext(Dispatchers.IO) { handler(payload) } else handler(payload)
    }
}

// Payload readers. The Dart side sends JSON maps, so a number arrives as
// Int/Long/Double depending on the platform channel codec.

private fun Map<String, Any?>.requireLong(key: String): Long =
    (this[key] as? Number)?.toLong() ?: error("Missing $key")

private fun Map<String, Any?>.string(key: String): String =
    this[key] as? String ?: ""

/** A JSON number array as Longs; a missing or non-array key is empty. */
private fun Map<String, Any?>.longList(key: String): List<Long> =
    (this[key] as? List<*>)?.map { (it as? Number)?.toLong() ?: 0L } ?: emptyList()

/**
 * The old arms read `value` with a fallback to the whole argument map, because
 * the Dart facade sent the value at the top level for the "form save" calls.
 * Keep that tolerance: [payload] itself is the value document in that case.
 */
private fun Map<String, Any?>.valueMap(key: String): Map<String, Any?> {
    val value = this[key] as? Map<*, *> ?: return this
    return value.entries.associate { it.key.toString() to it.value }
}
