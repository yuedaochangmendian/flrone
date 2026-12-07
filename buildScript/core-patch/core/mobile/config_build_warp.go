// The built-in WARP hop of the config builder: WarpHop in the Kotlin tree
// (generate.cpp getWarpProfile :475-524 and the identity check :559-571).
//
// With enable_warp the main chain becomes [WARP as `proxy`, the exit hop as
// `warp-bypass`, ...]: the synthetic profile id below never exists in
// profiles.json, the endpoint is rebuilt from the warp_* settings and the chain
// builder treats it like any other hop. warp_mode picks the WireGuard identity
// (optionally as AmneziaWG); WARP is a sing-box endpoint and therefore lands in
// `endpoints`, never in `outbounds`.
//
// The retired WARP-MASQUE identity is gone: the sbextend kernel exposed a masque
// endpoint built from WireGuard keys, while this kernel's masque endpoint is a
// username/password + advertise_routes protocol the WARP identity cannot fill.
// warp_mode "masque" and the warp_masque_* settings were removed with it.
package mobile

import (
	"strings"
)

const (
	// configWarpProfileID is WarpHop.PROFILE_ID: the synthetic hop id no stored
	// profile can collide with (profile ids are positive).
	configWarpProfileID int64 = -2408

	// configWarpMissingError is WarpHop.MISSING_ERROR.
	configWarpMissingError = "Warp is enabled but its config has not been generated. Please generate the Warp config first in Routing Settings."

	configWarpWireGuardDefaultPort = 2408
	configWarpWireGuardMTU         = 1280
)

// configWarpMissing is WarpHop.missing: whether the WireGuard identity is
// incomplete; amnezia also needs its packets.
func configWarpMissing(settings simpleConfigSettings) bool {
	return settings.WarpPrivateKey == "" || settings.WarpPublicKey == "" ||
		settings.WarpEp == "" || len(settings.WarpIfcAddrs) == 0 ||
		(settings.WarpMode == "amnezia" && len(settings.WarpAmneziaPackets) == 0)
}

// configWarpOutbound is WarpHop.outbound: the synthetic "warp" profile, a
// WireGuard endpoint in every mode.
func configWarpOutbound(settings simpleConfigSettings) configOutbound {
	host, port := configWarpSplitEndpoint(settings.WarpEp, configWarpWireGuardDefaultPort)
	reserved := make([]int, 0, len(settings.WarpReserved))
	for _, item := range settings.WarpReserved {
		reserved = append(reserved, configWarpToInt(item))
	}
	params := configWireGuardParams{
		privateKey: settings.WarpPrivateKey,
		// WarpHop assigns the addresses verbatim: WireGuard.fixAddress only runs
		// on the parse paths, so a bare address stays bare here as in Kotlin.
		address: settings.WarpIfcAddrs,
		mtu:     configWarpWireGuardMTU,
		peer: configWireGuardPeer{
			address:             host,
			port:                port,
			publicKey:           settings.WarpPublicKey,
			reserved:            reserved,
			persistentKeepalive: "10",
		},
	}
	if settings.WarpMode == "amnezia" {
		packets := settings.WarpAmneziaPackets
		packet := func(index int) string {
			if index < len(packets) {
				return packets[index]
			}
			return ""
		}
		params.amnezia = configWireGuardAmnezia{
			enabled: true,
			jc:      4,
			jmin:    40,
			jmax:    70,
			// Cloudflare expects the standard WireGuard headers.
			h1: "1", h2: "2", h3: "3", h4: "4",
			i1: packet(0), i2: packet(1), i3: packet(2), i4: packet(3), i5: packet(4),
		}
	}
	return configOutbound{
		id:          configWarpProfileID,
		profileType: "wireguard",
		name:        "warp",
		params:      params,
	}
}

// configWarpSplitEndpoint is WarpHop.splitEndpoint: host, host:port, [v6] or
// [v6]:port; a bare IPv6 address has no port.
func configWarpSplitEndpoint(endpoint string, defaultPort int) (string, int) {
	text := strings.TrimSpace(endpoint)
	host := text
	portText := ""
	if strings.HasPrefix(text, "[") {
		closeIndex := strings.Index(text, "]")
		if closeIndex < 0 {
			return host, defaultPort
		}
		host = text[1:closeIndex]
		if rest := text[closeIndex+1:]; strings.HasPrefix(rest, ":") {
			portText = rest[1:]
		}
	} else if strings.Count(text, ":") == 1 {
		separator := strings.LastIndex(text, ":")
		host = text[:separator]
		portText = text[separator+1:]
	}
	parsed := configWarpToInt(portText)
	if parsed >= 1 && parsed <= 65535 {
		return host, parsed
	}
	return host, defaultPort
}

// configWarpToInt is QtStrings.toInt: a whole decimal number, else 0.
func configWarpToInt(text string) int {
	value, _ := configQtToIntOrNull(text)
	return value
}
