// The per-type registry of the config builder: one entry per stored outbound
// type with its accepted key set, ParseFromJson adapter and Build adapter.
//
// This table is the canonical stored-type list of the whole Go overlay. The
// builder's dispatch, the test-config skip list, the new-outbound template list
// and the coverage test read it (through the derived sets below) instead of
// maintaining parallel switches. Types whose parse/build happen before the
// table (direct, custom, chain, autoselector) stay in config_build_outbound.go
// and are carried here as configStoredConstructs.
package mobile

import "fmt"

type configOutboundSpec struct {
	keys  []string
	parse func(map[string]any) (any, error)
	build func(configOutbound, any, simpleConfigSettings) (map[string]any, error)
}

// configFactoryAliases is OutboundFactory.canonicalType, the stored aliases the
// Kotlin factory resolves before it picks a class. Every registry below
// canonicalises through configCanonicalStoredType, so an alias needs its own
// spec entry only where the builder deliberately splits it (hysteria2 parses as
// version 2). The single source of truth for "which stored strings are aliases"
// lives here.
//
//   - hysteria2: the factory maps it to Hysteria, but this builder keeps a
//     separate spec because its parser selects protocol version 2.
// The openvpn-client row alias was removed with the endpoint outbound types (t14).
var configFactoryAliases = map[string]string{
	"hysteria2": "hysteria",
}

// configStoredConstructs are Throne's own stored constructs the config builder
// expands itself: they are not kernel outbound types and have no per-type spec
// (parse/build happen before the table lookup in config_build_outbound.go).
// They are creatable in the factory and testable as candidates, so every
// derived "known type" set includes them.
var configStoredConstructs = []string{"custom", "direct", "chain", "autoselector"}

// configCanonicalStoredType is OutboundFactory.canonicalType for the remaining
// stored alias; the derived registries below canonicalise through it.
func configCanonicalStoredType(profileType string) string {
	if canonical, ok := configFactoryAliases[profileType]; ok && profileType != "hysteria2" {
		return canonical
	}
	return profileType
}

// configOutboundSpecFor resolves the factory string to a spec. The
// `openvpn-client` alias is the only stored value that needs canonicalising
// here; hysteria2 keeps its own parser entry because it selects version 2.
func configOutboundSpecFor(profileType string) (configOutboundSpec, bool) {
	spec, ok := configOutboundSpecs[profileType]
	return spec, ok
}

// configOutboundKnownTypes is the closed set of stored type strings the overlay
// knows: every configOutboundSpecs entry (hysteria2 included), the stored-only
// constructs, and the stored-row alias extra. The test-config skip list, the
// new-outbound template list and the stored normalizers derive their membership
// from this table.
func configOutboundKnownTypes() map[string]bool {
	known := make(map[string]bool, len(configOutboundSpecs)+len(configStoredConstructs))
	for typeName := range configOutboundSpecs {
		known[typeName] = true
	}
	for _, typeName := range configStoredConstructs {
		known[typeName] = true
	}
	return known
}

var configOutboundSpecs = map[string]configOutboundSpec{
	"shadowsocks": {
		keys: []string{"server", "server_port", "method", "password", "plugin", "plugin_opts", "udp_over_tcp", "multiplex"},
		parse: func(object map[string]any) (any, error) {
			params := configShadowsocksParams{
				method:     configJSONString(object, "method"),
				password:   configJSONString(object, "password"),
				plugin:     configJSONString(object, "plugin"),
				pluginOpts: configJSONString(object, "plugin_opts"),
				multiplex:  configMultiplexDefault(),
			}
			if value, present := object["udp_over_tcp"]; present {
				if boolean, ok := value.(bool); ok {
					params.uot = boolean
				} else if nested := configJSONObjectValue(value); nested != nil {
					params.uot = configJSONBoolValue(nested["enabled"])
				}
			}
			if nested := configJSONObjectValue(object["multiplex"]); nested != nil {
				multiplex, err := configMultiplexParse(nested)
				if err != nil {
					return params, err
				}
				params.multiplex = multiplex
			}
			return params, nil
		},
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configShadowsocksParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no shadowsocks fields", out.id)
			}
			return configBuildShadowsocks(out, typed, settings), nil
		},
	},
	"http": {
		keys:  []string{"server", "server_port", "username", "password", "path", "headers", "tls"},
		parse: func(object map[string]any) (any, error) { return configParseHTTP(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configHTTPParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no http fields", out.id)
			}
			return configBuildHTTP(out, typed, settings)
		},
	},
	"socks": {
		keys:  []string{"server", "server_port", "username", "password", "version", "uot", "udp_over_tcp"},
		parse: func(object map[string]any) (any, error) { return configParseSocks(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configSocksParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no socks fields", out.id)
			}
			return configBuildSocks(out, typed, settings)
		},
	},
	"vmess": {
		keys: []string{
			"server", "server_port", "uuid", "security", "alter_id", "alter-id", "global_padding",
			"global-padding", "authenticated_length", "packet_encoding", "tls", "transport", "multiplex",
		},
		parse: func(object map[string]any) (any, error) { return configParseVMess(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configVMessParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no vmess fields", out.id)
			}
			return configBuildVMess(out, typed, settings)
		},
	},
	"vless": {
		keys: []string{
			"server", "server_port", "uuid", "flow", "encryption", "packet_encoding", "tls", "transport", "multiplex",
		},
		parse: func(object map[string]any) (any, error) { return configParseVless(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configVlessParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no vless fields", out.id)
			}
			return configBuildVless(out, typed, settings)
		},
	},
	"trojan": {
		keys:  []string{"server", "server_port", "password", "tls", "transport", "multiplex"},
		parse: func(object map[string]any) (any, error) { return configParseTrojan(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configTrojanParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no trojan fields", out.id)
			}
			return configBuildTrojan(out, typed, settings)
		},
	},
	"hysteria": {
		keys: []string{
			"server", "server_port", "server_ports", "hop_interval", "up_mbps", "down_mbps", "obfs", "up", "down",
			"auth", "auth_str", "recv_window_conn", "recv_window", "disable_mtu_discovery", "obfsPassword",
			"password", "hop_interval_max", "bbr_profile", "disable_chrome_parrot", "realm", "tls",
			"idle_timeout", "keep_alive_period", "stream_receive_window", "connection_receive_window",
			"max_concurrent_streams", "initial_packet_size", "disable_path_mtu_discovery",
		},
		parse: func(object map[string]any) (any, error) { return configParseHysteria(object, 1) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configHysteriaParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no hysteria fields", out.id)
			}
			return configBuildHysteria(out, typed, settings)
		},
	},
	"hysteria2": {
		keys: []string{
			"server", "server_port", "server_ports", "hop_interval", "up_mbps", "down_mbps", "obfs", "up", "down",
			"auth", "auth_str", "recv_window_conn", "recv_window", "disable_mtu_discovery", "obfsPassword",
			"password", "hop_interval_max", "bbr_profile", "disable_chrome_parrot", "realm", "tls",
			"idle_timeout", "keep_alive_period", "stream_receive_window", "connection_receive_window",
			"max_concurrent_streams", "initial_packet_size", "disable_path_mtu_discovery",
		},
		parse: func(object map[string]any) (any, error) { return configParseHysteria(object, 2) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configHysteriaParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no hysteria fields", out.id)
			}
			return configBuildHysteria(out, typed, settings)
		},
	},
	"tuic": {
		keys: []string{
			"server", "server_port", "uuid", "password", "congestion_control", "udp_relay_mode",
			"udp_over_stream", "zero_rtt_handshake", "heartbeat", "tls",
			"idle_timeout", "keep_alive_period", "stream_receive_window", "connection_receive_window",
			"max_concurrent_streams", "initial_packet_size", "disable_path_mtu_discovery",
		},
		parse: func(object map[string]any) (any, error) { return configParseTuic(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configTuicParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no tuic fields", out.id)
			}
			return configBuildTuic(out, typed, settings)
		},
	},
	"anytls": {
		keys: []string{
			"server", "server_port", "password", "idle_session_check_interval",
			"idle_session_timeout", "min_idle_session", "tls",
		},
		parse: func(object map[string]any) (any, error) { return configParseAnyTLS(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configAnyTLSParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no anytls fields", out.id)
			}
			return configBuildAnyTLS(out, typed, settings)
		},
	},
	"shadowtls": {
		keys:  []string{"server", "server_port", "version", "password", "tls"},
		parse: func(object map[string]any) (any, error) { return configParseShadowTLS(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configShadowTLSParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no shadowtls fields", out.id)
			}
			return configBuildShadowTLS(out, typed, settings)
		},
	},
	"snell": {
		keys: []string{
			"server", "server_port", "version", "psk", "userkey", "reuse", "network",
			"obfs_mode", "obfs_host", "mode",
		},
		parse: func(object map[string]any) (any, error) { return configParseSnell(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configSnellParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no snell fields", out.id)
			}
			return configBuildSnell(out, typed, settings)
		},
	},
	"ssh": {
		keys: []string{
			"server", "server_port", "user", "password", "private_key", "private_key_path",
			"private_key_passphrase", "host_key", "host_key_algorithms", "client_version",
		},
		parse: func(object map[string]any) (any, error) { return configParseSSH(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configSSHParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no ssh fields", out.id)
			}
			return configBuildSSH(out, typed, settings)
		},
	},
	"naive": {
		keys: []string{
			"server", "server_port", "username", "password", "insecure_concurrency",
			"extra_headers", "udp_over_tcp", "quic", "quic_congestion_control", "tls",
		},
		parse: func(object map[string]any) (any, error) { return configParseNaive(object) },
		build: func(out configOutbound, params any, settings simpleConfigSettings) (map[string]any, error) {
			typed, ok := params.(configNaiveParams)
			if !ok {
				return nil, fmt.Errorf("profile %d has no naive fields", out.id)
			}
			return configBuildNaive(out, typed, settings)
		},
	},
}
