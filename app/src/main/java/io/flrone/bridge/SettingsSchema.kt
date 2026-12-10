package io.flrone.bridge

import android.content.Context
import android.os.PowerManager
import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.ktx.app
import io.nekohasekai.sagernet.bg.ServiceNotification
import io.nekohasekai.sagernet.database.DataStore
import io.nekohasekai.sagernet.database.SettingsRegistry
import kotlin.math.absoluteValue

/**
 * What has to happen after a write.
 *
 * Unlike the native Throne screens this runs head-less, so the three native levels are split here:
 * None          — takes effect immediately.
 * Reload        — the running core rebuilds its config (`Action.RELOAD`).
 * TunnelRestart — the Android tunnel must be re-established: the core rebuild alone
 *                 cannot change an already established VpnService's allowed/disallowed
 *                 app list or its link properties (MTU, CIDRs, routes).
 * AppRestart    — only the process restart picks it up (log buffer).
 */
enum class Apply { None, Reload, TunnelRestart, AppRestart }

class Entry(
    val bridgeKey: String,
    val apply: Apply = Apply.None,
    /** Restartable while running through `settings.set {"restart":true}`, like the three automatic ones upstream. */
    val autoRestartable: Boolean = false,
    val get: () -> Any?,
    val set: (Any?) -> Unit,
)

// Each helper comes in the shapes the entry list actually uses: with and without an apply level.
// One function with defaults would not do, because Kotlin fills positional arguments in order and
// never skips an optional one in the middle — `boolEntry(key, Apply.Reload, { get }, { set })` would
// hand the getter to `autoRestartable`.

private fun boolEntry(bridgeKey: String, get: () -> Boolean, set: (Boolean) -> Unit) =
    Entry(bridgeKey, Apply.None, false, { get() }, { set(it == true) })

private fun boolEntry(bridgeKey: String, apply: Apply, get: () -> Boolean, set: (Boolean) -> Unit) =
    Entry(bridgeKey, apply, false, { get() }, { set(it == true) })

private fun boolEntry(
    bridgeKey: String,
    apply: Apply,
    autoRestartable: Boolean,
    get: () -> Boolean,
    set: (Boolean) -> Unit,
) = Entry(bridgeKey, apply, autoRestartable, { get() }, { set(it == true) })

private fun intEntry(bridgeKey: String, get: () -> Int, set: (Int) -> Unit) =
    intEntry(bridgeKey, Apply.None, get, set)

private fun intEntry(
    bridgeKey: String,
    apply: Apply,
    get: () -> Int,
    set: (Int) -> Unit,
) = Entry(bridgeKey, apply, false, { get() }, {
    val value = when (it) {
        is Int -> it
        is Long -> it.toInt()
        is Double -> it.toInt()
        is String -> it.toIntOrNull() ?: return@Entry
        else -> return@Entry
    }
    set(value)
})

private fun textEntry(bridgeKey: String, get: () -> String, set: (String) -> Unit) =
    textEntry(bridgeKey, Apply.None, get, set)

private fun textEntry(
    bridgeKey: String,
    apply: Apply,
    get: () -> String,
    set: (String) -> Unit,
) = Entry(bridgeKey, apply, false, { get() }, { set(it?.toString() ?: "") })

/** A list stored as newline-separated text upstream; the UI edits it as a list of lines. */
private fun listEntry(bridgeKey: String, apply: Apply, get: () -> List<String>, set: (List<String>) -> Unit) =
    Entry(bridgeKey, apply, false, { get() }, {
        val lines = when (it) {
            is List<*> -> it.filterIsInstance<String>()
            is String -> it.lineSequence().toList()
            else -> return@Entry
        }
        set(lines.map(String::trim).filter(String::isNotEmpty))
    })

/** signed-coded minutes: negative = off. Exposed as an enabled flag plus a positive minutes value. */
private val Int.hoursPair get() = Pair(this > 0, this.absoluteValue)

/**
 * ADR 0005 phase 2: the shell's presentation-only keys, owned by Dart in the `preferences`
 * JSON document — never a Throne (Room) row and never a service input. This is the code-side
 * single source of truth for the UI-only overlay: the bridge refuses to write these through
 * `settings.set/patch`, `settings_audit.py` reads this set instead of its own copy, and
 * `settings_contract.py` checks Dart's mirror against it.
 *
 * All of these keys are preference-only shell state. (The four font keys once had a
 * `ui_settings.json` mirror, now retired with the UI-document layer.) None of them is
 * read by `config.prepare` or any Kotlin service path, so none needs
 * `Apply.Reload`/`Apply.AppRestart` and none carries a restart badge.
 */
val UI_ONLY_KEYS: Set<String> = setOf(
    // Terminal font overlay (the former ui_settings.json mirror).
    "fontFamily",
    "fontFollowTheme",
    "fontPath",
    "fontSize",
    // Appearance / presentation (the preferences document).
    "theme",
    "appTheme",
    "useSystemTheme",
    "nightTheme",
    "pureBlack",
    "amoledTheme",
    "color",
    "colorStyle",
    "systemColor",
    "fontScale",
    "logFontSize",
    "floatingNavigation",
    "liquidGlass",
    "tabAnimation",
    "appLanguage",
    // List / card presentation.
    "proxySort",
    // Backup restore policy.
    "restoreStrategy",
)

/**
 * Settings whose values are cooked into the Android VpnService when the tunnel is
 * established. `VpnService.buildAndEstablish` reads `includePackage`/`excludePackage`
 * and the link properties from the core's TunOptions at that moment; a later
 * `Action.RELOAD` rebuilds only the core config and never re-establishes the
 * descriptor. `appendHttpProxy`/`httpProxyBypass` reach it through
 * `tun.platform.http_proxy` in the built config, and `meteredNetwork` is read
 * from DataStore by `Builder.setMetered`. Changing any of these under a running
 * service therefore needs the tunnel itself recreated, without stopping the
 * whole app.
 *
 * Keep this set consistent with the `Apply.TunnelRestart` entries below; the
 * separate helper makes the decision directly testable on the JVM.
 */
val TUNNEL_RESTART_KEYS: Set<String> = setOf(
    // Per-app: only addAllowedApplication/addDisallowedApplication at establish time.
    "perAppEnabled",
    "perAppMode",
    "perAppList",
    // TUN shape: mtu/addresses/routes are baked into the established descriptor.
    "vpnMtu",
    "vpnIpv6",
    "vpnTunIpv4Cidr",
    "vpnTunIpv6Cidr",
    "enableTunRouting",
    "vpnPrivateRanges",
    "vpnAllowBypass",
    "allowBypass",
    // The system HTTP proxy is a VpnService.Builder platform option; its bypass
    // list is baked into the same TunOptions.http_proxy block.
    "appendHttpProxy",
    "httpProxyBypass",
    // Builder.setMetered reads DataStore directly at establish time.
    "meteredNetwork",
)

/**
 * The heaviest follow-up a settings write needs. [keys] may be a single key or
 * a patch; an AppRestart still outranks a tunnel restart, which outranks a
 * config reload, exactly as the distinct levels promise. Unknown keys carry no
 * service action; the caller still writes them to its own document.
 */
fun settingsApplyFor(keys: Collection<String>, applyOf: (String) -> Apply?): Apply {
    var apply = Apply.None
    for (key in keys) {
        val level = applyOf(key) ?: continue
        if (level.ordinal > apply.ordinal) apply = level
    }
    return apply
}

/**
 * Settings the General page promises apply on the service's *next notification
 * update* with no restart. A write to one of these under a running service
 * pushes the change to the live notification (buttons / group name in title),
 * which used to wait for a reconnect.
 */
val NOTIFICATION_LIVE_KEYS: Set<String> = setOf(
    Key.NOTIFICATION_ACTIONS,
    Key.SHOW_GROUP_IN_NOTIFICATION,
    Key.NOTIFICATION_HIGH_PRIORITY,
)

object Settings {

    /**
     * LAN / loopback are the two states of `inbound_address`; there is no separate boolean upstream.
     * Both literals come from `SettingsRegistry` so the schema and `dashboard.lan.set` cannot drift
     * (they used to write "::" and "0.0.0.0", and every consumer special-cases only "::").
     */
    private const val LAN_ADDRESS = SettingsRegistry.LAN_ADDRESS
    private const val LOOPBACK_ADDRESS = SettingsRegistry.LOOPBACK_ADDRESS

    val entries: List<Entry> = listOf(

        // --- General / service -------------------------------------------------------------------
        Entry(
            bridgeKey = "serviceMode",
            apply = Apply.Reload,
            autoRestartable = true,
            get = { DataStore.serviceMode },
            set = { DataStore.serviceMode = it?.toString() ?: Key.MODE_VPN },
        ),
        boolEntry("rememberEnable", get = { DataStore.rememberEnable }, set = { DataStore.rememberEnable = it }),
        boolEntry("hideFromRecentApps", get = { DataStore.hideFromRecentApps }, set = { DataStore.hideFromRecentApps = it }),
        boolEntry("meteredNetwork", Apply.TunnelRestart, true, { DataStore.meteredNetwork }, { DataStore.meteredNetwork = it }),
        boolEntry(
            "networkChangeResetConnections",
            get = { DataStore.networkChangeResetConnections },
            set = { DataStore.networkChangeResetConnections = it },
        ),
        boolEntry("wakeResetConnections", get = { DataStore.wakeResetConnections }, set = { DataStore.wakeResetConnections = it }),
        boolEntry("skipDeleteConfirmation", get = { DataStore.skipDeleteConfirmation }, set = { DataStore.skipDeleteConfirmation = it }),
        // alwaysShowAddress removed: nothing in this fork renders a node address
        // from it (the status card always shows the egress IP), so the General
        // toggle promised a change that could never happen.
        boolEntry("updateCheckAuto", get = { DataStore.updateCheckAuto }, set = { DataStore.updateCheckAuto = it }),
        // Starts the core even when a rule-set download failed, instead of refusing to start.
        // Upstream stores this one as a long, so it is surfaced as a plain switch here.
        Entry(
            bridgeKey = "startWithoutRuleSets",
            get = { DataStore.startWithoutRuleSets != 0L },
            set = { DataStore.startWithoutRuleSets = if (it == true) 1L else 0L },
        ),
        boolEntry("showDirectSpeed", get = { DataStore.showDirectSpeed }, set = { DataStore.showDirectSpeed = it }),
        boolEntry(
            "showGroupInNotification",
            get = { DataStore.showGroupInNotification },
            set = { DataStore.showGroupInNotification = it },
        ),
        // Bettbox's OEM keep-alive switch: repost the service notification on the
        // HIGH-importance channel. Live like the rows below — the running service
        // moves its notification instead of waiting for a reconnect.
        boolEntry(
            "notificationHighPriority",
            get = { DataStore.notificationHighPriority },
            set = { DataStore.notificationHighPriority = it },
        ),
        // The notification's own customisation set. All take effect on the service's next
        // update cycle (or restart), so none needs a running-core reload.
        boolEntry("showProxySpeed", get = { DataStore.showProxySpeed }, set = { DataStore.showProxySpeed = it }),
        boolEntry("showTrafficTotal", get = { DataStore.showTrafficTotal }, set = { DataStore.showTrafficTotal = it }),
        textEntry(
            "notificationTitleTemplate",
            Apply.None,
            { DataStore.notificationTitleTemplate },
            { DataStore.notificationTitleTemplate = it },
        ),
        textEntry(
            "notificationContentTemplate",
            Apply.None,
            { DataStore.notificationContentTemplate },
            { DataStore.notificationContentTemplate = it },
        ),
        listEntry(
            "notificationActions",
            Apply.None,
            // null (never configured) is the default set; an explicitly emptied list stays empty,
            // matching ServiceNotification's own reading of the same key.
            { DataStore.configurationStore.getStringList(Key.NOTIFICATION_ACTIONS) ?: ServiceNotification.DEFAULT_ACTIONS },
            { DataStore.notificationActions = it },
        ),
        boolEntry("allowBetaUpdate", get = { DataStore.allowBetaUpdate }, set = { DataStore.allowBetaUpdate = it }),

        // --- Inbound ------------------------------------------------------------------------------
        intEntry("inboundSocksPort", Apply.Reload, { DataStore.inboundSocksPort }, { DataStore.inboundSocksPort = it }),
        boolEntry("disableMixedInbound", Apply.Reload, true, { DataStore.disableMixedInbound }, { DataStore.disableMixedInbound = it }),
        boolEntry("randomInboundPort", Apply.Reload, { DataStore.randomInboundPort }, { DataStore.randomInboundPort = it }),
        boolEntry("inboundAuth", Apply.Reload, true, { DataStore.inboundAuth }, { DataStore.inboundAuth = it }),
        textEntry("inboundUser", Apply.Reload, { DataStore.inboundUser }, { DataStore.inboundUser = it }),
        textEntry("inboundPass", Apply.Reload, { DataStore.inboundPass }, { DataStore.inboundPass = it }),
        intEntry("coreDnsInPort", Apply.Reload, { DataStore.coreDnsInPort }, { DataStore.coreDnsInPort = it }),
        Entry(
            bridgeKey = "allowLan",
            apply = Apply.Reload,
            autoRestartable = true,
            get = { DataStore.allowLanAccess },
            set = { DataStore.inboundAddress = if (it == true) LAN_ADDRESS else LOOPBACK_ADDRESS },
        ),
        // The system HTTP proxy Throne hands to apps: only the VPN service can do this, and only
        // from API 29, which is why the UI gates the switch on `systemProxy`.
        boolEntry("appendHttpProxy", Apply.TunnelRestart, true, { DataStore.appendHttpProxy }, { DataStore.appendHttpProxy = it }),
        // Stored upstream as one newline-separated string, but edited here as the list of lines it is.
        listEntry(
            "httpProxyBypass",
            Apply.TunnelRestart,
            { DataStore.httpProxyBypass.lineSequence().filter(String::isNotBlank).toList() },
            { DataStore.httpProxyBypass = it.joinToString("\n") },
        ),

        // --- TUN ----------------------------------------------------------------------------------
        intEntry("vpnMtu", Apply.TunnelRestart, { DataStore.vpnMtu }, { DataStore.vpnMtu = it }),
        boolEntry("vpnIpv6", Apply.TunnelRestart, true, { DataStore.vpnIpv6 }, { DataStore.vpnIpv6 = it }),
        textEntry("vpnTunIpv4Cidr", Apply.TunnelRestart, { DataStore.vpnTunIpv4Cidr }, { DataStore.vpnTunIpv4Cidr = it }),
        textEntry("vpnTunIpv6Cidr", Apply.TunnelRestart, { DataStore.vpnTunIpv6Cidr }, { DataStore.vpnTunIpv6Cidr = it }),
        // The private-range bypass is edited through `allowBypass` (the inverted twin the access
        // vocabulary uses); its raw row is only an alias for the reset, so there is no entry here.
        boolEntry("enableTunRouting", Apply.TunnelRestart, { DataStore.enableTunRouting }, { DataStore.enableTunRouting = it }),
        listEntry("vpnPrivateRanges", Apply.TunnelRestart, { DataStore.vpnPrivateRanges }, { DataStore.vpnPrivateRanges = it }),
        // Lets apps bind sockets to the underlying network while the VPN is up; FCM needs this for
        // its push channel. Distinct from the `allowBypass` bridge key above, which is private ranges.
        boolEntry("vpnAllowBypass", Apply.TunnelRestart, true, { DataStore.allowBypass }, { DataStore.allowBypass = it }),

        // --- Per-app proxy ------------------------------------------------------------------------

        // --- Routing ------------------------------------------------------------------------------
        textEntry(
            "outboundDomainStrategy",
            Apply.Reload,
            { DataStore.outboundDomainStrategy },
            { DataStore.outboundDomainStrategy = it },
        ),
        textEntry("domainStrategy", Apply.Reload, { DataStore.domainStrategy }, { DataStore.domainStrategy = it }),
        intEntry("rulesetMirror", Apply.Reload, { DataStore.rulesetMirror }, { DataStore.rulesetMirror = it }),
        boolEntry("adblockEnable", Apply.Reload, true, { DataStore.adblockEnable }, { DataStore.adblockEnable = it }),
        intEntry("routeAutoUpdate", Apply.Reload, { DataStore.routeAutoUpdate }, { DataStore.routeAutoUpdate = it }),
        intEntry("currentRouteId", Apply.Reload, { DataStore.currentRouteId.toInt() }, { DataStore.currentRouteId = it.toLong() }),
        textEntry("tlsSpoof", Apply.Reload, { DataStore.tlsSpoof }, { DataStore.tlsSpoof = it }),
        textEntry("tlsSpoofMethod", Apply.Reload, { DataStore.tlsSpoofMethod }, { DataStore.tlsSpoofMethod = it }),
        boolEntry("tlsSpoofDefaultOn", Apply.Reload, { DataStore.tlsSpoofDefaultOn }, { DataStore.tlsSpoofDefaultOn = it }),
        // Which steps the compound test runs is a UI choice: the orchestrator reads
        // it when the test starts. Reloading the core on a checkbox would restart
        // the tunnel for a preference the running config never reads.
        boolEntry("compoundTestUrl", { DataStore.compoundTestUrl }, { DataStore.compoundTestUrl = it }),
        boolEntry("compoundTestSpeed", { DataStore.compoundTestSpeed }, { DataStore.compoundTestSpeed = it }),
        boolEntry("compoundTestServices", { DataStore.compoundTestServices }, { DataStore.compoundTestServices = it }),
        boolEntry("compoundTestRemoveUnavailable", { DataStore.compoundTestRemoveUnavailable }, { DataStore.compoundTestRemoveUnavailable = it }),
        listEntry("compoundTestServiceIds", Apply.None, { DataStore.compoundTestServiceIds }, { DataStore.compoundTestServiceIds = it }),
        boolEntry("enableWarp", Apply.Reload, { DataStore.enableWarp }, { DataStore.enableWarp = it }),

        // --- WARP ---------------------------------------------------------------------------------
        // WireGuard (plain or AmneziaWG) is the only WARP identity; `warpMode` picks it.
        textEntry("warpMode", Apply.Reload, { DataStore.warpMode }, { DataStore.warpMode = it }),
        textEntry("warpEndpoint", Apply.Reload, { DataStore.warpEp }, { DataStore.warpEp = it }),
        textEntry("warpPrivateKey", Apply.Reload, { DataStore.warpPrivateKey }, { DataStore.warpPrivateKey = it }),
        textEntry("warpPublicKey", Apply.Reload, { DataStore.warpPublicKey }, { DataStore.warpPublicKey = it }),
        listEntry("warpIfcAddrs", Apply.Reload, { DataStore.warpIfcAddrs }, { DataStore.warpIfcAddrs = it }),
        listEntry("warpReserved", Apply.Reload, { DataStore.warpReserved }, { DataStore.warpReserved = it }),

        // --- DNS ----------------------------------------------------------------------------------
        textEntry("remoteDns", Apply.Reload, { DataStore.remoteDns }, { DataStore.remoteDns = it }),
        boolEntry("remoteDnsDisableIpv6", Apply.Reload, { DataStore.remoteDnsDisableIpv6 }, { DataStore.remoteDnsDisableIpv6 = it }),
        textEntry("directDns", Apply.Reload, { DataStore.directDns }, { DataStore.directDns = it }),
        boolEntry("directDnsDisableIpv6", Apply.Reload, { DataStore.directDnsDisableIpv6 }, { DataStore.directDnsDisableIpv6 = it }),
        textEntry("dnsFinalOut", Apply.Reload, { DataStore.dnsFinalOut }, { DataStore.dnsFinalOut = it }),
        boolEntry("enableDnsRouting", Apply.Reload, { DataStore.enableDnsRouting }, { DataStore.enableDnsRouting = it }),
        boolEntry("fakeDns", Apply.Reload, true, { DataStore.fakedns }, { DataStore.fakedns = it }),
        boolEntry("fakeipDisableIpv6", Apply.Reload, { DataStore.fakeipDisableIpv6 }, { DataStore.fakeipDisableIpv6 = it }),
        boolEntry("dnsUseHosts", Apply.Reload, { DataStore.dnsUseHosts }, { DataStore.dnsUseHosts = it }),
        boolEntry("dnsPredefinedEnable", Apply.Reload, { DataStore.dnsPredefinedEnable }, { DataStore.dnsPredefinedEnable = it }),
        listEntry("dnsPredefinedRules", Apply.Reload, { DataStore.dnsPredefinedRules }, { DataStore.dnsPredefinedRules = it }),
        boolEntry("dnsPersistCache", Apply.Reload, { DataStore.dnsPersistCache }, { DataStore.dnsPersistCache = it }),
        boolEntry("dnsReverseMapping", Apply.Reload, { DataStore.dnsReverseMapping }, { DataStore.dnsReverseMapping = it }),
        // use_dns_object / dns_object are retired bridge keys. SettingsJsonStore drops
        // both rows on every write and the Go config builder reads only the structured
        // DNS keys above; the registry keeps the rows for backup round-trips only.
        textEntry("dnsQueryTimeout", Apply.Reload, { DataStore.dnsQueryTimeout }, { DataStore.dnsQueryTimeout = it }),
        boolEntry("dnsOptimistic", Apply.Reload, { DataStore.dnsOptimistic }, { DataStore.dnsOptimistic = it }),
        textEntry("dnsOptimisticTimeout", Apply.Reload, { DataStore.dnsOptimisticTimeout }, { DataStore.dnsOptimisticTimeout = it }),
        textEntry("coreBoxUnderlyingDns", Apply.Reload, { DataStore.coreBoxUnderlyingDns }, { DataStore.coreBoxUnderlyingDns = it }),
        textEntry(
            "dnsOptimisticTimeout",
            Apply.Reload,
            { DataStore.dnsOptimisticTimeout },
            { DataStore.dnsOptimisticTimeout = it },
        ),
        textEntry(
            "coreBoxUnderlyingDns",
            Apply.Reload,
            { DataStore.coreBoxUnderlyingDns },
            { DataStore.coreBoxUnderlyingDns = it },
        ),
        boolEntry("dnsDisableCache", Apply.Reload, { DataStore.dnsDisableCache }, { DataStore.dnsDisableCache = it }),
        boolEntry("dnsDisableExpire", Apply.Reload, { DataStore.dnsDisableExpire }, { DataStore.dnsDisableExpire = it }),
        intEntry("dnsCacheCapacity", Apply.Reload, { DataStore.dnsCacheCapacity }, { DataStore.dnsCacheCapacity = it }),

        // --- Core ---------------------------------------------------------------------------------
        // A core reload re-runs the Go build after config.prepare, which re-reads log_level and the freshly
        // built config's `log.level`, so this does not need a process restart the way logBufSize does.
        textEntry("logLevel", Apply.Reload, { DataStore.logLevel }, { DataStore.logLevel = it }),
        intEntry("logBufSize", Apply.AppRestart, { DataStore.logBufSize }, { DataStore.logBufSize = it }),
        boolEntry("skipCert", Apply.Reload, { DataStore.skipCert }, { DataStore.skipCert = it }),
        boolEntry("enableNtp", Apply.Reload, true, { DataStore.enableNtp }, { DataStore.enableNtp = it }),
        textEntry("ntpServerAddress", Apply.Reload, { DataStore.ntpServerAddress }, { DataStore.ntpServerAddress = it }),
        intEntry("ntpServerPort", Apply.Reload, { DataStore.ntpServerPort }, { DataStore.ntpServerPort = it }),
        textEntry("ntpInterval", Apply.Reload, { DataStore.ntpInterval }, { DataStore.ntpInterval = it }),
        textEntry("ntpOutbound", Apply.Reload, { DataStore.ntpOutbound }, { DataStore.ntpOutbound = it }),
        boolEntry("useMozillaCerts", Apply.Reload, { DataStore.useMozillaCerts }, { DataStore.useMozillaCerts = it }),
        textEntry("boxApiSecret", Apply.Reload, { DataStore.coreBoxApiSecret }, { DataStore.coreBoxApiSecret = it }),

        // Clash API / sing-box API: one signed port each, split into a flag and a port for the UI.
        // The Clash API's secret is not independent of its switch (ControllerSecret): opening the
        // API with a blank secret would leave an unauthenticated controller on the listen address,
        // so the toggle write generates and persists one, and closing it drops the stored secret.
        Entry(
            bridgeKey = "clashApiEnabled",
            apply = Apply.Reload,
            get = { DataStore.clashApiEnabled },
            set = {
                val port = DataStore.coreBoxClashApi.absoluteValue.takeIf { value -> value > 0 } ?: 9090
                DataStore.coreBoxClashApi = if (it == true) port else -port
                DataStore.ensureClashApiSecret()
            },
        ),
        intEntry("clashApiPort", Apply.Reload, {
            DataStore.coreBoxClashApi.absoluteValue.takeIf { value -> value > 0 } ?: 9090
        }, { port -> DataStore.coreBoxClashApi = if (DataStore.clashApiEnabled) port else -port }),
        textEntry(
            "clashApiListenAddr",
            Apply.Reload,
            { DataStore.coreBoxClashListenAddr },
            { DataStore.coreBoxClashListenAddr = it },
        ),
        textEntry(
            "clashApiSecret",
            Apply.Reload,
            { DataStore.coreBoxClashApiSecret },
            { secret ->
                DataStore.coreBoxClashApiSecret = secret
                // Clearing the field while the API is on is not a way to disable authentication:
                // the write generates and persists a fresh secret, and the answer carries it back
                // to the settings row (the caller reads the whole wire, not its own input).
                DataStore.ensureClashApiSecret()
            },
        ),
        Entry(
            bridgeKey = "boxApiEnabled",
            apply = Apply.Reload,
            get = { DataStore.apiDashboardEnabled },
            set = {
                val port = DataStore.coreBoxApiPort.absoluteValue.takeIf { value -> value > 0 } ?: 9091
                DataStore.coreBoxApiPort = if (it == true) port else -port
            },
        ),
        intEntry("boxApiPort", Apply.Reload, {
            DataStore.coreBoxApiPort.absoluteValue.takeIf { value -> value > 0 } ?: 9091
        }, { port -> DataStore.coreBoxApiPort = if (DataStore.apiDashboardEnabled) port else -port }),

        // --- Testing ------------------------------------------------------------------------------
        textEntry("testUrl", { DataStore.testUrl }, { DataStore.testUrl = it }),
        intEntry("urlTestTimeoutMs", { DataStore.urlTestTimeoutMs }, { DataStore.urlTestTimeoutMs = it }),
        intEntry("testConcurrent", { DataStore.testConcurrent }, { DataStore.testConcurrent = it }),
        textEntry("directTestUrl", { DataStore.directTestUrl }, { DataStore.directTestUrl = it }),
        boolEntry("exitCountryLookup", { DataStore.exitCountryLookup }, { DataStore.exitCountryLookup = it }),
        textEntry("exitLookupProvider", { DataStore.exitLookupProvider }, { DataStore.exitLookupProvider = it }),
        intEntry("speedTestMode", { DataStore.speedTestMode }, { DataStore.speedTestMode = it }),
        intEntry("speedTestTimeoutMs", { DataStore.speedTestTimeoutMs }, { DataStore.speedTestTimeoutMs = it }),
        textEntry("simpleDlUrl", { DataStore.simpleDlUrl }, { DataStore.simpleDlUrl = it }),

        // --- Node presets -------------------------------------------------------------------------
        // Defaults the importer stamps on a node it builds; a running config is never rebuilt from
        // these, so the entries apply to the next import only.
        textEntry("muxProtocol", { DataStore.muxProtocol }, { DataStore.muxProtocol = it }),
        textEntry("muxMode", { DataStore.muxMode }, { DataStore.muxMode = it }),
        intEntry("muxConcurrency", { DataStore.muxConcurrency }, { DataStore.muxConcurrency = it }),
        intEntry("muxMaxConnections", { DataStore.muxMaxConnections }, { DataStore.muxMaxConnections = it }),
        intEntry("muxMinStreams", { DataStore.muxMinStreams }, { DataStore.muxMinStreams = it }),
        boolEntry("muxPadding", { DataStore.muxPadding }, { DataStore.muxPadding = it }),
        boolEntry("muxBrutal", { DataStore.muxBrutal }, { DataStore.muxBrutal = it }),
        intEntry("muxBrutalUpMbps", { DataStore.muxBrutalUpMbps }, { DataStore.muxBrutalUpMbps = it }),
        intEntry("muxBrutalDownMbps", { DataStore.muxBrutalDownMbps }, { DataStore.muxBrutalDownMbps = it }),
        boolEntry("muxDefaultOn", { DataStore.muxDefaultOn }, { DataStore.muxDefaultOn = it }),
        boolEntry("fragmentDefaultOn", { DataStore.fragmentDefaultOn }, { DataStore.fragmentDefaultOn = it }),
        textEntry("fragmentImplementation", { DataStore.fragmentImplementation }, { DataStore.fragmentImplementation = it }),
        textEntry("fragmentSize", { DataStore.fragmentSize }, { DataStore.fragmentSize = it }),
        textEntry("fragmentSleep", { DataStore.fragmentSleep }, { DataStore.fragmentSleep = it }),
        boolEntry("tlsTricksDefaultOn", { DataStore.tlsTricksDefaultOn }, { DataStore.tlsTricksDefaultOn = it }),
        textEntry("utlsFingerprint", { DataStore.utlsFingerprint }, { DataStore.utlsFingerprint = it }),
        textEntry("h2IdleTimeout", { DataStore.h2IdleTimeout }, { DataStore.h2IdleTimeout = it }),
        textEntry("h2KeepAlivePeriod", { DataStore.h2KeepAlivePeriod }, { DataStore.h2KeepAlivePeriod = it }),
        textEntry("h2StreamReceiveWindow", { DataStore.h2StreamReceiveWindow }, { DataStore.h2StreamReceiveWindow = it }),
        textEntry("h2ConnectionReceiveWindow", { DataStore.h2ConnectionReceiveWindow }, { DataStore.h2ConnectionReceiveWindow = it }),
        intEntry("h2MaxConcurrentStreams", { DataStore.h2MaxConcurrentStreams }, { DataStore.h2MaxConcurrentStreams = it }),
        intEntry("quicInitialPacketSize", { DataStore.quicInitialPacketSize }, { DataStore.quicInitialPacketSize = it }),
        boolEntry("quicDisablePathMtuDiscovery", { DataStore.quicDisablePathMtuDiscovery }, { DataStore.quicDisablePathMtuDiscovery = it }),

        // --- Subscriptions ------------------------------------------------------------------------
        textEntry("userAgent", { DataStore.userAgent2 }, { DataStore.userAgent2 = it }),
        textEntry("subCustomHwidParams", { DataStore.subCustomHwidParams }, { DataStore.subCustomHwidParams = it }),
        boolEntry("netUseProxy", { DataStore.netUseProxy }, { DataStore.netUseProxy = it }),
        boolEntry("netInsecure", { DataStore.netInsecure }, { DataStore.netInsecure = it }),
        boolEntry("subSendHwid", { DataStore.subSendHwid }, { DataStore.subSendHwid = it }),
        intEntry("subTlsVersion", { DataStore.subTlsVersion }, { DataStore.subTlsVersion = it }),
        intEntry("subHttpVersion", { DataStore.subHttpVersion }, { DataStore.subHttpVersion = it }),
        boolEntry("subRespectServerInterval", { DataStore.subRespectServerInterval }, { DataStore.subRespectServerInterval = it }),
        boolEntry("allowStoppingActiveProfile", { DataStore.allowStoppingActiveProfile }, { DataStore.allowStoppingActiveProfile = it }),
        boolEntry("subAutoUpdateEnabled", get = { DataStore.subAutoUpdate.hoursPair.first }, set = { enabled ->
            DataStore.subAutoUpdate = if (enabled) DataStore.subAutoUpdate.hoursPair.second.coerceAtLeast(30) else -1
        }),
        intEntry("subAutoUpdateMinutes", get = { DataStore.subAutoUpdate.hoursPair.second.takeIf { it >= 30 } ?: 30 }, set = { minutes ->
            DataStore.subAutoUpdate = if (DataStore.subAutoUpdate > 0) minutes.coerceIn(30, 525600) else -minutes.coerceIn(30, 525600)
        }),
        // --- Legacy B-box keys, kept so the existing screens keep working without duplication ----
        boolEntry("perAppEnabled", Apply.TunnelRestart, true, { DataStore.proxyApps }, { DataStore.proxyApps = it }),
        Entry(
            bridgeKey = "perAppMode",
            apply = Apply.TunnelRestart,
            get = { if (DataStore.bypass) 1 else 2 },
            set = { DataStore.bypass = (it as? Int ?: it?.toString()?.toIntOrNull() ?: 1) == 1 },
        ),
        Entry(
            bridgeKey = "perAppList",
            apply = Apply.TunnelRestart,
            get = { DataStore.individual.split("\n").filter { line -> line.isNotBlank() } },
            set = {
                val packages = (it as? List<*>)?.filterIsInstance<String>() ?: emptyList()
                DataStore.individual = packages.joinToString("\n")
            },
        ),
        // The upstream switch is inverted: Throne ships "bypass private ranges" on by default.
        boolEntry(
            "allowBypass",
            Apply.TunnelRestart,
            true,
            { !DataStore.disablePrivateRangeBypass },
            { DataStore.disablePrivateRangeBypass = !it },
        ),
        Entry(bridgeKey = "batteryExempt", get = { batteryUnrestricted() }, set = { /* read only */ }),
        // Android 11+'s "Restricted" battery usage blocks background starts whatever
        // Doze says; the General page names it instead of showing "allow background".
        Entry(bridgeKey = "batteryRestricted", get = { batteryRestricted() }, set = { /* read only */ }),
    )

    private val index: Map<String, Entry> by lazy(LazyThreadSafetyMode.NONE) {
        entries.associateBy { entry -> entry.bridgeKey }
    }

    fun has(key: String) = index.containsKey(key)

    fun applyFor(key: String) = index[key]?.apply

    fun get(key: String) = index[key]?.get?.invoke()

    /** Every bridge key the schema knows, in entry order. `settings.reset` with no list resets these. */
    fun allKeys(): List<String> = entries.map { it.bridgeKey }

    /** Returns the follow-up action; null when the key is unknown. */
    fun set(key: String, value: Any?): Apply? = setAll(mapOf(key to value))

    /**
     * Applies a batch of bridge-key writes as ONE settings-document transaction.
     *
     * Each known entry runs its typed setter inside one [SettingsStore.withBatch]
     * scope, so the rows of every key — including the ones a setter derives, like the
     * Clash API secret — are committed by a single whole-file write instead of one
     * rewrite and fsync per key. Returns the heaviest follow-up across the keys
     * ([Apply.None] when they all take effect immediately), or null when no key is
     * known (the bridge rejects those before calling, so this is the defensive path).
     */
    fun setAll(values: Map<String, Any?>): Apply? {
        if (values.isEmpty()) return Apply.None
        var known = false
        var apply = Apply.None
        DataStore.configurationStore.withBatch {
            for ((key, value) in values) {
                val entry = index[key] ?: continue
                known = true
                entry.set(value)
                if (entry.apply.ordinal > apply.ordinal) apply = entry.apply
            }
        }
        return if (known) apply else null
    }

    /**
     * One-time migration of the retired SharedPreferences overlay: writes [values]
     * for the bridge keys they name, but only rows the document does not already
     * store, so a live value always wins over the stale overlay. One transaction.
     */
    fun foldOverlay(values: Map<String, Any?>): Apply? {
        if (values.isEmpty()) return Apply.None
        var known = false
        var apply = Apply.None
        DataStore.configurationStore.withBatch(onlyIfAbsent = true) {
            for ((key, value) in values) {
                val entry = index[key] ?: continue
                known = true
                entry.set(value)
                if (entry.apply.ordinal > apply.ordinal) apply = entry.apply
            }
        }
        return if (known) apply else null
    }

    /**
     * Every bridge key and its current value.
     *
     * Each [Entry.get] is a typed `SettingsStore` read, i.e. its own query, so a plain
     * `associate` here issued one `SELECT` per key — 158 of them per settings wire, and the wire
     * is built on `ready` and twice per write. One `SELECT *` now feeds all
     * of them through `SettingsStore.withSnapshot`, which also makes the whole map a single
     * consistent view instead of 158 reads at 158 different instants.
     */
    fun read(): Map<String, Any?> {
        val store = DataStore.configurationStore
        return store.withSnapshot(store.all()) {
            entries.associate { entry -> entry.bridgeKey to entry.get() }
        }
    }

    /**
     * The rows a bridge key lives under when its own name is not one: the split views (a flag and a
     * port sharing one signed row) and the keys the Android side names differently from the bridge.
     */
    private val RESET_ROW_ALIASES = mapOf(
        "allowLan" to "inbound_address",
        "allowBypass" to "disable_private_range_bypass",
        "userAgent" to "user_agent2",
        "fakeDns" to "fakedns",
        "warpEndpoint" to "warp_ep",
        "perAppEnabled" to "proxyApps",
        "perAppMode" to "bypassMode",
        "perAppList" to "individual",
        "subAutoUpdateEnabled" to "sub_auto_update",
        "subAutoUpdateMinutes" to "sub_auto_update",
        "clashApiEnabled" to "core_box_clash_api",
        "clashApiPort" to "core_box_clash_api",
        "clashApiListenAddr" to "core_box_clash_listen_addr",
        "clashApiSecret" to "core_box_clash_api_secret",
        "boxApiEnabled" to "core_box_api_port",
        "boxApiPort" to "core_box_api_port",
        "boxApiSecret" to "core_box_api_secret",
    )

    private fun camelToSnake(key: String) = buildString(key.length + 4) {
        for (c in key) {
            if (c.isUpperCase()) { append('_'); append(c.lowercaseChar()) } else append(c)
        }
    }

    /** The Clash API's three keys: after any of them is reset the switch and the secret are re-derived. */
    private val CONTROLLER_KEYS = setOf("clashApiEnabled", "clashApiPort", "clashApiSecret")

    /**
     * Drops the key's rows so every read falls back to the Throne default, and returns the entry's
     * follow-up action; null when the key is unknown. [Apply.None] also answers for a reset that
     * changed nothing — nothing was stored, or the row held the default — so the caller can leave
     * the running core alone. A row that is not there is simply not removed.
     *
     * The Clash API's rows are one state, not three: resetting the switch (or its port) turns the
     * API off, which drops a stored secret, and resetting the secret while the API is on generates
     * the replacement an open controller needs (ControllerSecret).
     */
    fun reset(key: String): Apply? = resetAll(listOf(key))

    /**
     * [resetEntry] over [keys] as ONE settings-document transaction (the rows are removed
     * with one whole-file write, not once per key). The default list is every key the
     * schema knows, so `settings.reset` with no key list still resets everything.
     * Returns the heaviest follow-up action, or null when no key is known.
     */
    fun resetAll(keys: Collection<String> = allKeys()): Apply? {
        var known = false
        var apply = Apply.None
        DataStore.configurationStore.withBatch {
            for (key in keys) {
                val entry = index[key] ?: continue
                known = true
                val level = resetEntry(entry, key)
                if (level.ordinal > apply.ordinal) apply = level
            }
        }
        return if (known) apply else null
    }

    /** [reset] for one already-looked-up entry, under an enclosing batch. */
    private fun resetEntry(entry: Entry, key: String): Apply {
        val before = entry.get()
        val store = DataStore.configurationStore
        for (row in rowNames(key)) store.remove(row)
        if (key in CONTROLLER_KEYS) DataStore.ensureClashApiSecret()
        return if (before == entry.get()) Apply.None else entry.apply
    }

    /** The document rows a bridge key may live under: its camel, its snake and its aliases. */
    private fun rowNames(key: String): Set<String> {
        val rows = LinkedHashSet<String>()
        rows.add(camelToSnake(key))
        rows.add(key)
        RESET_ROW_ALIASES[key]?.let { rows.add(it) }
        return rows
    }
}

/** Whether the app is exempt from battery optimisation; the read-only `batteryExempt` key. */
fun batteryUnrestricted(): Boolean = runCatching {
    val power = app.getSystemService(Context.POWER_SERVICE) as PowerManager
    power.isIgnoringBatteryOptimizations(app.packageName)
}.getOrDefault(false)

/** Android 11+'s Restricted battery usage; the read-only `batteryRestricted` key. */
fun batteryRestricted(): Boolean = io.nekohasekai.sagernet.utils.BatteryOptimizations
    .isBackgroundRestricted(app)
