package io.flrone.flutter

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flrone.bridge.DartProfileStore
import io.flrone.bridge.EventPump
import io.flrone.bridge.FlroneBridge
import io.flrone.bridge.FlroneImports
import io.flrone.bridge.FlroneProfiles
import io.flrone.bridge.FlroneRoomSnapshot
import io.flrone.bridge.HostFactsStore
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.DnsServerHistory
import io.nekohasekai.sagernet.database.GroupRepo
import io.nekohasekai.sagernet.database.RouteRepo
import moe.matsuri.nb4a.utils.LogRedactor
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * The backup, document and profile-file half of the `io.flrone/box` channel.
 *
 * The Room data plane is gone (ADR 0006): these handlers only move the JSON
 * documents and the staged container bytes between the SAF pickers, Dart and
 * the Go builder. They are extension functions on [FlronePlatformBridge] so
 * the dispatch table stays in the bridge while the validation-heavy bodies
 * live here.
 */

internal fun FlronePlatformBridge.handleFilesOpen(call: MethodCall, result: MethodChannel.Result) {
    val uri = call.argument<String>("uri").orEmpty()
    result.respond { FlroneProfiles.decodeFile(uri) }
}

internal fun FlronePlatformBridge.handleFilesPickProfile(call: MethodCall, result: MethodChannel.Result) {
    result.respond { importFile(activity) }
}

internal fun FlronePlatformBridge.handleDnsSuggestions(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        mapOf(
            "remote" to DnsServerHistory.remoteSuggestions(),
            "direct" to DnsServerHistory.directSuggestions(),
        )
    }
}

internal fun FlronePlatformBridge.handleRoutePresets(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        mapOf(
            "presets" to RouteRepo.presets()
                .map { (name, text) -> mapOf("name" to name, "json" to text) },
        )
    }
}

internal fun FlronePlatformBridge.handleDocumentPath(call: MethodCall, result: MethodChannel.Result) {
    result.respond {
        val dir = DartProfileStore.directory
            ?: throw IllegalStateException("documents directory is not mounted")
        mapOf(
            "directory" to dir.absolutePath,
            "defaultGroupName" to GroupRepo.defaultGroupName(),
        )
    }
}

internal fun FlronePlatformBridge.handleBackupOpen(call: MethodCall, result: MethodChannel.Result) {
    result.respond { openBackupDocument(activity) }
}

internal fun FlronePlatformBridge.handleApplyBackupUi(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        // KB-14: a malformed payload must fail loudly. The old `?: emptyMap()`
        // wrote nothing, still emitted the state events and answered success —
        // "Restore complete" with no UI preferences restored. Dart sends `ui` on
        // both restore paths (dashboard_api.dart applyBackupUi).
        val ui = call.mapArgument("ui")
            ?: invalidArgument("data.applyBackupUi requires ui as a map")
        (ui["preferences"] as? Map<*, *>)?.let {
            uiStore.writePreferencesSync(it.mapKeys { (key, _) -> key.toString() })
        }
        // No `ui["settings"]` write: that was the retirement-time overlay, and
        // the real settings document is restored by `settings.restore`.
        // State lane: a restore replaces the document wholesale and nothing
        // re-reads them afterwards, so a lost push leaves the screens on the
        // pre-restore values until the app is restarted.
        emit("preferences", uiStore.readPreferences(), EventPump.Lane.STATE)
        emit("settings", settingsWire(), EventPump.Lane.STATE)
        null
    }
}

internal fun FlronePlatformBridge.handleDocumentSave(call: MethodCall, result: MethodChannel.Result) {
    val name = call.argument<String>("name").orEmpty()
    val content = call.argument<String>("content").orEmpty()
    // Log exports carry credentials (URLs, keys); the native export always redacts
    // (LogExport.build with redact = true), and so must anything that asks for it here.
    val redact = call.argument<Boolean>("redact") == true
    result.respond {
        val text = withContext(Dispatchers.IO) {
            if (!redact) content else {
                // S-09: native log exports hide destinations by default.
                val redactor = LogRedactor(hideDestinations = true)
                content.lineSequence().joinToString("\n", transform = redactor::redact)
            }
        }
        saveDocument(activity, name, text)
    }
}

internal fun FlronePlatformBridge.handleTextRedact(call: MethodCall, result: MethodChannel.Result) {
    val content = call.argument<String>("content").orEmpty()
    result.respond {
        withContext(Dispatchers.IO) {
            val redactor = LogRedactor(hideDestinations = true)
            content.lineSequence().joinToString("\n", transform = redactor::redact)
        }
    }
}

internal fun FlronePlatformBridge.handleShareText(call: MethodCall, result: MethodChannel.Result) {
    val content = call.argument<String>("content").orEmpty()
    result.respond { shareText(activity, content) }
}

internal fun FlronePlatformBridge.handleConfigCheck(call: MethodCall, result: MethodChannel.Result) {
    result.respond { checkConfig(call.argument<String>("content").orEmpty()) }
}

internal fun FlronePlatformBridge.handleDataPath(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        // ADR 0002 phase 3c: the kernel owns the route documents and writes
        // them under its base path, which the host sets to filesDir in
        // CoreRuntime.setup. This side only reads, so the two must name the
        // same directory.
        val documentsDir = java.io.File(activity.filesDir, "documents")
        // ADR 0006 stage C1: the settings/markers documents live in the same
        // directory. The mount is NOT here (stage C2): SagerNet.onCreate names
        // it in every process, so a service that starts before any Dart engine
        // reads the same store.
        // ADR 0005 final stage: the same directory holds the Dart-owned
        // profiles.json. Set the read view here so the first config.build after
        // ready sees the document.
        DartProfileStore.directory = documentsDir
        // ADR 0005 phase 3: the rule-set picker reads srslist.h in pure Dart
        // from filesDir/routeprofiles. Materialize the APK's bundled catalog
        // first — the runtime copy is missing on a fresh install and stale
        // after an update, and the Dart reader has no asset access.
        RouteRepo.ensureCatalog()
        // ADR 0005 phase 4: the backup write path is Dart-owned. These are the
        // facts Dart cannot derive (app version, this device's id/name for the
        // THRN meta, the localised default group name, and the preferences
        // document the envelope embeds). Read-only; the `data.applyBackupUi`
        // handler is the only writer, and the WebDAV credential is stripped by
        // the caller.
        mapOf(
            "filesDir" to activity.filesDir.absolutePath,
            "documentsDir" to documentsDir.absolutePath,
            "appVersion" to BuildConfig.VERSION_NAME,
            "deviceId" to DataStore.deviceId,
            "deviceName" to DataStore.effectiveDeviceName(),
            "defaultGroupName" to GroupRepo.defaultGroupName(),
            "backupUi" to mapOf(
                "preferences" to uiStore.readPreferencesForBackup(),
            ),
        )
    }
}

internal fun FlronePlatformBridge.handleDataProfilesView(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        val groups = runCatching { DartProfileStore.groups().size }
        val profiles = runCatching { DartProfileStore.profiles().size }
        mapOf(
            "directory" to (DartProfileStore.directory?.absolutePath ?: ""),
            "exists" to DartProfileStore.documentExists(),
            "groups" to groups.getOrDefault(-1),
            "profiles" to profiles.getOrDefault(-1),
            "error" to (groups.exceptionOrNull() ?: profiles.exceptionOrNull())
                ?.let { error ->
                    // The exception this read actually threw first;
                    // `lastError` is a global "most recent parse failure" and
                    // can describe an unrelated earlier read.
                    error.message?.takeIf { it.isNotEmpty() }
                        ?: DartProfileStore.lastError.orEmpty()
                }
                .orEmpty(),
        )
    }
}

internal fun FlronePlatformBridge.handleBackupContainer(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        @Suppress("UNCHECKED_CAST")
        val args = (call.arguments as? Map<String, Any?>).orEmpty()
        when (args["op"]) {
            "open" -> FlroneRoomSnapshot.openContainer(args)
            "close" -> {
                FlroneRoomSnapshot.closeContainer(args)
                null
            }
            "exec" -> FlroneRoomSnapshot.exec(args)
            "query" -> FlroneRoomSnapshot.query(args)
            // NO_WRAP on the encode: dart's base64Decode rejects DEFAULT's
            // 76-column newlines (decode below stays DEFAULT — it accepts either form).
            // The path is Dart's; the object confines it to the app's own storage
            // before anything is read or written (see
            // FlroneRoomSnapshot.confinedContainerFile).
            "readBytes" -> {
                val file = FlroneRoomSnapshot.confinedContainerFile(args["path"] as? String ?: "")
                // Bounded before the read: the whole file would otherwise be a byte
                // array and a base64 string on this process's heap at the same time.
                FlroneImports.requireFileCap(
                    file.length(), "The backup container is too large to read",
                )
                mapOf(
                    "bytes" to android.util.Base64.encodeToString(
                        file.readBytes(), android.util.Base64.NO_WRAP
                    )
                )
            }
            "writeBytes" -> {
                val file = FlroneRoomSnapshot.confinedContainerFile(args["path"] as? String ?: "")
                // KB-14: a missing/non-string `bytes` used to decode as "" —
                // Base64.decode("") returns an EMPTY array without throwing — and
                // then writeBytes(empty) truncated the staged container to zero
                // bytes and answered success. A malformed write must not destroy
                // the file.
                val encoded = args["bytes"] as? String
                    ?: invalidArgument("backup.container writeBytes requires bytes as a base64 string")
                val bytes = android.util.Base64.decode(encoded, android.util.Base64.DEFAULT)
                // The same bound on the way in: the decoded payload is the heap spike.
                FlroneImports.requireFileCap(
                    bytes.size.toLong(), "The backup container is too large to write",
                )
                file.writeBytes(bytes)
                null
            }
            else -> error("unknown backup.container op: ${args["op"]}")
        }
    }
}

internal fun FlronePlatformBridge.handleSettingsSnapshot(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo { FlroneRoomSnapshot.settingsSnapshot() }
}

internal fun FlronePlatformBridge.handleMarkersSnapshot(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo { FlroneRoomSnapshot.markersSnapshot() }
}

internal fun FlronePlatformBridge.handleSettingsRestore(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        // KB-14: a malformed call must fail loudly. The old `orEmpty()` turned
        // absent/non-map arguments into `{}`, and restoreSettings reads
        // `hasSettings` as false then — its "selection repair only" branch — so
        // a restore silently did nothing and still answered success. Dart always
        // sends a real map (room_snapshot_host.dart restoreSettings).
        @Suppress("UNCHECKED_CAST")
        val args = (call.arguments as? Map<String, Any?>)
            ?: invalidArgument("settings.restore arguments must be a map")
        if (!args.containsKey("hasSettings")) {
            invalidArgument("settings.restore requires hasSettings")
        }
        restoreSettingsAndPublish(args)
    }
}

internal fun FlronePlatformBridge.handleMarkersRestore(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        // KB-14: a malformed call must fail loudly. The old `orEmpty()` turned a
        // missing payload into `rows = null`, and tableRows(null) is an empty
        // list — so `replaceMarkers` wrote an empty markers document over the
        // live one and answered success. Dart always sends `rows`
        // (room_snapshot_host.dart restoreMarkers).
        @Suppress("UNCHECKED_CAST")
        val args = (call.arguments as? Map<String, Any?>)
            ?: invalidArgument("markers.restore arguments must be a map")
        if (!args.containsKey("rows")) invalidArgument("markers.restore requires rows")
        // The key's PRESENCE is not enough: tableRows answers an empty list for
        // anything that is not a staged table or a list of maps, so `rows: null`,
        // a string, or a list of non-maps still reached replaceMarkers(emptyList())
        // and wiped every marker.
        val rows = args["rows"]
        if (rows !is List<*> || rows.any { it !is Map<*, *> }) {
            invalidArgument("markers.restore rows must be a list of row objects")
        }
        FlroneRoomSnapshot.restoreMarkers(args)
        null
    }
}

internal fun FlronePlatformBridge.handleSettingsDocumentsSnapshot(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        FlroneRoomSnapshot.snapshotDocuments() + uiStore.uiDocSnapshot()
    }
}

internal fun FlronePlatformBridge.handleSettingsDocumentsRestore(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        // KB-14: a malformed call must fail loudly. The old `orEmpty()` let a
        // payload with no `settings`/`markers` key through, and restoreDocuments
        // treats a missing key exactly like an explicit null — which
        // SettingsJsonStore.restoreRaw turns into DELETING the live document.
        // One absent key destroyed both documents and still answered success. A
        // key that is PRESENT and null stays legal: it means "this document did
        // not exist before", which is how the rollback restores an
        // absent-before file (Dart always sends both keys; see
        // room_snapshot_host.dart restoreDocuments).
        val args = (call.arguments as? Map<String, Any?>)
            ?: invalidArgument("settings.documents.restore arguments must be a map")
        for (name in listOf("settings", "markers")) {
            if (!args.containsKey(name)) {
                invalidArgument("settings.documents.restore requires the $name key (null means it was absent)")
            }
        }
        val documents = FlroneRoomSnapshot.restoreDocuments(args)
        val result = uiStore.restoreUiDocSet(args)
        if (result.restored != null) {
            emit("preferences", result.restored, EventPump.Lane.STATE)
            emit("settings", settingsWire(), EventPump.Lane.STATE)
        }
        listOf(documents, result.note).filter { it.isNotEmpty() }.joinToString(" ")
    }
}

internal fun FlronePlatformBridge.handleDataDocuments(call: MethodCall, result: MethodChannel.Result) {
    result.respondIo {
        val dir = java.io.File(activity.filesDir, "documents")
        // ADR 0005 phase 3: the routing screen no longer takes the
        // `data.path` -> SQLite path, so establish the read-only view of the
        // Go-owned documents here (this runs on every attach, before any
        // config.build). DartProfileStore must name the same directory as
        // route_store.go's documentsDir or the config builder and the route
        // picker read a stale snapshot.
        DartProfileStore.directory = dir
        // SettingsJsonStore is already mounted here: SagerNet.onCreate names it
        // in every process (ADR 0006 stage C2), before any settings read in this one.
        HostFactsStore.directory = dir
        publishHostFacts(activity)
        null
    }
}
