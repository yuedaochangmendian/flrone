package io.nekohasekai.sagernet.database

import io.nekohasekai.sagernet.Key
import io.nekohasekai.sagernet.SpeedTestSettings
import io.nekohasekai.sagernet.database.preference.SettingsStore
import io.nekohasekai.sagernet.document.link.Hosts
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

/**
 * Every desktop settings key the app adopts (include/database/SettingsRepo.h, the maps of SettingsRepo.cpp) with its
 * desktop type and the Android default. The log filters are not adopted yet. An entry is the DataStore property
 * delegate of its key (property = lowerCamelCase of the key), gives
 * the preference screens their default through [SettingsStore], and validates restored values ([Setting.decode]):
 * a stored value its entry rejects reads as the default.
 */
object SettingsRegistry {

    sealed class Setting<T>(@JvmField val key: String, @JvmField val default: T) : ReadWriteProperty<Any?, T> {

        /** [value] in the desktop encoding. */
        abstract fun encode(value: T): String

        /** [raw] (desktop encoding) as a value of this key, or null when the key does not accept it. */
        abstract fun decode(raw: String): T?

        fun accepts(raw: String): Boolean = decode(raw) != null

        val encodedDefault: String by lazy { encode(default) }

        fun read(store: SettingsStore): T = store.getRaw(key)?.let(::decode) ?: default

        fun write(store: SettingsStore, value: T) = store.putString(key, encode(value))

        override fun getValue(thisRef: Any?, property: KProperty<*>): T = read(DataStore.configurationStore)

        override fun setValue(thisRef: Any?, property: KProperty<*>, value: T) =
            write(DataStore.configurationStore, value)
    }

    class BoolSetting(key: String, default: Boolean) : Setting<Boolean>(key, default) {
        override fun encode(value: Boolean) = SettingsStore.encodeBoolean(value)
        override fun decode(raw: String): Boolean? = when (raw) {
            "true", "1" -> true
            "false", "0" -> false
            else -> null
        }
    }

    class IntSetting(key: String, default: Int, private val valid: (Int) -> Boolean = { true }) :
        Setting<Int>(key, default) {
        override fun encode(value: Int) = value.toString()
        override fun decode(raw: String) = SettingsStore.decodeInt(raw)?.takeIf(valid)
    }

    class LongSetting(key: String, default: Long, private val valid: (Long) -> Boolean = { true }) :
        Setting<Long>(key, default) {
        override fun encode(value: Long) = value.toString()
        override fun decode(raw: String) = SettingsStore.decodeLong(raw)?.takeIf(valid)
    }

    class StringSetting(key: String, default: String, private val valid: (String) -> Boolean = { true }) :
        Setting<String>(key, default) {
        override fun encode(value: String) = value
        override fun decode(raw: String) = raw.takeIf(valid)
    }

    class StringListSetting(
        key: String,
        default: List<String>,
        private val valid: (List<String>) -> Boolean = { true },
    ) : Setting<List<String>>(key, default) {
        override fun encode(value: List<String>) = SettingsStore.encodeList(value)
        override fun decode(raw: String) = SettingsStore.decodeList(raw)?.takeIf(valid)
    }

    private val entries = ArrayList<Setting<*>>()

    private fun <S : Setting<*>> add(setting: S): S = setting.also { entries.add(it) }
    private fun bool(key: String, default: Boolean) = add(BoolSetting(key, default))
    private fun int(key: String, default: Int, valid: (Int) -> Boolean = { true }) = add(IntSetting(key, default, valid))
    private fun long(key: String, default: Long, valid: (Long) -> Boolean = { true }) =
        add(LongSetting(key, default, valid))

    private fun string(key: String, default: String, valid: (String) -> Boolean = { true }) =
        add(StringSetting(key, default, valid))

    private fun oneOf(key: String, default: String, values: List<String>) = string(key, default) { it in values }
    private fun stringList(key: String, default: List<String>, valid: (List<String>) -> Boolean = { true }) =
        add(StringListSetting(key, default, valid))

    // ------------------------------------------------------------------------------------------------ enums

    /** Const.hpp:16-18. */
    @JvmField
    val DOMAIN_STRATEGIES = listOf("", "ipv4_only", "ipv6_only", "prefer_ipv4", "prefer_ipv6")

    /** Most verbose first (BS.cpp:48). */
    @JvmField
    val LOG_LEVELS = listOf("trace", "debug", "info", "warn", "error", "fatal", "panic")

    @JvmField
    val MUX_PROTOCOLS = listOf("h2mux", "smux", "yamux")

    /** SettingsRepo.h:84-85 mux_mode. */
    @JvmField
    val MUX_MODES = listOf("max_streams", "max_connections")

    @JvmField
    val FRAGMENT_IMPLEMENTATIONS = listOf("built-in", "custom")

    @JvmField
    val DNS_FINAL_OUTS = listOf("remote", "direct")

    /** TLS.h:9. The kernel's rule action carries these (option/rule_action.go). */
    @JvmField
    val TLS_SPOOF_METHODS = listOf("", "wrong-sequence", "wrong-checksum", "wrong-ack", "wrong-md5", "wrong-timestamp")

    @JvmField
    val NTP_OUTBOUNDS = listOf("direct", "proxy")

    @JvmField
    val WARP_MODES = listOf("wireguard", "amnezia")

    /** defaultTunPrivateRanges (SettingsRepo.h:18-21). */
    @JvmField
    val DEFAULT_PRIVATE_RANGES = listOf(
        "10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "169.254.0.0/16", "224.0.0.0/4",
        "fc00::/7", "fe80::/10", "ff00::/8",
    )

    const val DEFAULT_TUN_IPV4_CIDR = "172.19.0.1/30"
    const val DEFAULT_TUN_IPV6_CIDR = "fdfe:dcba:9876::1/126"
    const val LOOPBACK_ADDRESS = "127.0.0.1"
    const val LAN_ADDRESS = "::"

    /** Sign-encoded interval minutes below this count as off (GuiUtils.hpp:45-59). */
    const val MIN_AUTO_UPDATE_MINUTES = 30

    // ------------------------------------------------------------------------------------------------ general

    /** Android "Auto connect" (decision D6). */
    @JvmField val REMEMBER_ENABLE = bool("remember_enable", false)
    @JvmField val SKIP_DELETE_CONFIRMATION = bool("skip_delete_confirmation", false)
    /** The selected group tab; resolved through GroupRepo (0 or a missing group = the first group). */
    @JvmField val CURRENT_GROUP = long("current_group", 0L) { it >= 0 }
    @JvmField val SHOW_CONFIG_SECURITY = bool("show_config_security", false)
    @JvmField val ALLOW_BETA_UPDATE = bool("allow_beta_update", false)

    // ------------------------------------------------------------------------------------------------ inbound

    /** Android adds the per-user offset on first use (DataStore.inboundSocksPort). */
    @JvmField val INBOUND_SOCKS_PORT = int("inbound_socks_port", 7890, SettingValidators::isPort)
    @JvmField val INBOUND_ADDRESS = string("inbound_address", LOOPBACK_ADDRESS) { it.isNotBlank() }
    @JvmField val DISABLE_MIXED_INBOUND = bool("disable_mixed_inbound", false)
    @JvmField val RANDOM_INBOUND_PORT = bool("random_inbound_port", false)
    @JvmField val INBOUND_AUTH = bool("inbound_auth", false)
    @JvmField val INBOUND_USER = string("inbound_user", "")
    @JvmField val INBOUND_PASS = string("inbound_pass", "")
    @JvmField val CUSTOM_INBOUND = string("custom_inbound", "{\"inbounds\": []}")
    /** Platform JSON fallbacks: appended to the generated endpoints/services or merged into experimental. */
    @JvmField val CUSTOM_ENDPOINTS = string("custom_endpoints", "{\"endpoints\": []}")
    @JvmField val CUSTOM_SERVICES = string("custom_services", "{\"services\": []}")
    @JvmField val CUSTOM_EXPERIMENTAL = string("custom_experimental", "{}")

    // ------------------------------------------------------------------------------------------------ tun

    /** Android 9000 (decision D2; desktop 1500). */
    @JvmField val VPN_MTU = int("vpn_mtu", 9000) { it in 1000..10000 }
    @JvmField val VPN_IPV6 = bool("vpn_ipv6", true)
    @JvmField val VPN_TUN_IPV4_CIDR = string("vpn_tun_ipv4_cidr", DEFAULT_TUN_IPV4_CIDR) {
        SettingValidators.isCidr(it, ipv6 = false)
    }
    @JvmField val VPN_TUN_IPV6_CIDR = string("vpn_tun_ipv6_cidr", DEFAULT_TUN_IPV6_CIDR) {
        SettingValidators.isCidr(it, ipv6 = true)
    }
    @JvmField val DISABLE_PRIVATE_RANGE_BYPASS = bool("disable_private_range_bypass", false)
    @JvmField val VPN_PRIVATE_RANGES = stringList("vpn_private_ranges", DEFAULT_PRIVATE_RANGES) { ranges ->
        ranges.all { SettingValidators.isPrivateRange(it) }
    }
    @JvmField val ENABLE_TUN_ROUTING = bool("enable_tun_routing", false)

    // ------------------------------------------------------------------------------------------------ routing

    @JvmField val OUTBOUND_DOMAIN_STRATEGY = oneOf("outbound_domain_strategy", "", DOMAIN_STRATEGIES)
    @JvmField val DOMAIN_STRATEGY = oneOf("domain_strategy", "", DOMAIN_STRATEGIES)
    /**
     * 0 GitHub, 1 jsDelivr (Cloudflare), 2 Gcore, 3 Quantil, 4 Fastly, 5 CDN (Const.hpp:51-62).
     *
     * The default is GitHub itself. The Cloudflare mirror used to be the default; on networks that resolve or block
     * `testingcf.jsdelivr.net`, downloading a rule-set timed out, which failed the whole start before the empty
     * initial copy existed and left the background download permanently failing afterwards.
     */
    @JvmField val RULESET_MIRROR = int("ruleset_mirror", 0) { it in 0..5 }
    @JvmField val ADBLOCK_ENABLE = bool("adblock_enable", false)

    /** Which routing table in the route_object library is active. */
    @JvmField val CURRENT_ROUTE_ID = long("current_route_id", 0L)

    /** Rule-set auto update: minutes, negative means "on start" (upstream default -1440). */
    @JvmField val ROUTE_AUTO_UPDATE = int("route_auto_update", -1440)

    @JvmField val ROUTE_AUTO_UPDATE_LAST = long("route_auto_update_last", 0L) { it >= 0 }

    /** TLS spoofing: the kernel exposes tls_spoof / tls_spoof_method on a rule action. */
    @JvmField val TLS_SPOOF = string("tls_spoof", "")

    @JvmField val TLS_SPOOF_METHOD = oneOf("tls_spoof_method", "", TLS_SPOOF_METHODS)

    @JvmField val TLS_SPOOF_DEFAULT_ON = bool("tls_spoof_default_on", false)

    /** The Service Check ids turned off; ids no definitions list are kept. */
    @JvmField val SERVICE_CHECK_DISABLED = stringList("service_check_disabled", emptyList())

    /** Which parts a backup carries; empty means all. */
    @JvmField val BACKUP_PARTS = stringList("backup_parts", emptyList())

    /** The compound test's steps as last started. */
    @JvmField val COMPOUND_TEST_URL = bool("compound_test_url", true)

    @JvmField val COMPOUND_TEST_REMOVE_UNAVAILABLE = bool("compound_test_remove_unavailable", false)

    @JvmField val COMPOUND_TEST_SERVICES = bool("compound_test_services", false)

    @JvmField val COMPOUND_TEST_SPEED = bool("compound_test_speed", true)

    @JvmField val COMPOUND_TEST_SERVICE_IDS = stringList("compound_test_service_ids", emptyList())

    // ------------------------------------------------------------------------------------------------ dns

    @JvmField val REMOTE_DNS = string("remote_dns", "https://dns.google/dns-query")
    @JvmField val REMOTE_DNS_DISABLE_IPV6 = bool("remote_dns_disable_ipv6", false)
    @JvmField val DIRECT_DNS = string("direct_dns", "https://dns.alidns.com/dns-query")
    @JvmField val DIRECT_DNS_DISABLE_IPV6 = bool("direct_dns_disable_ipv6", false)
    /** Servers typed into the remote / direct DNS fields, newest first (DnsServerHistory). */
    @JvmField val REMOTE_DNS_HISTORY = stringList("remote_dns_history", emptyList())
    @JvmField val DIRECT_DNS_HISTORY = stringList("direct_dns_history", emptyList())
    @JvmField val CORE_BOX_UNDERLYING_DNS = string("core_box_underlying_dns", "")
    @JvmField val DNS_FINAL_OUT = oneOf("dns_final_out", "direct", DNS_FINAL_OUTS)
    @JvmField val ENABLE_DNS_ROUTING = bool("enable_dns_routing", true)
    /** Default on: the startup route profile is the Yixuan fake-IP split. */
    @JvmField val FAKEDNS = bool("fakedns", true)
    @JvmField val FAKEIP_DISABLE_IPV6 = bool("fakeip_disable_ipv6", true)
    /** A/B flag (default off): scope FakeIP to proxy-rule sites; direct/site DNS rules resolve first. */
    @JvmField val DNS_FAKEIP_SCOPED = bool("dns_fakeip_scoped", true)
    @JvmField val DNS_USE_HOSTS = bool("dns_use_hosts", false)
    @JvmField val DNS_PREDEFINED_ENABLE = bool("dns_predefined_enable", true)
    @JvmField val DNS_PREDEFINED_RULES = stringList(
        "dns_predefined_rules",
        listOf(
            "127.0.0.1 localhost",
            "223.5.5.5 dns.alidns.com",
            "223.6.6.6 dns.alidns.com",
            "8.8.8.8 dns.google",
            "8.8.4.4 dns.google",
        ),
    ) { SettingValidators.isPredefinedDns(it) }
    @JvmField val DNS_CACHE_CAPACITY = int("dns_cache_capacity", 4096) { it >= 0 }
    @JvmField val DNS_QUERY_TIMEOUT = string("dns_query_timeout", "2s", SettingValidators::isDurationOrEmpty)
    @JvmField val DNS_OPTIMISTIC = bool("dns_optimistic", false)
    @JvmField val DNS_OPTIMISTIC_TIMEOUT = string("dns_optimistic_timeout", "", SettingValidators::isDurationOrEmpty)
    @JvmField val DNS_DISABLE_CACHE = bool("dns_disable_cache", false)
    @JvmField val DNS_DISABLE_EXPIRE = bool("dns_disable_expire", false)
    @JvmField val DNS_PERSIST_CACHE = bool("dns_persist_cache", true)
    @JvmField val DNS_REVERSE_MAPPING = bool("dns_reverse_mapping", false)
    // Retired: the structured DNS settings are the only writer now. The key is kept in
    // the form for backup compatibility and migrated away on the next settings write.
    @JvmField val USE_DNS_OBJECT = bool("use_dns_object", false)
    @JvmField val DNS_OBJECT = string("dns_object", """{"servers":[{"tag":"dns-direct","type":"https","server":"dns.alidns.com","domain_resolver":"hosts"},{"tag":"dns-remote","type":"https","server":"dns.google","domain_resolver":"hosts","detour":"proxy"},{"tag":"udp-dns","type":"udp","server":"dns.alidns.com","domain_resolver":"hosts"},{"tag":"local","type":"local"},{"tag":"fakeip","type":"fakeip","inet4_range":"198.18.0.0/15"},{"tag":"hosts","type":"hosts","predefined":{"dns.alidns.com":["223.5.5.5","223.6.6.6"],"dns.google":["8.8.8.8","8.8.4.4"]}}],"rules":[{"clash_mode":"Global","query_type":"AAAA","action":"predefined"},{"clash_mode":"Global","action":"route","server":"dns-remote"},{"clash_mode":"Direct","action":"route","server":"dns-direct"},{"rule_set":["geosite-private"],"action":"route","server":"local"},{"query_type":["SVCB","HTTPS"],"action":"reject"},{"domain":"lancache.steamcontent.com","domain_suffix":"market.xiaomi.com","action":"route","server":"dns-direct"},{"rule_set":["geosite-gfw","geosite-category-ai-!cn","geosite-telegram","geosite-github","geosite-twitter","geosite-youtube","geosite-google"],"query_type":["A","AAAA"],"action":"route","server":"fakeip"},{"rule_set":["geosite-cn","geosite-geolocation-cn"],"action":"route","server":"udp-dns"}],"final":"dns-direct","timeout":"2s","cache_capacity":4096,"independent_cache":true}""")

    // ------------------------------------------------------------------------------------------------ presets

    @JvmField val MUX_PROTOCOL = oneOf("mux_protocol", "smux", MUX_PROTOCOLS)
    @JvmField val MUX_MODE = oneOf("mux_mode", "max_streams", MUX_MODES)
    @JvmField val MUX_CONCURRENCY = int("mux_concurrency", 8) { it >= 0 }
    @JvmField val MUX_MAX_CONNECTIONS = int("mux_max_connections", 4) { it >= 0 }
    @JvmField val MUX_MIN_STREAMS = int("mux_min_streams", 4) { it >= 0 }
    @JvmField val MUX_PADDING = bool("mux_padding", false)
    @JvmField val MUX_BRUTAL = bool("mux_brutal", false)
    @JvmField val MUX_BRUTAL_UP_MBPS = int("mux_brutal_up_mbps", 0) { it >= 0 }
    @JvmField val MUX_BRUTAL_DOWN_MBPS = int("mux_brutal_down_mbps", 0) { it >= 0 }
    @JvmField val MUX_DEFAULT_ON = bool("mux_default_on", false)
    @JvmField val FRAGMENT_DEFAULT_ON = bool("fragment_default_on", false)
    @JvmField val FRAGMENT_IMPLEMENTATION = oneOf("fragment_implementation", "built-in", FRAGMENT_IMPLEMENTATIONS)
    @JvmField val FRAGMENT_SIZE = string("fragment_size", "10-100", SettingValidators::isRangeOrEmpty)
    @JvmField val FRAGMENT_SLEEP = string("fragment_sleep", "2-5", SettingValidators::isRangeOrEmpty)
    @JvmField val TLS_TRICKS_DEFAULT_ON = bool("tls_tricks_default_on", false)
    @JvmField val UTLS_FINGERPRINT = string("utlsFingerprint", "")
    @JvmField val H2_IDLE_TIMEOUT = string("h2_idle_timeout", "", SettingValidators::isDurationOrEmpty)
    @JvmField val H2_KEEP_ALIVE_PERIOD = string("h2_keep_alive_period", "", SettingValidators::isDurationOrEmpty)
    @JvmField val H2_STREAM_RECEIVE_WINDOW = string("h2_stream_receive_window", "")
    @JvmField val H2_CONNECTION_RECEIVE_WINDOW = string("h2_connection_receive_window", "")
    @JvmField val H2_MAX_CONCURRENT_STREAMS = int("h2_max_concurrent_streams", 0) { it >= 0 }
    @JvmField val QUIC_INITIAL_PACKET_SIZE = int("quic_initial_packet_size", 0) { it >= 0 }
    @JvmField val QUIC_DISABLE_PATH_MTU_DISCOVERY = bool("quic_disable_path_mtu_discovery", false)

    // ------------------------------------------------------------------------------------------------ testing

    @JvmField val TEST_URL = string("test_url", "https://cp.cloudflare.com/") { it.isNotBlank() }
    @JvmField val URL_TEST_TIMEOUT_MS = int("url_test_timeout_ms", 3000) { it > 0 }
    @JvmField val TEST_CONCURRENT = int("test_concurrent", 10) { it > 0 }
    @JvmField val DIRECT_TEST_URL = string("direct_test_url", "")
    /** The exit country of the running connection (widget/ExitIp.kt); off never asks a lookup service on its own. */
    @JvmField val EXIT_COUNTRY_LOOKUP = bool("exit_country_lookup", true)
    /** "auto" or one service id of ExitIp; an id this build does not know (a newer desktop's) runs as "auto". */
    @JvmField val EXIT_LOOKUP_PROVIDER = string("exit_lookup_provider", "auto")
    /** 0 download + upload, 1 download, 2 upload, 3 simple download, 4 country (Const.hpp:39-49). */
    @JvmField val SPEED_TEST_MODE = int("speed_test_mode", 0) { it in 0..4 }
    @JvmField val SPEED_TEST_TIMEOUT_MS = int("speed_test_timeout_ms", 5000) { it > 0 }
    @JvmField val SIMPLE_DL_URL = string("simple_dl_url", "https://cachefly.cachefly.net/1mb.test") {
        SpeedTestSettings.isValidHttpUrl(it)
    }

    // ------------------------------------------------------------------------------------------------ subscriptions

    /** Empty means the app's own user agent. */
    @JvmField val USER_AGENT2 = string("user_agent2", "")
    @JvmField val NET_USE_PROXY = bool("net_use_proxy", false)
    @JvmField val NET_INSECURE = bool("net_insecure", false)
    /** Sign-encoded minutes: negative is off. */
    @JvmField val SUB_AUTO_UPDATE = int("sub_auto_update", -30)
    /** Epoch seconds. */
    @JvmField val SUB_AUTO_UPDATE_LAST = long("sub_auto_update_last", 0L) { it >= 0 }
    @JvmField val SUB_CLEAR = bool("sub_clear", false)
    @JvmField val SUB_SHOW_CHANGE_POPUP = bool("sub_show_change_popup", true)
    @JvmField val SUB_SEND_HWID = bool("sub_send_hwid", false)
    /** `key=value` pairs separated by commas. */
    @JvmField val SUB_CUSTOM_HWID_PARAMS = string("sub_custom_hwid_params", "")
    @JvmField val ALLOW_STOPPING_ACTIVE_PROFILE = bool("allow_stopping_active_profile", false)
    /** [SubTlsVersion] / [SubHttpVersion] values (SettingsRepo.h sub_tls_version, sub_http_version). */
    @JvmField val SUB_TLS_VERSION = int("sub_tls_version", 0) { it in 0..2 }
    @JvmField val SUB_HTTP_VERSION = int("sub_http_version", 0) { it in 0..1 }
    /** Follow a server's profile-update-interval instead of sub_auto_update's minutes. */
    @JvmField val SUB_RESPECT_SERVER_INTERVAL = bool("sub_respect_server_interval", false)

    // ------------------------------------------------------------------------------------------------ warp

    @JvmField val ENABLE_WARP = bool("enable_warp", false)
    @JvmField val WARP_MODE = oneOf("warp_mode", "wireguard", WARP_MODES)
    @JvmField val WARP_EP = string("warp_ep", "")
    @JvmField val WARP_PRIVATE_KEY = string("warp_private_key", "")
    @JvmField val WARP_PUBLIC_KEY = string("warp_public_key", "")
    @JvmField val WARP_IFC_ADDRS = stringList("warp_ifc_addrs", emptyList())
    @JvmField val WARP_RESERVED = stringList("warp_reserved", emptyList())
    /** AmneziaWG I1-I5 of warp_mode "amnezia", generated with the identity so config builds need no core call. */
    @JvmField val WARP_AMNEZIA_PACKETS = stringList("warp_amnezia_packets", emptyList())

    // ------------------------------------------------------------------------------------------------ core

    /** Android "warn" (decision D9; desktop "info"). */
    @JvmField val LOG_LEVEL = oneOf("log_level", "warn", LOG_LEVELS)
    /**
     * The live traffic graph (SettingsRepo.h traffic_graph_*): hidden line keys ("proxy", "direct", the desktop's
     * "route:<id>" and "aux:<id>"), hidden directions (bit 0 download, bit 1 upload), the 1m/2m/5m/10m window.
     */
    @JvmField val TRAFFIC_GRAPH_HIDDEN = stringList("traffic_graph_hidden", emptyList())
    @JvmField val TRAFFIC_GRAPH_HIDDEN_DIRS = int("traffic_graph_hidden_dirs", 0) { it in 0..3 }
    @JvmField val TRAFFIC_GRAPH_RANGE = int("traffic_graph_range", 1) { it in 0..3 }
    @JvmField val TRAFFIC_GRAPH_SMOOTH = bool("traffic_graph_smooth", true)
    @JvmField val TRAFFIC_GRAPH_MARKERS = bool("traffic_graph_markers", true)
    /** Sign-encoded port: at most 0 is off. */
    @JvmField val CORE_BOX_CLASH_API = int("core_box_clash_api", -9090) { it in -65535..65535 }
    @JvmField val CORE_BOX_CLASH_LISTEN_ADDR = string("core_box_clash_listen_addr", LOOPBACK_ADDRESS) { it.isNotBlank() }
    @JvmField val CORE_BOX_CLASH_API_SECRET = string("core_box_clash_api_secret", "")
    /**
     * The sing-box API / dashboard port, sign-encoded like core_box_clash_api (at most 0 is off). Android serves the
     * dashboard by default, where it stands in for the desktop's stats panels (desktop -9091).
     */
    @JvmField val CORE_BOX_API_PORT = int("core_box_api_port", 9090) { it in -65535..65535 }
    /** Generated on first use when empty (SettingsRepo.cpp:15-19). */
    @JvmField val CORE_BOX_API_SECRET = string("core_box_api_secret", "")
    @JvmField val CORE_DNS_IN_PORT = int("core_dns_in_port", 5533, SettingValidators::isPort)
    @JvmField val SKIP_CERT = bool("skip_cert", false)
    @JvmField val USE_MOZILLA_CERTS = bool("use_mozilla_certs", false)
    @JvmField val ENABLE_NTP = bool("enable_ntp", false)
    @JvmField val NTP_SERVER_ADDRESS = string("ntp_server_address", "")
    @JvmField val NTP_SERVER_PORT = int("ntp_server_port", 0) { it in 0..65535 }
    @JvmField val NTP_INTERVAL = string("ntp_interval", "", SettingValidators::isDurationOrEmpty)
    @JvmField val NTP_OUTBOUND = oneOf("ntp_outbound", "direct", NTP_OUTBOUNDS)

    /**
     * `runningRoute`: the route profile in use before ADR 0002 made routes one global table. Nothing
     * registers it any more, but an old install's document and an old container still name it, so the
     * backup filters below keep treating it as device-local (never exported, never restored). Declared
     * before [ANDROID_KEYS] because a property initializer may only read properties declared above it.
     */
    @JvmField
    val LEGACY_RUNNING_ROUTE: String = "runningRoute"

    /**
     * The Android-only keys of the same table (camelCase, never read by the desktop).
     *
     * This is the authority for the three-way list that
     * `tools/diagnostics/settings_key_lists_contract.py` checks: this set, the restore merge in
     * `io.flrone.bridge.FlroneRoomSnapshot.ANDROID_ONLY_SETTINGS` and Dart's `backupAndroidKeys`
     * (`flutter/lib/services/backup_write.dart`) must be equal. [LEGACY_RUNNING_ROUTE] is the one
     * legacy row: the pre-ADR-0002 route selection no longer has a registry entry, but an old
     * install's `settings.json` and containers still carry it, so the backup filters keep it out.
     */
    @JvmField
    val ANDROID_KEYS: Set<String> = setOf(
        Key.SERVICE_MODE, Key.PROXY_APPS, Key.BYPASS_MODE, Key.INDIVIDUAL, Key.APPEND_HTTP_PROXY, Key.HTTP_PROXY_BYPASS,
        Key.METERED_NETWORK, Key.ALLOW_BYPASS, Key.WAKE_RESET_CONNECTIONS, Key.NETWORK_CHANGE_RESET_CONNECTIONS,
        Key.SHOW_DIRECT_SPEED, Key.SHOW_PROXY_SPEED, Key.SHOW_GROUP_IN_NOTIFICATION, Key.NOTIFICATION_ACTIONS,
        Key.NOTIFICATION_TITLE_PREFIX, Key.NOTIFICATION_TITLE_TEMPLATE, Key.NOTIFICATION_CONTENT_TEMPLATE,
        Key.SHOW_TRAFFIC_TOTAL,
        Key.USE_SYSTEM_THEME, Key.APP_THEME, Key.NIGHT_THEME, Key.AMOLED_THEME, Key.APP_LANGUAGE,
        Key.GROUP_LAYOUT_MODE, Key.COMPACT_PROFILE_ROWS, Key.COMPACT_GROUP_CARDS,
        Key.HIDE_FROM_RECENT_APPS, Key.LOG_BUF_SIZE, Key.LOG_FONT_SIZE, Key.APP_TLS_VERSION,
        Key.WEBDAV_SERVER, Key.WEBDAV_USERNAME, Key.WEBDAV_PASSWORD, Key.WEBDAV_PATH, Key.DEVICE_ID, Key.DEVICE_NAME,
        Key.PROFILE_CURRENT, Key.RUNNING_PROFILES, LEGACY_RUNNING_ROUTE, Key.PROFILE_ID, Key.PREVIEW_HINT_DISMISSED_VERSION,
        Key.UPDATE_CHECK_AUTO, Key.UPDATE_SKIPPED_VERSION_CODE, Key.RESUME_AFTER_UPDATE, Key.BATTERY_PROMPT_SHOWN,
        Key.LOG_EXPORT_REDACT, Key.HWID_FALLBACK, Key.WIFI_PERMISSION_ASKED, Key.SERVICE_ERROR,
        Key.SERVICE_ERROR_DNS, Key.SERVICE_ERROR_GEO, Key.SERVICE_ERROR_RULE_SETS, Key.START_WITHOUT_RULE_SETS,
    )

    /**
     * Keys a backup never exports and a restore never overwrites (R10 §8.3). core_box_api_port is one: the desktop
     * keeps it off by default and Android on, so neither side's backup should flip the other's dashboard.
     *
     * The three-way contract is `tools/diagnostics/settings_key_lists_contract.py`: this set,
     * `FlroneRoomSnapshot.DEVICE_LOCAL_SETTINGS` (equal) and Dart's `backupDeviceLocalKeys`
     * (equal plus the four preference-document keys that are not settings rows at all).
     */
    @JvmField
    val DEVICE_LOCAL_KEYS: Set<String> = setOf(
        Key.WEBDAV_SERVER, Key.WEBDAV_USERNAME, Key.WEBDAV_PASSWORD, Key.WEBDAV_PATH, Key.DEVICE_ID, Key.DEVICE_NAME,
        Key.BATTERY_PROMPT_SHOWN, Key.HWID_FALLBACK, Key.RESUME_AFTER_UPDATE, Key.UPDATE_SKIPPED_VERSION_CODE,
        Key.WIFI_PERMISSION_ASKED, Key.SERVICE_ERROR, Key.SERVICE_ERROR_DNS, Key.SERVICE_ERROR_GEO,
        Key.SERVICE_ERROR_RULE_SETS, Key.START_WITHOUT_RULE_SETS, Key.RUNNING_PROFILES, LEGACY_RUNNING_ROUTE,
        CORE_BOX_API_PORT.key,
    )

    // ------------------------------------------------------------------------------------------------ lookup

    /** Every registered key, in declaration order. */
    @JvmStatic
    val all: List<Setting<*>> get() = entries

    private val byKey: Map<String, Setting<*>> by lazy { entries.associateBy { it.key } }

    @JvmStatic
    fun find(key: String): Setting<*>? = byKey[key]

    /** The encoded default of a registered key, null for any other key. */
    @JvmStatic
    fun defaultOf(key: String): String? = byKey[key]?.encodedDefault

    /** Whether log_level [level] lets a line of [lineLevel] through; an unknown [level] counts as the default. */
    @JvmStatic
    fun logAllows(level: String, lineLevel: String): Boolean {
        val current = LOG_LEVELS.indexOf(level).takeIf { it >= 0 } ?: LOG_LEVELS.indexOf(LOG_LEVEL.default)
        return LOG_LEVELS.indexOf(lineLevel) >= current
    }

    /** An inbound address counts as LAN access unless it is a loopback one (mainwindow_setup.cpp:742). */
    @JvmStatic
    fun isLoopbackAddress(address: String): Boolean {
        val a = address.trim().removePrefix("[").removeSuffix("]")
        return a.isEmpty() || a == "localhost" || a == "::1" || a.startsWith("127.")
    }
}

/** The desktop's input checks (dialog_vpn_settings.cpp:20-41, generate.cpp IsValidDuration, dialog_preset_settings.cpp). */
object SettingValidators {

    private val DURATION = Regex("^(?:\\d+(?:\\.\\d+)?(?:ns|us|ms|s|m|h|d))+$")
    private val RANGE = Regex("^[0-9]+(-[0-9]+)?$")

    @JvmStatic
    fun isPort(port: Int): Boolean = port in 1..65535

    @JvmStatic
    fun isPort(text: String): Boolean = text.trim().toIntOrNull()?.let(::isPort) == true

    @JvmStatic
    fun isDuration(text: String): Boolean = DURATION.matches(text)

    @JvmStatic
    fun isDurationOrEmpty(text: String): Boolean = text.isEmpty() || isDuration(text)

    /** A fragment size / sleep: `n` or `min-max`. */
    @JvmStatic
    fun isRangeOrEmpty(text: String): Boolean = text.isEmpty() || RANGE.matches(text)

    /** `address/prefix` of the requested family (IsValidCIDR). */
    @JvmStatic
    fun isCidr(text: String, ipv6: Boolean): Boolean {
        val parts = text.trim().split('/')
        if (parts.size != 2) return false
        // netip.ParsePrefix and Validation.cidr both require plain decimal bits:
        // Kotlin's toIntOrNull also accepts "+8", which the kernel refuses.
        val bits = parts[1].trim()
        if (!bits.all { it in '0'..'9' } || bits.isEmpty()) return false
        if (bits.length > 1 && bits.startsWith('0')) return false
        val prefix = bits.toIntOrNull() ?: return false
        val address = parts[0].trim()
        return if (ipv6) {
            address.contains(':') && Hosts.parseIpv6(address) != null && prefix in 0..128
        } else {
            !address.contains(':') && address.contains('.') && Hosts.parseIpv4(address) != null && prefix in 0..32
        }
    }

    /** An address or CIDR of either family that does not cover every address (IsValidRange + the /0 check). */
    @JvmStatic
    fun isPrivateRange(text: String): Boolean {
        val range = text.trim()
        if (!range.contains('.') && !range.contains(':')) return false
        val parts = range.split('/')
        if (parts.size > 2) return false
        val ipv6 = parts[0].contains(':')
        if (parts.size == 1) return if (ipv6) Hosts.parseIpv6(parts[0]) != null else Hosts.parseIpv4(parts[0]) != null
        return isCidr(range, ipv6) && parts[1].trim().toInt() > 0
    }

    /** Hosts-file lines `address name…` (ParsePredefinedDNS). */
    @JvmStatic
    fun isPredefinedDns(lines: List<String>): Boolean =
        io.nekohasekai.sagernet.data.config.PredefinedDns.parse(lines) != null

    /** Non-blank lines of a multi-line editor. */
    @JvmStatic
    fun lines(text: String?): List<String> = text.orEmpty().lines().map { it.trim() }.filter { it.isNotEmpty() }
}
