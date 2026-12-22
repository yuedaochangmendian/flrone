package io.flrone.flutter

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Debug
import android.os.PowerManager
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.core.net.toUri
import androidx.fragment.app.FragmentActivity
import io.flrone.bridge.FlroneBackup
import io.flrone.bridge.FlroneEgress
import io.flrone.bridge.FlroneImports
import io.flrone.bridge.FlroneProfiles
import io.flrone.bridge.HostFactsStore
import io.nekohasekai.sagernet.BuildConfig
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.R
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsRegistry
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.ui.json.engine.JsonTree
import io.nekohasekai.sagernet.ui.json.engine.JsonType
import io.nekohasekai.sagernet.update.UpdateChecker
import io.nekohasekai.sagernet.update.UpdateManager
import io.nekohasekai.sagernet.update.UpdateVerifier
import io.nekohasekai.sagernet.utils.BatteryOptimizations
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.net.NetworkInterface

/**
 * Stateless platform operations the B-box bridge answers with.
 *
 * These used to be private members of [FlronePlatformBridge]; none of them
 * touch the bridge's fields, so they live here as top-level functions and the
 * channel handlers can stay thin delegates. Helpers that must emit events or
 * hold a job stay on the bridge and live in the handler files.
 */

/** The memory panel's wire payload: Android's own PSS accounting plus the ART heap counters. */
internal fun memoryWire(): Map<String, Any?> {
    val runtime = Runtime.getRuntime()
    val heapUsed = runtime.totalMemory() - runtime.freeMemory()
    val info = Debug.MemoryInfo()
    Debug.getMemoryInfo(info)
    fun kb(value: Int) = value.toLong() * 1024
    return mapOf(
        "total" to runtime.maxMemory(),
        "app" to kb(info.dalvikPss),
        "core" to kb(info.nativePss),
        "other" to kb(info.otherPss),
        "rss" to kb(info.totalPss),
        "running" to DataStore.serviceState.connected,
        "remote" to false,
        "heapInuse" to heapUsed,
        "heapIdle" to (runtime.totalMemory() - heapUsed),
    )
}

/** The status card's exit-IP probe, over the mixed inbound or the phone's own connection. */
internal suspend fun egressWire(force: Boolean = false): Map<String, Any?> = withContext(Dispatchers.IO) {
    // The probe reaches the internet through the mixed inbound, which nothing answers until the core is up. Rather
    // than leaving the card blank while stopped, ask over the phone's own connection: the answer is the address
    // this device appears as without the tunnel, and `direct` tells the screen which of the two it is looking at.
    // A connected session with no mixed inbound (disabled in VPN mode, no port) has no route at all: the probe
    // fails and the error reaches the card. It must not answer over the device network, because `direct: false`
    // would then present the phone's own address as the tunnel's exit.
    val direct = !DataStore.serviceState.connected
    val cachedAt = FlroneEgress.cachedAt(direct)
    var failure: String? = null
    // A forced tap joins an in-flight probe instead of cancelling and starting a
    // second race (see EgressProbeGate); a double tap therefore costs one check.
    val info = FlroneEgress.probe(force = force, direct = direct) { failure = it }
    val checkedAt = FlroneEgress.cachedAt(direct)
    // `failure` is a mutable capture, so narrowing it into a local (rather than `!!` on the
    // var) stays correct if `onError` ever becomes asynchronous.
    val forcedFailure = if (force && checkedAt == cachedAt) failure else null
    if (forcedFailure != null) error(forcedFailure)
    if (info.isEmpty) error(failure ?: "Unreachable")
    if (force) FlroneEgress.touch(direct)
    val reportedAt = FlroneEgress.cachedAt(direct)
    // "Look up exit country" (General → Exit detection) turns the country
    // off at the card, not at the probe: the address and ISP still come
    // from the same answer, only the country fields are withheld. Without
    // this the toggle was stored and never read.
    val countryOn = DataStore.exitCountryLookup
    // Bettbox's normalization: a domestic provider labels a Hong Kong, Macau or Taiwan
    // address CN (or supplies only the region text), so the flag and country row derive
    // the real region before the card sees them.
    val countryCode = FlroneEgress.normalizeCountryCode(
        info.country,
        info.countryName,
        info.region,
    )
    val countryName = FlroneEgress.normalizeCountry(
        info.countryName,
        countryCode,
        info.region,
    )
    // S7: the route version this answer belongs to, read after the probe finished. A route
    // that moved while the request was in flight (a proxy switch, a mode change, a reload)
    // stamps a newer version here than the one the card started under, so the card discards
    // this address instead of painting the old exit under the new selection.
    val routeVersion = io.flrone.bridge.FlroneBridge.routeVersion()
    mapOf(
        "ip" to info.ip,
        "country" to countryCode.takeIf { countryOn && it.isNotEmpty() },
        "countryName" to countryName?.takeIf { countryOn },
        "region" to info.region,
        "city" to info.city,
        "isp" to info.isp,
        "organization" to info.organization,
        "asn" to info.asn,
        "type" to info.type,
        // Honest by construction: the probe only fills this slot over the mixed inbound, so a cached answer from
        // an earlier connected session is not shown as a direct one, and a failed tunnel probe never lands here.
        "direct" to direct,
        "ipSource" to (info.source?.substringAfter("://")?.substringBefore('/') ?: "ip-api.com"),
        // A fresh probe carries the moment it was measured; a normal cache hit keeps that
        // honest time, while a forced failure above never reaches this wire at all.
        "checkedAt" to (reportedAt.takeIf { it > 0 } ?: System.currentTimeMillis()),
        "routeVersion" to routeVersion,
    )
}

/** Whether the running service answers on the LAN. */
internal fun lanWire(): Map<String, Any?> {
    val shared = isSharedInbound()
    val port = DataStore.inboundSocksPort
    val addresses = lanAddresses()
    val endpoints = if (shared && DataStore.serviceState.connected) {
        addresses.map { "$it:$port" }
    } else {
        emptyList()
    }
    return mapOf(
        "addresses" to addresses,
        "canToggle" to true,
        "running" to (shared && DataStore.serviceState.connected),
        "enabled" to shared,
        "profileId" to (io.flrone.bridge.FlroneBridge.catalog.selectedGroupId.takeIf { it > 0 } ?: -1),
        "revision" to io.flrone.bridge.LanRevision.current(port, DataStore.inboundAddress),
        "stamp" to io.flrone.bridge.LanRevision.current(port, DataStore.inboundAddress),
        "error" to null,
        "bindings" to listOf(
            mapOf(
                "tag" to "mixed",
                "type" to "mixed",
                "tls" to false,
                "authentication" to false,
                "port" to port,
                "endpoints" to endpoints,
                "lan" to shared,
            )
        ),
        "activeBindings" to if (endpoints.isEmpty()) emptyList<Map<String, Any?>>() else listOf(
            mapOf("tag" to "mixed", "type" to "mixed", "port" to port, "endpoints" to endpoints, "lan" to true)
        ),
    )
}

internal fun isSharedInbound(): Boolean {
    val address = DataStore.inboundAddress
    return address.isNotBlank() && address != SettingsRegistry.LOOPBACK_ADDRESS && address != "127.0.0.1" && address != "::1"
}

internal fun lanAddresses(): List<String> = runCatching {
    NetworkInterface.getNetworkInterfaces().toList()
        .filter { it.isUp && !it.isLoopback }
        .flatMap { it.inetAddresses.toList() }
        .filter { !it.isLoopbackAddress && it.hostAddress?.contains(':') != true }
        .mapNotNull { it.hostAddress }
}.getOrDefault(emptyList())

/** Saves a text document through the system create-document picker. */
internal suspend fun saveDocument(activity: FragmentActivity, name: String, content: String): Boolean? {
    val host = activity as? FlroneActivity ?: return false
    val mime = when {
        name.endsWith(".json", ignoreCase = true) -> "application/json"
        name.endsWith(".log", ignoreCase = true) -> "text/plain"
        else -> "application/octet-stream"
    }
    val uri = host.pickSaveTarget(name, mime) ?: return null
    return withContext(Dispatchers.IO) {
        runCatching {
            // A null stream means nothing was written; reporting success here would let the
            // UI confirm an export that did not happen. The output stream is closed by `use`.
            host.contentResolver.openOutputStream(uri)?.use { output ->
                output.write(content.toByteArray(Charsets.UTF_8))
                true
            } ?: error("cannot open $uri")
        }.onFailure { io.nekohasekai.sagernet.ktx.Logs.w(it) }.getOrDefault(false)
    }
}

internal suspend fun shareText(activity: FragmentActivity, content: String): Boolean {
    if (content.isBlank()) return false
    return runCatching {
        activity.startActivity(
            Intent.createChooser(
                Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, content),
                null,
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    }.onFailure { io.nekohasekai.sagernet.ktx.Logs.w(it) }.getOrDefault(false)
}

/** Opens a picked `.thrbackup`/JSON backup or stages it for the Dart restore flow. */
internal suspend fun openBackupDocument(activity: FragmentActivity): Map<String, Any?>? {
    val host = activity as? FlroneActivity ?: error("The file picker is unavailable")
    val uri = host.pickDocument() ?: return null
    // S-07: the picker's content URI is streamed into a private container
    // file, never buffered whole. THRN containers reach Dart by path
    // (`thrPath`); a non-container is read as text under the smaller cap.
    return withContext(Dispatchers.IO) {
        val container = FlroneBackup.newContainerFile()
        var handedOver = false
        try {
            val size = host.contentResolver.openInputStream(uri)?.use {
                FlroneImports.copyCapped(
                    it,
                    container,
                    FlroneImports.MAX_BACKUP_BYTES,
                    "The backup is too large to open",
                )
            } ?: error("The selected file cannot be read")
            if (FlroneBackup.hasMagic(container)) {
                val envelope = FlroneBackup.stageFileBlocking(container)
                    ?: error("This is not a Throne backup")
                // Dart owns the container file from here: restore deletes it
                // on success and on failure, and the TTL prune catches a
                // confirmation the user abandoned.
                handedOver = true
                envelope
            } else {
                FlroneImports.requireTextCap(size.toInt(), "The file is too large to import")
                val text = container.readText(Charsets.UTF_8)
                FlroneBackup.openJson(text) ?: error("This is not a Throne backup")
            }
        } finally {
            if (!handedOver) runCatching { container.delete() }
        }
    }
}

/** A picked file becomes the same draft a pasted link becomes, so both open the same editor. */
internal suspend fun importFile(activity: FragmentActivity): Map<String, Any?>? {
    val host = activity as? FlroneActivity ?: return null
    val uri = host.pickDocument() ?: return null
    val text = withContext(Dispatchers.IO) {
        // A read failure stays "nothing chosen" (the old behaviour); a cap breach is a
        // diagnosable refusal and is reported instead of silently swallowed.
        runCatching {
            host.contentResolver.openInputStream(uri)?.use {
                String(
                    FlroneImports.readCapped(it, FlroneImports.MAX_IMPORT_BYTES, "The file is too large to import"),
                    Charsets.UTF_8,
                )
            }
        }.getOrElse { error -> if (error is FlroneImports.TooLarge) throw error else null }.orEmpty()
    }
    if (text.isBlank()) return null
    return FlroneProfiles.decodeIntent(text.trim())
}

/** The document keys a group's configuration may carry; everything else is an app setting. */
private val CONFIG_KEYS = setOf("name", "url", "autoUpdate", "updateIntervalMinutes", "nodes")

/** "DNS, routing rules and log settings are app settings": the Throne split the document follows. */
private fun refuseForeignConfigKey(key: String): Nothing =
    error("\"$key\" is not part of the configuration; DNS, routing rules and log settings are app settings")

/**
 * The configuration is the group's manifest — name, url, autoUpdate, updateIntervalMinutes and its nodes.
 * DNS and routing live in the app settings as in Throne, so those keys are refused here instead of being
 * dropped by a save that only reads the manifest.
 */
internal suspend fun checkConfig(content: String): Any? = withContext(Dispatchers.IO) {
    val parsed = JsonTree.parse(content)
    val root = parsed.root ?: error(parsed.error.ifBlank { "Not valid JSON" })
    if (root.type != JsonType.Object) error("The configuration must be a JSON object")
    for (key in root.keys) if (key !in CONFIG_KEYS) refuseForeignConfigKey(key)
    root.member("name")?.takeIf { it.type != JsonType.String }?.let { error("\"name\" must be a string") }
    root.member("url")?.takeIf { it.type != JsonType.String }?.let { error("\"url\" must be a string") }
    root.member("autoUpdate")?.takeIf { it.type != JsonType.Bool }?.let { error("\"autoUpdate\" must be true or false") }
    root.member("updateIntervalMinutes")?.takeIf { it.type != JsonType.Number }?.let { error("\"updateIntervalMinutes\" must be a number") }
    root.member("nodes")?.takeIf { it.type != JsonType.Array }?.let { error("\"nodes\" must be an array") }
    null
}

/** The update offer, including the manifest facts Dart verifies before installing. */
internal suspend fun updatesWire(): Map<String, Any?> = withContext(Dispatchers.IO) {
    when (val result = UpdateChecker.check(app, withNotes = true)) {
        is UpdateChecker.Result.UpToDate -> mapOf(
            "available" to false,
            "version" to BuildConfig.VERSION_NAME,
            "hasMetadata" to true,
        )
        is UpdateChecker.Result.Available -> {
            val offer = result.offer
            mapOf(
                "available" to true,
                "version" to offer.versionName,
                "notes" to offer.notes,
                "notesZh" to offer.notesZh,
                "hasMetadata" to true,
                "downloadUrl" to offer.apk?.url,
                "url" to offer.release.htmlUrl,
                // The installable offer's manifest facts (throne-update.json, already parsed
                // by the checker): Dart downloads the APK and verifies it against this
                // digest before it may call updates.install. All null on a browser-only
                // offer, which stays download-in-browser.
                "sha256" to offer.expected?.sha256,
                "size" to offer.expected?.size,
                "apkName" to offer.expected?.name,
                "abi" to offer.abi,
                "updateDir" to UpdateManager.updateDirectory().absolutePath,
            )
        }
        is UpdateChecker.Result.Failed -> mapOf(
            "available" to false,
            "version" to BuildConfig.VERSION_NAME,
            "hasMetadata" to false,
        )
    }
}

/**
 * `updates.install`: the loop's last step. Dart has downloaded the APK into
 * [UpdateManager.updateDirectory] and verified its SHA-256 against the manifest digest the
 * checker sent on `updates.check`; this side does not take Dart's word for it — it validates
 * the path, re-derives the offer (a fresh manifest read, so the expected digest is the live
 * one), re-runs the full verifier (size, digest, package identity, version, signatures,
 * signer pin) and commits the PackageInstaller session. The session's own result — the
 * confirm dialog while the app is foreground, cancelled/failed notifications otherwise —
 * flows back through [UpdateManager.onInstallStatus].
 */
internal suspend fun updatesInstall(path: String?): Map<String, Any?> = withContext(Dispatchers.IO) {
    val file = UpdateManager.downloadedFile(
        UpdateManager.updateDirectory(),
        path ?: invalidArgument("Missing path"),
    )
    val offer = when (val result = UpdateChecker.check(app)) {
        is UpdateChecker.Result.Available -> result.offer.takeIf { it.installable }
            ?: error(app.getString(R.string.update_reason_no_manifest))
        is UpdateChecker.Result.UpToDate -> error(app.getString(R.string.update_up_to_date))
        is UpdateChecker.Result.Failed -> error(result.message)
    }
    UpdateVerifier.verify(app, file, offer)
    UpdateManager.installVerified(offer, file)
    mapOf("started" to true, "version" to offer.versionName)
}

/** Opens the vendor's battery-optimisation screen, falling back to the app details. */
// The general settings row intentionally opens the system exemption request; the
// app is a user-started VPN and asks only after an explicit tap.
@SuppressLint("BatteryLife")
internal fun openBatterySettings(activity: FragmentActivity) {
    runCatching {
        activity.startActivity(
            Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS)
                .setData("package:${app.packageName}".toUri())
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        )
    }.onFailure {
        runCatching {
            activity.startActivity(
                Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            )
        }.onFailure { io.nekohasekai.sagernet.ktx.Logs.w(it) }
    }
}

/** The vendor autostart screen (BatteryOptimizations falls back to app details). */
internal fun openAutostartSettings(activity: FragmentActivity) {
    runCatching {
        activity.startActivity(BatteryOptimizations.autostartIntent(app))
    }.onFailure {
        io.nekohasekai.sagernet.ktx.Logs.w("autostart screen refused: ${it.message}")
        openBatterySettings(activity)
    }
}

internal fun notificationPermissionState(): Map<String, Any?> {
    val granted = if (Build.VERSION.SDK_INT >= 33) {
        ContextCompat.checkSelfPermission(app, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
    } else true
    val enabled = NotificationManagerCompat.from(app).areNotificationsEnabled()
    return mapOf("granted" to granted, "enabled" to enabled, "sdk" to Build.VERSION.SDK_INT)
}

internal fun openNotificationSettings(activity: FragmentActivity) {
    runCatching {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                .putExtra(Settings.EXTRA_APP_PACKAGE, app.packageName)
        } else {
            // API 24-25 has no per-app notification-settings action; open the app details.
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS)
                .setData("package:${app.packageName}".toUri())
        }
        activity.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
    }.onFailure { io.nekohasekai.sagernet.ktx.Logs.w(it) }
}

/** The system HTTP proxy is written by the VPN service, so proxy-only mode cannot offer it. */
internal fun systemProxyAvailable(): Boolean =
    Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && DataStore.serviceMode == Key.MODE_VPN

internal fun batteryExempt(activity: FragmentActivity): Boolean = runCatching {
    val power = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
    power.isIgnoringBatteryOptimizations(activity.packageName)
}.getOrDefault(false)

/** Publishes host facts (batteryExempt) so Go's settingsWire can read them. */
internal fun publishHostFacts(activity: FragmentActivity) {
    HostFactsStore.writeHostFacts(mapOf("batteryExempt" to batteryExempt(activity)))
}
