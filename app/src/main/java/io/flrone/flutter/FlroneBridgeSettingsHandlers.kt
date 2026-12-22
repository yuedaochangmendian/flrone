package io.flrone.flutter

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.bridge.Apply
import io.flrone.bridge.EventPump
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneRoomSnapshot
import io.flrone.bridge.NOTIFICATION_LIVE_KEYS
import io.flrone.bridge.UI_ONLY_KEYS
import io.flrone.bridge.Settings as ThroneSettings
import io.nekohasekai.sagernet.SagerNet
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.DnsServerHistory

/**
 * The settings/preferences half of the `io.flrone/box` channel.
 *
 * Settings are one document (ADR 0005/0006): every write is one transaction and
 * the post-write wire is both the reply and the single `settings` event. The
 * bridge keeps the dispatch table and the shared state; the handlers and the
 * wire readers live here so the channel class does not grow another 300 lines
 * of settings logic.
 */

internal fun FlronePlatformBridge.handlePreferencesSet(call: MethodCall, result: MethodChannel.Result) {
    // KB-14: a malformed value must fail loudly; the old `orEmpty()`
    // wrote an empty document and answered success.
    val values = call.mapArgument("value") ?: invalidArgument("value must be a map")
    result.respondIo { uiStore.writePreferences(values) }
}

internal fun FlronePlatformBridge.handleSettingsSet(call: MethodCall, result: MethodChannel.Result) {
    val key = call.argument<String>("key") ?: invalidArgument("Missing key")
    if (key in UI_ONLY_KEYS) invalidArgument("UI-only setting must not cross the channel: $key")
    // Single authority: a key the schema does not know has nowhere to go now
    // that the SharedPreferences overlay is retired. Fail loudly instead of
    // resurrecting a second store for it.
    if (!ThroneSettings.has(key)) invalidArgument("unknown setting key: $key")
    // KB-14: `value` must be PRESENT. It used to be read as a
    // nullable Any and handed straight to the setters, which
    // coerce a null their own way — a boolean became `false`, text
    // became "", serviceMode became VPN, perAppList became an
    // empty list — so a malformed call silently flipped
    // security-relevant switches and still answered success.
    // `null` is a legitimate value for some keys, so only an
    // ABSENT key is refused.
    if (!call.hasArgument("value")) invalidArgument("settings.set requires value")
    val value = call.argument<Any>("value")
    // applySettings rewrites the settings document and settingsWire re-reads it: both
    // are disk work. reloadService only posts a broadcast, so it is safe here too.
    result.respondIo {
        val answer = applyAndAnswerSettings(mapOf(key to value))
        when {
            // A tunnel-shape write needs a new descriptor, not just a core rebuild.
            answer.apply == Apply.TunnelRestart -> KernelServiceActions.restartTunnel()
            // A Reload-level write applies itself: the user asked for settings
            // changes to take effect without a manual Apply badge. AppRestart
            // keys fall through and apply on the next process start.
            answer.apply == Apply.Reload && DataStore.serviceState.canStop -> {
                SagerNet.reloadService()
                FlroneBridge.routeMoved()
            }
            key in NOTIFICATION_LIVE_KEYS && DataStore.serviceState.canStop -> {
                // The General page promises these apply on the next notification
                // update without a restart — push them to the live notification.
                KernelServiceActions.applyNotificationSettings()
            }
        }
        answer.wire
    }
}

internal fun FlronePlatformBridge.handleSettingsPatch(call: MethodCall, result: MethodChannel.Result) {
    // KB-14: a malformed value must fail loudly; the old `orEmpty()`
    // merged an empty patch and answered success.
    val values = call.mapArgument("value") ?: invalidArgument("value must be a map")
    val overlay = values.keys.filter { it in UI_ONLY_KEYS }
    if (overlay.isNotEmpty()) {
        invalidArgument("UI-only settings must not cross the channel: $overlay")
    }
    // Single authority: every key must be a Throne setting. The whole patch
    // is then one document transaction inside applyAndAnswerSettings.
    for (key in values.keys) {
        if (!ThroneSettings.has(key)) invalidArgument("unknown setting key: $key")
    }
    result.respondIo {
        val answer = applyAndAnswerSettings(values)
        // Both Reload and TunnelRestart must be triggered here: AccessPage
        // saves through settings.patch, and the old patch arm only pushed
        // notification settings, so nothing rebuilt the running core.
        when {
            answer.apply == Apply.TunnelRestart -> KernelServiceActions.restartTunnel()
            answer.apply == Apply.Reload && DataStore.serviceState.canStop -> {
                SagerNet.reloadService()
                FlroneBridge.routeMoved()
            }
            values.keys.any { it in NOTIFICATION_LIVE_KEYS } && DataStore.serviceState.canStop -> {
                KernelServiceActions.applyNotificationSettings()
            }
        }
        answer.wire
    }
}

internal fun FlronePlatformBridge.handleSettingsReset(call: MethodCall, result: MethodChannel.Result) {
    // KB-14: an absent `keys` argument is malformed and must fail
    // loudly. The old `orEmpty()` made it an empty list, and an
    // empty list is the caller's deliberate "reset everything" —
    // so a malformed call silently reset every setting. An EMPTY
    // list stays legal (Dart sends it for "all"); a list holding a
    // non-string is malformed too, because filterIsInstance would
    // drop it and shrink the reset to the remaining keys.
    val rawKeys = call.argument<List<Any?>>("keys")
        ?: invalidArgument("settings.reset requires keys (an empty list resets every key)")
    val keys = rawKeys.map {
        it as? String ?: invalidArgument("settings.reset keys must be strings")
    }
    result.respondIo {
        // One transaction: an empty list still resets every key, and an explicit
        // list resets just those, but both commit in a single document write.
        val need = ThroneSettings.resetAll(if (keys.isEmpty()) ThroneSettings.allKeys() else keys)
            ?: Apply.None
        // On demand only: a reset that changed nothing leaves the running core alone,
        // a Reload rebuilds its config, a tunnel-shape reset re-establishes it,
        // and AppRestart raises the badge only a process restart clears.
        when {
            need == Apply.AppRestart -> {
                restartPending = true
                emit("applyRequired", "Restart")
            }
            need == Apply.TunnelRestart && DataStore.serviceState.canStop -> {
                KernelServiceActions.restartTunnel()
            }
            need == Apply.Reload && DataStore.serviceState.canStop -> {
                SagerNet.reloadService()
                FlroneBridge.routeMoved()
            }
        }
        // reset() writes through ThroneSettings, not applySettings, so this arm
        // still pushes the event itself — once, and answers with the same map.
        // State lane: it is the one push of the reset, not a repeat of a poll.
        // A reset that touched a live notification key (the high-priority
        // channel or the buttons) applies to the running service now, not on
        // the next reconnect — the same promise settings.set keeps.
        val notificationReset = keys.isEmpty() ||
            keys.any { it in NOTIFICATION_LIVE_KEYS }
        if (notificationReset && DataStore.serviceState.canStop) {
            KernelServiceActions.applyNotificationSettings()
        }
        publishSettings()
    }
}

/**
 * The settings map, from one authority: [ThroneSettings.read] plus the derived/read-only
 * keys. ADR 0005 phase 2: the UI-only overlay keys ([UI_ONLY_KEYS]) are Dart-owned and
 * layered on top by the UI on every read, so the host does not carry them as authority.
 * The old SharedPreferences overlay under `flrone_ui["settings"]` is retired — it is not
 * read here, so a stale overlay value can never shadow a native setting; unknown keys
 * written through the old channel were folded into the document once at startup
 * ([migrateSettingsOverlay]) and then dropped. This wire is sent on `ready` and on every
 * `settings` event — there is no `settings.get` channel any more.
 */
internal fun FlronePlatformBridge.settingsWire(): Map<String, Any?> {
    val result = LinkedHashMap<String, Any?>()
    result.putAll(ThroneSettings.read())
    result["fontSize"] = 0
    result["perAppManaged"] = false
    result["perAppManagedList"] = emptyList<String>()
    result["batteryExempt"] = batteryExempt(activity)
    return result
}

/**
 * Folds the retired SharedPreferences overlay into the settings document exactly once.
 *
 * Old installs may still carry `flrone_ui["settings"]`: `settings.set`/`settings.patch`
 * used to write a key the schema did not know into that second store. A key that is now
 * part of the schema is promoted into the document — but only when the document does not
 * already store it, so a live value wins over the stale overlay — and keys the schema
 * still does not know were only ever echoed back to Dart, so they are dropped. The overlay
 * is then cleared, which makes the fold idempotent and cheap: an empty overlay (the normal
 * state after the first start) costs one read and nothing else.
 */
internal fun FlronePlatformBridge.migrateSettingsOverlay() {
    val overlay = uiStore.readMap(FlroneUiStore.SETTINGS_KEY)
    if (overlay.isEmpty()) return
    val known = LinkedHashMap<String, Any?>()
    for ((key, value) in overlay) {
        if (ThroneSettings.has(key)) known[key] = value
    }
    ThroneSettings.foldOverlay(known)
    uiStore.writeMapSync(FlroneUiStore.SETTINGS_KEY, emptyMap())
}

/**
 * Applies [values] to the one settings document as ONE transaction and returns the heaviest
 * follow-up action. Unknown keys never reach a second store: the callers reject them, and
 * anything that still slips through is dropped by [ThroneSettings.setAll].
 *
 * A key that only applies on a process restart is remembered in [restartPending] so `ready`
 * can tell the UI to show the badge; a typed DNS server joins its suggestion list
 * (RouteProfileActivity's save does the same).
 */
private fun FlronePlatformBridge.applySettings(values: Map<String, Any?>): Apply {
    val apply = ThroneSettings.setAll(values) ?: Apply.None
    if (apply == Apply.AppRestart) restartPending = true
    values.forEach { (key, value) ->
        when (key) {
            "remoteDns" -> (value as? String)?.let(DnsServerHistory::rememberRemote)
            "directDns" -> (value as? String)?.let(DnsServerHistory::rememberDirect)
        }
    }
    return apply
}

/**
 * One settings write plus the single read that answers both the caller and every other
 * listener: the map is computed once and both emitted and returned (previously
 * `applySettings` emitted one read and each caller read again, i.e. two full 158-key
 * passes per save). [SettingsAnswer.apply] is the same decision the write made, so the
 * caller acts on it instead of recomputing it from the keys.
 */
private fun FlronePlatformBridge.applyAndAnswerSettings(values: Map<String, Any?>): SettingsAnswer {
    val apply = applySettings(values)
    return SettingsAnswer(apply, publishSettings())
}

private data class SettingsAnswer(val apply: Apply, val wire: Map<String, Any?>)

/**
 * A restore's `settings.restore` is a whole-document replacement. `data.applyBackupUi`
 * pushes the same event for a full-scope restore, but a profiles/routes/settings-scope
 * restore does not call it — without this push the UI kept the pre-restore settings until
 * a restart. Delegates to [restoreAndPublishSettings] so the ordering is JVM-testable.
 */
internal fun FlronePlatformBridge.restoreSettingsAndPublish(args: Map<String, Any?>): Map<String, Any?> =
    restoreAndPublishSettings(
        restore = { FlroneRoomSnapshot.restoreSettings(args) },
        wire = { settingsWire() },
        publish = { wire -> emit("settings", wire, EventPump.Lane.STATE) },
    )

internal fun FlronePlatformBridge.publishSettings(): Map<String, Any?> {
    val wire = settingsWire()
    // State lane: the settings document is a whole snapshot, and a listener that misses
    // it keeps rendering the pre-write values with no correction on the way.
    emit("settings", wire, EventPump.Lane.STATE)
    return wire
}
