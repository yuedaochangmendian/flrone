// SettingsRegistry's default and decoding table for the settings the config
// build reads (log / certificate / mixed / TUN / DNS / route / API / cache).
//
// Kotlin owns the settings document (ADR 0006 stage C2): SettingsJsonStore
// stores every row as desktop-encoded text, and SettingsRegistry.Setting.read()
// decodes the row, falling back to the registered default when the row is
// missing or the stored value fails its validator. This file mirrors that
// contract for the subset the Go config input layer consumes.
//
// The rows SettingsRegistry declares are generated into
// settings_defaults_table.go by tools/gen_settings_defaults.py, so kind,
// default and validator come from one Kotlin source. This file keeps the value
// helpers and decoders, plus the Android-only rows DataStore declares directly
// (they are not SettingsRegistry members). A key the builder needs must exist
// in one of those two tables; keys outside them are never read.
package mobile

import (
	"encoding/json"
	"math"
	"net/netip"
	"regexp"
	"strconv"
	"strings"
)

type configSettingKind uint8

const (
	configSettingBool configSettingKind = iota
	configSettingInt
	configSettingLong
	configSettingString
	configSettingStringList
)

// configSettingDefinition is one row of the ported table. Exactly one default
// field and one validator field is meaningful for a given kind; the helpers
// below keep those pairs in sync.
type configSettingDefinition struct {
	key  string
	kind configSettingKind

	boolDefault   bool
	intDefault    int
	longDefault   int64
	stringDefault string
	listDefault   []string

	validInt    func(int) bool
	validLong   func(int64) bool
	validString func(string) bool
	validList   func([]string) bool
}

func configBoolSetting(key string, def bool) configSettingDefinition {
	return configSettingDefinition{key: key, kind: configSettingBool, boolDefault: def}
}

func configIntSetting(key string, def int, valid func(int) bool) configSettingDefinition {
	return configSettingDefinition{key: key, kind: configSettingInt, intDefault: def, validInt: valid}
}

func configLongSetting(key string, def int64, valid func(int64) bool) configSettingDefinition {
	return configSettingDefinition{key: key, kind: configSettingLong, longDefault: def, validLong: valid}
}

func configStringSetting(key string, def string, valid func(string) bool) configSettingDefinition {
	return configSettingDefinition{key: key, kind: configSettingString, stringDefault: def, validString: valid}
}

func configStringListSetting(key string, def []string, valid func([]string) bool) configSettingDefinition {
	return configSettingDefinition{key: key, kind: configSettingStringList, listDefault: def, validList: valid}
}

// configSettingDefinitions follows SettingsRegistry.kt's declaration order for
// the desktop keys, then the Android-only keys this layer needs. Adding a key
// here is the only way a simple-config input read can mention it.
// configSettingDefinitions is the table configBuild reads. The rows that mirror
// SettingsRegistry.kt are generated into settings_defaults_table.go by
// tools/gen_settings_defaults.py; only the Android-only rows SettingsRegistry
// does not declare stay hand-written here.
var configSettingDefinitions = append(
	append([]configSettingDefinition(nil), generatedConfigSettingDefinitions...),
	androidOnlyConfigSettingDefinitions...,
)

// androidOnlyConfigSettingDefinitions are rows DataStore declares directly
// rather than through SettingsRegistry; they are read from settings.json like
// every other row.
var androidOnlyConfigSettingDefinitions = []configSettingDefinition{
	// ------------------------------------------------------------------ tun
	configBoolSetting("proxyApps", false),
	configBoolSetting("bypassMode", true),
	configStringSetting("individual", "", nil),
	configBoolSetting("appendHttpProxy", false),
	configStringSetting("httpProxyBypass", "", nil),

	// ------------------------------------------------------ Android-only keys
	configStringSetting("serviceMode", "vpn", configOneOf("vpn", "proxy")),
	configStringSetting("flrone_outbound_mode", "rule", configOneOf("rule", "global", "direct")),
	configLongSetting("profileId", 0, nil),
	configLongSetting("startWithoutRuleSets", 0, nil),
}

var configSettingDefinitionsByKey = func() map[string]configSettingDefinition {
	index := make(map[string]configSettingDefinition, len(configSettingDefinitions))
	for _, definition := range configSettingDefinitions {
		index[definition.key] = definition
	}
	return index
}()

// configSettingDefault returns the registered default in its typed Go form.
// The slice is copied so a caller cannot mutate the table.
func configSettingDefault(key string) (any, bool) {
	definition, ok := configSettingDefinitionsByKey[key]
	if !ok {
		return nil, false
	}
	switch definition.kind {
	case configSettingBool:
		return definition.boolDefault, true
	case configSettingInt:
		return definition.intDefault, true
	case configSettingLong:
		return definition.longDefault, true
	case configSettingString:
		return definition.stringDefault, true
	case configSettingStringList:
		// A copy, and never nil: the Kotlin default is a real empty list and the
		// decoded form of a stored [] is one too.
		return append([]string{}, definition.listDefault...), true
	}
	return nil, false
}

// configSettingEncodedDefault returns the desktop-encoded default, the exact
// value SettingsRegistry.defaultOf(key) answers in Kotlin.
func configSettingEncodedDefault(key string) (string, bool) {
	definition, ok := configSettingDefinitionsByKey[key]
	if !ok {
		return "", false
	}
	switch definition.kind {
	case configSettingBool:
		return strconv.FormatBool(definition.boolDefault), true
	case configSettingInt:
		return strconv.Itoa(definition.intDefault), true
	case configSettingLong:
		return strconv.FormatInt(definition.longDefault, 10), true
	case configSettingString:
		return definition.stringDefault, true
	case configSettingStringList:
		values := definition.listDefault
		if values == nil {
			values = []string{}
		}
		encoded, err := json.Marshal(values)
		if err != nil {
			return "", false
		}
		return string(encoded), true
	}
	return "", false
}

// configSettingDefaults returns every registered key's encoded default as one
// hand-checkable table.
func configSettingDefaults() map[string]string {
	defaults := make(map[string]string, len(configSettingDefinitions))
	for _, definition := range configSettingDefinitions {
		if encoded, ok := configSettingEncodedDefault(definition.key); ok {
			defaults[definition.key] = encoded
		}
	}
	return defaults
}

// decodeConfigSetting mirrors SettingsRegistry.Setting.decode: the typed value,
// or false when the raw desktop-encoded row is not acceptable for this key.
func decodeConfigSetting(key, raw string) (any, bool) {
	definition, ok := configSettingDefinitionsByKey[key]
	if !ok {
		return nil, false
	}
	switch definition.kind {
	case configSettingBool:
		switch raw {
		case "true", "1":
			return true, true
		case "false", "0":
			return false, true
		}
		return nil, false
	case configSettingInt:
		parsed, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 32)
		if err != nil {
			return nil, false
		}
		value := int(parsed)
		if definition.validInt != nil && !definition.validInt(value) {
			return nil, false
		}
		return value, true
	case configSettingLong:
		parsed, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
		if err != nil {
			return nil, false
		}
		if definition.validLong != nil && !definition.validLong(parsed) {
			return nil, false
		}
		return parsed, true
	case configSettingString:
		if definition.validString != nil && !definition.validString(raw) {
			return nil, false
		}
		return raw, true
	case configSettingStringList:
		values, ok := decodeConfigStringList(raw)
		if !ok {
			return nil, false
		}
		if definition.validList != nil && !definition.validList(values) {
			return nil, false
		}
		return values, true
	}
	return nil, false
}

// decodeConfigStringList is SettingsStore.decodeList: a JSON array, where each
// non-string element becomes "" (JsonValues.toStringValue). Anything else is
// invalid and the caller keeps the default.
func decodeConfigStringList(raw string) ([]string, bool) {
	var values []any
	if err := json.Unmarshal([]byte(raw), &values); err != nil {
		return nil, false
	}
	if values == nil && strings.TrimSpace(raw) == "null" {
		return nil, false
	}
	result := make([]string, 0, len(values))
	for _, value := range values {
		text, _ := value.(string)
		result = append(result, text)
	}
	return result, true
}

// settingsRowsByKey folds the settings document's rows exactly like
// SettingsJsonStore.readRows: a later duplicate key wins, an empty key is
// skipped, and a non-string JSON value is read as its text form.
func settingsRowsByKey(rows []row) map[string]string {
	values := make(map[string]string, len(rows))
	for _, settingsRow := range rows {
		key := rowString(settingsRow, "key")
		if key == "" {
			continue
		}
		values[key] = settingsRowText(settingsRow["value"])
	}
	return values
}

func settingsRowText(value any) string {
	switch typed := value.(type) {
	case nil:
		return ""
	case string:
		return typed
	case bool:
		if typed {
			return "true"
		}
		return "false"
	case float64:
		if math.IsNaN(typed) || math.IsInf(typed, 0) {
			return ""
		}
		if typed == math.Trunc(typed) && typed >= math.MinInt64 && typed <= math.MaxInt64 {
			return strconv.FormatInt(int64(typed), 10)
		}
		return strconv.FormatFloat(typed, 'g', -1, 64)
	case int:
		return strconv.Itoa(typed)
	case int64:
		return strconv.FormatInt(typed, 10)
	default:
		return ""
	}
}

func configSettingBoolValue(values map[string]string, key string) bool {
	if decoded, ok := decodeStoredSetting(values, key); ok {
		if value, typed := decoded.(bool); typed {
			return value
		}
	}
	if value, ok := configSettingDefault(key); ok {
		if typed, ok := value.(bool); ok {
			return typed
		}
	}
	return false
}

func configSettingIntValue(values map[string]string, key string) int {
	if decoded, ok := decodeStoredSetting(values, key); ok {
		if value, typed := decoded.(int); typed {
			return value
		}
	}
	if value, ok := configSettingDefault(key); ok {
		if typed, ok := value.(int); ok {
			return typed
		}
	}
	return 0
}

func configSettingLongValue(values map[string]string, key string) int64 {
	if decoded, ok := decodeStoredSetting(values, key); ok {
		if value, typed := decoded.(int64); typed {
			return value
		}
	}
	if value, ok := configSettingDefault(key); ok {
		if typed, ok := value.(int64); ok {
			return typed
		}
	}
	return 0
}

func configSettingStringValue(values map[string]string, key string) string {
	if decoded, ok := decodeStoredSetting(values, key); ok {
		if value, typed := decoded.(string); typed {
			return value
		}
	}
	if value, ok := configSettingDefault(key); ok {
		if typed, ok := value.(string); ok {
			return typed
		}
	}
	return ""
}

func configSettingStringListValue(values map[string]string, key string) []string {
	if decoded, ok := decodeStoredSetting(values, key); ok {
		if value, typed := decoded.([]string); typed {
			return value
		}
	}
	if value, ok := configSettingDefault(key); ok {
		if typed, ok := value.([]string); ok {
			return append([]string{}, typed...)
		}
	}
	return nil
}

// decodeStoredSetting reads one row and applies the SettingsRegistry fallback:
// missing or invalid both leave ok false so the caller uses the default.
func decodeStoredSetting(values map[string]string, key string) (any, bool) {
	raw, present := values[key]
	if !present {
		return nil, false
	}
	return decodeConfigSetting(key, raw)
}

// simpleConfigSettings is the typed settings subset a simple config build
// reads. Every field is named after its Kotlin DataStore property; the comment
// above each group names the SettingsRegistry keys behind it.
type simpleConfigSettings struct {
	// log: log_level
	LogLevel string

	// ntp: enable_ntp, ntp_server_address, ntp_server_port, ntp_interval,
	// ntp_outbound
	NTPEnabled    bool
	NTPServer     string
	NTPServerPort int
	NTPInterval   string
	NTPOutbound   string

	// certificate: skip_cert (BuildContext), use_mozilla_certs
	SkipCert        bool
	UseMozillaCerts bool

	// mixed inbound: inbound_address, inbound_socks_port, disable_mixed_inbound,
	// random_inbound_port, inbound_auth, inbound_user, inbound_pass
	InboundAddress      string
	InboundSocksPort    int
	DisableMixedInbound bool
	RandomInboundPort   bool
	InboundAuth         bool
	InboundUser         string
	InboundPass         string

	// per-app / system HTTP proxy: proxyApps, bypassMode, individual,
	// appendHttpProxy, httpProxyBypass
	ProxyApps       bool
	PerAppBypass    bool
	Individual      string
	AppendHTTPProxy bool
	HTTPProxyBypass string

	// tun: vpn_mtu, vpn_ipv6, vpn_tun_ipv4_cidr, vpn_tun_ipv6_cidr,
	// disable_private_range_bypass, vpn_private_ranges, enable_tun_routing,
	// enable_warp, mux_default_on
	VPNMtu                    int
	VPNIPv6                   bool
	VPNTunIPv4CIDR            string
	VPNTunIPv6CIDR            string
	DisablePrivateRangeBypass bool
	VPNPrivateRanges          []string
	EnableTunRouting          bool
	EnableWarp                bool
	MuxDefaultOn              bool

	// dns: remote_dns, remote_dns_disable_ipv6, direct_dns,
	// direct_dns_disable_ipv6, core_box_underlying_dns, dns_final_out,
	// enable_dns_routing, fakedns, fakeip_disable_ipv6, dns_fakeip_scoped, dns_use_hosts,
	// dns_predefined_enable, dns_predefined_rules, dns_cache_capacity,
	// dns_query_timeout, dns_optimistic, dns_optimistic_timeout,
	// dns_disable_cache, dns_disable_expire, dns_persist_cache,
	// dns_reverse_mapping, use_dns_object, dns_object, test_url,
	// direct_test_url
	RemoteDNS            string
	RemoteDNSDisableIPv6 bool
	DirectDNS            string
	DirectDNSDisableIPv6 bool
	CoreBoxUnderlyingDNS string
	DNSFinalOut          string
	EnableDNSRouting     bool
	FakeDNS              bool
	FakeIPDisableIPv6    bool
	DNSUseHosts          bool
	DNSPredefinedEnable  bool
	DNSPredefinedRules   []string
	DNSCacheCapacity     int
	DNSQueryTimeout      string
	DNSOptimistic        bool
	DNSOptimisticTimeout string
	DNSDisableCache      bool
	DNSDisableExpire     bool
	DNSPersistCache      bool
	DNSReverseMapping    bool
	UseDNSObject         bool
	DNSObject            string

	// testing: test_url, direct_test_url
	TestURL       string
	DirectTestURL string

	// route: outbound_domain_strategy, domain_strategy, ruleset_mirror,
	// adblock_enable
	OutboundDomainStrategy string
	DomainStrategy         string
	RuleSetMirror          int
	AdblockEnable          bool

	// presets: mux_protocol, mux_mode, mux_concurrency, mux_max_connections,
	// mux_min_streams, mux_padding, mux_brutal, mux_brutal_up_mbps,
	// mux_brutal_down_mbps, mux_default_on, fragment_default_on,
	// fragment_implementation, fragment_size, fragment_sleep,
	// tls_tricks_default_on, utls_fingerprint, h2_idle_timeout,
	// h2_keep_alive_period, h2_stream_receive_window,
	// h2_connection_receive_window, h2_max_concurrent_streams,
	// quic_initial_packet_size, quic_disable_path_mtu_discovery
	MuxProtocol            string
	MuxMode                string
	MuxConcurrency         int
	MuxMaxConnections      int
	MuxMinStreams          int
	MuxPadding             bool
	MuxBrutal              bool
	MuxBrutalUpMbps        int
	MuxBrutalDownMbps      int
	FragmentDefaultOn      bool
	FragmentImplementation string
	FragmentSize           string
	FragmentSleep          string
	TLSTricksDefaultOn     bool
	// The global TLS-spoof default: a route rule that names none inherits it.
	TLSSpoof          string
	TLSSpoofMethod    string
	TLSSpoofDefaultOn bool
	// Rule-set refresh interval in minutes; negative means "on start only".
	RouteAutoUpdate int
	// Which routing table the build selects; carried so the route read does not
	// re-read the settings document.
	CurrentRouteID              int64
	UtlsFingerprint             string
	H2IdleTimeout               string
	H2KeepAlivePeriod           string
	H2StreamReceiveWindow       string
	H2ConnectionReceiveWindow   string
	H2MaxConcurrentStreams      int
	QuicInitialPacketSize       int
	QuicDisablePathMTUDiscovery bool

	// warp: warp_mode, warp_ep, warp_private_key, warp_public_key,
	// warp_ifc_addrs, warp_reserved, warp_amnezia_packets
	WarpMode           string
	WarpEp             string
	WarpPrivateKey     string
	WarpPublicKey      string
	WarpIfcAddrs       []string
	WarpReserved       []string
	WarpAmneziaPackets []string

	// api: core_box_api_port, core_box_api_secret, core_box_clash_api,
	// core_box_clash_listen_addr, core_box_clash_api_secret, core_dns_in_port
	CoreBoxAPIPort         int
	CoreBoxAPISecret       string
	CoreBoxClashAPI        int
	CoreBoxClashListenAddr string
	CoreBoxClashAPISecret  string
	CoreDNSInPort          int
}

// MixedInboundEnabled mirrors DataStore.mixedInboundDisabled: disabling the
// mixed inbound applies only in VPN mode; the proxy-only service mode needs it.
func (settings simpleConfigSettings) MixedInboundEnabled(mode serviceMode) bool {
	return !settings.DisableMixedInbound || mode == serviceModeProxy
}

// BypassLan mirrors GeneratorSettings.bypassLan: !disable_private_range_bypass.
func (settings simpleConfigSettings) BypassLan() bool {
	return !settings.DisablePrivateRangeBypass
}

// ClashAPIEnabled mirrors GeneratorSettings.clashApiEnabled: a positive
// core_box_clash_api turns the API on.
func (settings simpleConfigSettings) ClashAPIEnabled() bool {
	return settings.CoreBoxClashAPI > 0
}

// ClashAPIPort mirrors SettingsMapper: the magnitude of the sign-encoded row.
func (settings simpleConfigSettings) ClashAPIPort() int {
	if settings.CoreBoxClashAPI > 0 {
		return settings.CoreBoxClashAPI
	}
	return -settings.CoreBoxClashAPI
}

// loadSimpleConfigSettings turns the settings document rows into the typed
// subset. Missing rows and rows that fail their validator both take the
// registered default, exactly like SettingsRegistry.Setting.read.
func loadSimpleConfigSettings(rows []row) simpleConfigSettings {
	return loadSimpleConfigSettingsFromValues(settingsRowsByKey(rows))
}

func loadSimpleConfigSettingsFromValues(values map[string]string) simpleConfigSettings {
	return simpleConfigSettings{
		LogLevel: configSettingStringValue(values, "log_level"),

		NTPEnabled:    configSettingBoolValue(values, "enable_ntp"),
		NTPServer:     configSettingStringValue(values, "ntp_server_address"),
		NTPServerPort: configSettingIntValue(values, "ntp_server_port"),
		NTPInterval:   configSettingStringValue(values, "ntp_interval"),
		NTPOutbound:   configSettingStringValue(values, "ntp_outbound"),

		SkipCert:        configSettingBoolValue(values, "skip_cert"),
		UseMozillaCerts: configSettingBoolValue(values, "use_mozilla_certs"),

		InboundAddress:      configSettingStringValue(values, "inbound_address"),
		InboundSocksPort:    configSettingIntValue(values, "inbound_socks_port"),
		DisableMixedInbound: configSettingBoolValue(values, "disable_mixed_inbound"),
		RandomInboundPort:   configSettingBoolValue(values, "random_inbound_port"),
		InboundAuth:         configSettingBoolValue(values, "inbound_auth"),
		InboundUser:         configSettingStringValue(values, "inbound_user"),
		InboundPass:         configSettingStringValue(values, "inbound_pass"),

		ProxyApps:       configSettingBoolValue(values, "proxyApps"),
		PerAppBypass:    configSettingBoolValue(values, "bypassMode"),
		Individual:      configSettingStringValue(values, "individual"),
		AppendHTTPProxy: configSettingBoolValue(values, "appendHttpProxy"),
		HTTPProxyBypass: configSettingStringValue(values, "httpProxyBypass"),

		VPNMtu:                    configSettingIntValue(values, "vpn_mtu"),
		VPNIPv6:                   configSettingBoolValue(values, "vpn_ipv6"),
		VPNTunIPv4CIDR:            configSettingStringValue(values, "vpn_tun_ipv4_cidr"),
		VPNTunIPv6CIDR:            configSettingStringValue(values, "vpn_tun_ipv6_cidr"),
		DisablePrivateRangeBypass: configSettingBoolValue(values, "disable_private_range_bypass"),
		VPNPrivateRanges:          configSettingStringListValue(values, "vpn_private_ranges"),
		EnableTunRouting:          configSettingBoolValue(values, "enable_tun_routing"),
		EnableWarp:                configSettingBoolValue(values, "enable_warp"),
		MuxDefaultOn:              configSettingBoolValue(values, "mux_default_on"),

		RemoteDNS:            configSettingStringValue(values, "remote_dns"),
		RemoteDNSDisableIPv6: configSettingBoolValue(values, "remote_dns_disable_ipv6"),
		DirectDNS:            configSettingStringValue(values, "direct_dns"),
		DirectDNSDisableIPv6: configSettingBoolValue(values, "direct_dns_disable_ipv6"),
		CoreBoxUnderlyingDNS: configSettingStringValue(values, "core_box_underlying_dns"),
		DNSFinalOut:          configSettingStringValue(values, "dns_final_out"),
		EnableDNSRouting:     configSettingBoolValue(values, "enable_dns_routing"),
		FakeDNS:              configSettingBoolValue(values, "fakedns"),
		FakeIPDisableIPv6:    configSettingBoolValue(values, "fakeip_disable_ipv6"),
		DNSUseHosts:          configSettingBoolValue(values, "dns_use_hosts"),
		DNSPredefinedEnable:  configSettingBoolValue(values, "dns_predefined_enable"),
		DNSPredefinedRules:   configSettingStringListValue(values, "dns_predefined_rules"),
		DNSCacheCapacity:     configSettingIntValue(values, "dns_cache_capacity"),
		DNSQueryTimeout:      configSettingStringValue(values, "dns_query_timeout"),
		DNSOptimistic:        configSettingBoolValue(values, "dns_optimistic"),
		DNSOptimisticTimeout: configSettingStringValue(values, "dns_optimistic_timeout"),
		DNSDisableCache:      configSettingBoolValue(values, "dns_disable_cache"),
		DNSDisableExpire:     configSettingBoolValue(values, "dns_disable_expire"),
		DNSPersistCache:      configSettingBoolValue(values, "dns_persist_cache"),
		DNSReverseMapping:    configSettingBoolValue(values, "dns_reverse_mapping"),
		UseDNSObject:         configSettingBoolValue(values, "use_dns_object"),
		DNSObject:            configSettingStringValue(values, "dns_object"),

		TestURL:       configSettingStringValue(values, "test_url"),
		DirectTestURL: configSettingStringValue(values, "direct_test_url"),

		OutboundDomainStrategy: configSettingStringValue(values, "outbound_domain_strategy"),
		DomainStrategy:         configSettingStringValue(values, "domain_strategy"),
		RuleSetMirror:          configSettingIntValue(values, "ruleset_mirror"),
		AdblockEnable:          configSettingBoolValue(values, "adblock_enable"),

		MuxProtocol:                 configSettingStringValue(values, "mux_protocol"),
		MuxMode:                     configSettingStringValue(values, "mux_mode"),
		MuxConcurrency:              configSettingIntValue(values, "mux_concurrency"),
		MuxMaxConnections:           configSettingIntValue(values, "mux_max_connections"),
		MuxMinStreams:               configSettingIntValue(values, "mux_min_streams"),
		MuxPadding:                  configSettingBoolValue(values, "mux_padding"),
		MuxBrutal:                   configSettingBoolValue(values, "mux_brutal"),
		MuxBrutalUpMbps:             configSettingIntValue(values, "mux_brutal_up_mbps"),
		MuxBrutalDownMbps:           configSettingIntValue(values, "mux_brutal_down_mbps"),
		FragmentDefaultOn:           configSettingBoolValue(values, "fragment_default_on"),
		FragmentImplementation:      configSettingStringValue(values, "fragment_implementation"),
		FragmentSize:                configSettingStringValue(values, "fragment_size"),
		FragmentSleep:               configSettingStringValue(values, "fragment_sleep"),
		TLSTricksDefaultOn:          configSettingBoolValue(values, "tls_tricks_default_on"),
		TLSSpoof:                    configSettingStringValue(values, "tls_spoof"),
		TLSSpoofMethod:              configSettingStringValue(values, "tls_spoof_method"),
		TLSSpoofDefaultOn:           configSettingBoolValue(values, "tls_spoof_default_on"),
		RouteAutoUpdate:             configSettingIntValue(values, "route_auto_update"),
		CurrentRouteID:              configSettingLongValue(values, "current_route_id"),
		UtlsFingerprint:             configSettingStringValue(values, "utls_fingerprint"),
		H2IdleTimeout:               configSettingStringValue(values, "h2_idle_timeout"),
		H2KeepAlivePeriod:           configSettingStringValue(values, "h2_keep_alive_period"),
		H2StreamReceiveWindow:       configSettingStringValue(values, "h2_stream_receive_window"),
		H2ConnectionReceiveWindow:   configSettingStringValue(values, "h2_connection_receive_window"),
		H2MaxConcurrentStreams:      configSettingIntValue(values, "h2_max_concurrent_streams"),
		QuicInitialPacketSize:       configSettingIntValue(values, "quic_initial_packet_size"),
		QuicDisablePathMTUDiscovery: configSettingBoolValue(values, "quic_disable_path_mtu_discovery"),

		WarpMode:           configSettingStringValue(values, "warp_mode"),
		WarpEp:             configSettingStringValue(values, "warp_ep"),
		WarpPrivateKey:     configSettingStringValue(values, "warp_private_key"),
		WarpPublicKey:      configSettingStringValue(values, "warp_public_key"),
		WarpIfcAddrs:       configSettingStringListValue(values, "warp_ifc_addrs"),
		WarpReserved:       configSettingStringListValue(values, "warp_reserved"),
		WarpAmneziaPackets: configSettingStringListValue(values, "warp_amnezia_packets"),

		CoreBoxAPIPort:         configSettingIntValue(values, "core_box_api_port"),
		CoreBoxAPISecret:       configSettingStringValue(values, "core_box_api_secret"),
		CoreBoxClashAPI:        configSettingIntValue(values, "core_box_clash_api"),
		CoreBoxClashListenAddr: configSettingStringValue(values, "core_box_clash_listen_addr"),
		CoreBoxClashAPISecret:  configSettingStringValue(values, "core_box_clash_api_secret"),
		CoreDNSInPort:          configSettingIntValue(values, "core_dns_in_port"),
	}
}

// ---------------------------------------------------------------------------
// Validators (the stored settings registry and its declaration rules).
// ---------------------------------------------------------------------------

func configOneOf(values ...string) func(string) bool {
	allowed := make(map[string]struct{}, len(values))
	for _, value := range values {
		allowed[value] = struct{}{}
	}
	return func(text string) bool {
		_, ok := allowed[text]
		return ok
	}
}

func configNonBlank(text string) bool {
	return strings.TrimSpace(text) != ""
}

func configPort(port int) bool {
	return port >= 1 && port <= 65535
}

// configCIDR mirrors SettingValidators.isCidr: address/prefix of exactly the
// requested family. IPv4 goes through Hosts.parseIpv4, so the C-style numbers
// (short forms, leading-zero octal, 0x hex) Kotlin accepts are accepted here.
func configCIDR(ipv6 bool) func(string) bool {
	return func(text string) bool {
		parts := strings.Split(strings.TrimSpace(text), "/")
		if len(parts) != 2 {
			return false
		}
		prefix, err := strconv.Atoi(strings.TrimSpace(parts[1]))
		if err != nil {
			return false
		}
		address := strings.TrimSpace(parts[0])
		if ipv6 {
			if !strings.Contains(address, ":") || prefix < 0 || prefix > 128 {
				return false
			}
			parsed, err := netip.ParseAddr(address)
			return err == nil && parsed.Is6() && parsed.Zone() == ""
		}
		if strings.Contains(address, ":") || !strings.Contains(address, ".") || prefix < 0 || prefix > 32 {
			return false
		}
		_, ok := configHostsParseIPv4(address)
		return ok
	}
}

// configIsPrivateRange mirrors SettingValidators.isPrivateRange: an address or
// CIDR of either family that does not cover every address (/0 is refused).
func configIsPrivateRange(text string) bool {
	value := strings.TrimSpace(text)
	if !strings.ContainsAny(value, ".:") {
		return false
	}
	parts := strings.Split(value, "/")
	if len(parts) > 2 {
		return false
	}
	ipv6 := strings.Contains(parts[0], ":")
	if len(parts) == 1 {
		if !ipv6 {
			_, ok := configHostsParseIPv4(parts[0])
			return ok
		}
		parsed, err := netip.ParseAddr(parts[0])
		return err == nil && parsed.Zone() == ""
	}
	if !configCIDR(ipv6)(value) {
		return false
	}
	prefix, err := strconv.Atoi(strings.TrimSpace(parts[1]))
	return err == nil && prefix > 0
}

func configAllPrivateRanges(ranges []string) bool {
	for _, value := range ranges {
		if !configIsPrivateRange(value) {
			return false
		}
	}
	return true
}

var (
	// configDurationPattern is SettingValidators.DURATION: the stricter form the
	// settings registry enforces before a stored value reaches the generator
	// (no leading '+', no ".5s", no micro-sign units). The generator's own
	// Validation.parseDurationNs is wider; see configValidDuration.
	configDurationPattern = regexp.MustCompile(`^([0-9]+([.][0-9]+)?(ns|us|ms|s|m|h|d))+$`)
	configRangePattern    = regexp.MustCompile(`^[0-9]+(-[0-9]+)?$`)
)

// configDurationUnits is Validation.DURATION_UNIT_VALUES: the units sing-box's
// ParseDuration accepts, including both micro-sign code points.
var configDurationUnits = map[string]uint64{
	"ns": 1, "us": 1000, "µs": 1000, "μs": 1000, "ms": 1000000,
	"s": 1000000000, "m": 60000000000, "h": 3600000000000, "d": 86400000000000,
}

// configParseDurationNs is Validation.parseDurationNs (sing-box
// common/json/badoption/internal/my_time/format.go) with the generator's
// allowNegative=false rule already applied: an optional leading '+', one or
// more number+unit segments, a decimal fraction with or without an integer
// part (".5s"), and the overflow limits of the Go parser. The returned boolean
// is "the generator would emit this value".
func configParseDurationNs(text string) (int64, bool) {
	s := []byte(strings.TrimSpace(text))
	n := len(s)
	const limit = uint64(1) << 63
	digitAt := func(index int) bool { return s[index] >= '0' && s[index] <= '9' }
	p := 0
	if p < n && (s[p] == '-' || s[p] == '+') {
		if s[p] == '-' {
			// Validation.duration's default DurationRule has allowNegative=false.
			return 0, false
		}
		p++
	}
	if n-p == 1 && s[p] == '0' {
		return 0, true
	}
	if p == n {
		return 0, false
	}
	var total uint64
	for p < n {
		var value uint64
		var fraction uint64
		scale := 1.0
		if !(s[p] == '.' || digitAt(p)) {
			return 0, false
		}
		intStart := p
		for p < n && digitAt(p) {
			if value > limit/10 {
				return 0, false
			}
			value = value*10 + uint64(s[p]-'0')
			if value > limit {
				return 0, false
			}
			p++
		}
		hasInt := p != intStart
		hasFraction := false
		if p < n && s[p] == '.' {
			p++
			fracStart := p
			overflow := false
			for p < n && digitAt(p) {
				if !overflow {
					if fraction > (limit-1)/10 {
						overflow = true
					} else {
						next := fraction*10 + uint64(s[p]-'0')
						if next > limit {
							overflow = true
						} else {
							fraction = next
							scale *= 10
						}
					}
				}
				p++
			}
			hasFraction = p != fracStart
		}
		if !hasInt && !hasFraction {
			return 0, false
		}
		unitStart := p
		for p < n && s[p] != '.' && !digitAt(p) {
			p++
		}
		if p == unitStart {
			return 0, false
		}
		unit, ok := configDurationUnits[string(s[unitStart:p])]
		if !ok {
			return 0, false
		}
		if value > limit/unit {
			return 0, false
		}
		value *= unit
		if fraction > 0 {
			value += uint64(float64(fraction) * (float64(unit) / scale))
			if value > limit {
				return 0, false
			}
		}
		total += value
		if total > limit {
			return 0, false
		}
	}
	if total > limit-1 {
		return 0, false
	}
	return int64(total), true
}

func configDurationOrEmpty(text string) bool {
	return text == "" || configDurationPattern.MatchString(text)
}

func configRangeOrEmpty(text string) bool {
	return text == "" || configRangePattern.MatchString(text)
}

// configPredefinedDNS mirrors PredefinedDns.parse's acceptance rule: every
// non-empty line is an address followed by at least one domain, with `#`
// starting a comment. The address is normalised exactly like the build (C-style
// IPv4 and bracketed/zoned IPv6 included); empty lines are skipped.
func configPredefinedDNS(lines []string) bool {
	for _, rawLine := range lines {
		line := rawLine
		if hash := strings.IndexByte(line, '#'); hash >= 0 {
			line = line[:hash]
		}
		fields := strings.Fields(line)
		if len(fields) == 0 {
			continue
		}
		if len(fields) < 2 {
			return false
		}
		if _, _, ok := configNormalizePredefinedAddress(fields[0]); !ok {
			return false
		}
		for _, domain := range fields[1:] {
			domain = strings.ToLower(strings.TrimRight(domain, "."))
			if domain == "" {
				return false
			}
		}
	}
	return true
}
