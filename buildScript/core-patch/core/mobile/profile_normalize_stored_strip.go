// Deliberate, user-confirmed lossy normalisation for a stored row that carries
// fields this build does not model.
//
// profileNormalize format:"stored" refuses such a row (supported:false) so a
// save can never half-write it. That is the right default, but it leaves a row
// an older or newer build wrote with an extra field editable only by deleting
// and recreating the node. format:"stored-strip" is the explicit escape hatch:
// it removes exactly the keys outside the stored field tables this slice owns,
// then runs the ordinary stored normalizer on the result. The editor asks the
// user before using it; the default path stays strict.
//
//	{"json":"…","format":"stored-strip"} -> {"supported":true,"json":"<compact>"}
//	                                       {"supported":false,"reason":"…"}
//
// The key sets are the strict path's own tables (profileStoredNormalize*,
// profileExportAllowedKeys, the TLS/transport/multiplex/QUIC tables and the
// VPN/endpoint nested tables), so this file adds no second protocol model: a
// field the strict gate starts accepting is a field this pass stops removing.
//
// What it does not do: it never invents a value, so a document refused for an
// invalid value (a bad duration, a non-boolean flag, a transport block that
// makes no sense for its type) still refuses after stripping. Only unknown
// keys disappear.
package mobile

import (
	"errors"
	"fmt"
	"strings"
)

// handleProfileNormalizeStoredStrip strips the unknown fields of one stored
// document and canonicalises the rest through the strict normalizer.
func handleProfileNormalizeStoredStrip(document string) (any, error) {
	if strings.TrimSpace(document) == "" {
		return nil, errors.New("profile.normalize: the stored document is empty")
	}
	object, ok := configDecodeJSONObject(document)
	if !ok {
		return nil, errors.New("profile.normalize: the stored document is not a JSON object")
	}
	rawType := strings.TrimSpace(configJSONString(object, "type"))
	if rawType == "" {
		return nil, errors.New(`profile.normalize: the stored document has no "type" field`)
	}
	normalizer, known := profileStoredNormalizers[rawType]
	if !known {
		return profileStoredNormalizeResult{
			Supported: false,
			Reason: fmt.Sprintf("stored type %q is not supported by the Go normalizer",
				rawType),
		}, nil
	}
	allowed := profileStoredStripTopKeys(rawType)
	if allowed == nil {
		// Every normalizer type has a table today; a future one that forgets it
		// must refuse rather than strip against an empty set.
		return profileStoredNormalizeResult{
			Supported: false,
			Reason:    fmt.Sprintf("stored type %q has no field table to strip against", rawType),
		}, nil
	}
	stripped := profileStoredStripDocument(rawType, object, allowed)
	canonical, reason, err := normalizer(stripped)
	if err != nil {
		return nil, fmt.Errorf("profile.normalize: %w", err)
	}
	if reason != "" {
		// A refusal that survived the strip is a value/type problem, not an
		// unknown key: report it unchanged instead of pretending to succeed.
		return profileStoredNormalizeResult{Supported: false, Reason: reason}, nil
	}
	return profileStoredNormalizeResult{Supported: true, JSON: canonical}, nil
}

// profileStoredStripTopKeys is the top-level field set of one stored type.
// The maps it returns are read-only.
func profileStoredStripTopKeys(rawType string) map[string]bool {
	switch rawType {
	case "direct", "http", "socks", "shadowsocks":
		return profileStoredNormalizeAllowed(profileStoredNormalizeSimpleExtra[rawType]...)
	case "vmess", "vless", "trojan", "hysteria", "hysteria2":
		// The S5e exporter's own allowlist (base keys plus the type's fields).
		return profileExportAllowedKeys(rawType)
	case "tuic":
		allowed := profileStoredNormalizeAllowedMaps(profileStoredTuicFields)
		allowed["tls"] = true
		return allowed
	case "juicity":
		return profileStoredNormalizeAllowedMaps(profileStoredJuicityFields)
	case "anytls":
		allowed := profileStoredNormalizeAllowedMaps(profileStoredAnyTLSFields)
		allowed["tls"] = true
		return allowed
	case "shadowtls":
		return profileStoredNormalizeAllowedMaps(profileStoredShadowTLSFields)
	case "snell":
		return profileStoredNormalizeAllowedMaps(profileStoredSnellFields)
	case "mieru":
		return profileStoredNormalizeAllowedMaps(profileStoredMieruFields)
	case "trusttunnel":
		return profileStoredNormalizeAllowedMaps(profileStoredTrustTunnelFields)
	case "ssh":
		return profileStoredNormalizeAllowedMaps(profileStoredSSHFields)
	case "naive":
		return profileStoredNormalizeAllowedMaps(profileStoredNaiveFields)
	case "custom":
		return profileStoredCustomFields
	case "chain":
		return profileStoredChainFields
	case "autoselector":
		return profileStoredAutoSelectorFields
	case "wireguard":
		return profileStoredNormalizeAllowedMaps(profileWgStoredFields)
	case "masque":
		allowed := profileStoredNormalizeAllowedMaps(profileMasqueStoredFields)
		for key := range profileWgDialKeys {
			allowed[key] = true
		}
		for key := range profileMasqueQUICKeys {
			allowed[key] = true
		}
		return allowed
	case "openvpn", "openvpn-client":
		return profileOpenVPNFieldKeys
	case "openconnect":
		return profileOpenConnectFieldKeys
	}
	return nil
}

// profileStoredStripDocument removes every top-level key outside allowed and
// then the unknown keys of the nested blocks the strict readers check.
func profileStoredStripDocument(rawType string, object map[string]any, allowed map[string]bool) map[string]any {
	stripped := make(map[string]any, len(object))
	for key, value := range object {
		if allowed[key] {
			stripped[key] = value
		}
	}
	// TLS: the table depends on the reader. naive filters its own block (no
	// refusal), and the two endpoint types model their own TLS blocks rather
	// than the shared Tls model.
	switch rawType {
	case "naive":
		// Every key outside the naiveTls subset is dropped by the model.
	case "masque":
		profileStoredStripBlock(stripped, "tls", profileNewTLSTargetKeys)
	case "openvpn", "openvpn-client":
		profileStoredStripBlock(stripped, "tls", profileOpenVPNTLSFieldKeys)
		if block, ok := stripped["tls"].(map[string]any); ok {
			profileStoredStripBlock(block, "control_wrap", profileOpenVPNControlWrapKeys)
		}
	case "openconnect":
		profileStoredStripBlock(stripped, "tls", profileOpenConnectTLSKeys)
	default:
		profileStoredStripBlock(stripped, "tls", profileExportTLSKnownKeys)
	}
	// Transport/multiplex exist on the advanced types and shadowsocks; the
	// strip is a no-op for a document that carries neither.
	profileStoredStripBlock(stripped, "transport", profileStoredTransportKeys)
	profileStoredStripMultiplex(stripped)
	switch rawType {
	case "hysteria2":
		profileStoredStripBlock(stripped, "obfs", profileExportHysteriaObfsKeys)
		if realm, ok := stripped["realm"].(map[string]any); ok {
			profileStoredStripBlock(realm, "port_mapping", profileExportHysteriaRealmPortMappingKeys)
			profileStoredStripBlockInPlace(realm, profileExportHysteriaRealmKeys)
		}
	case "wireguard", "masque":
		profileStoredStripList(stripped, "peers", profileWgPeerFields)
	case "openvpn", "openvpn-client":
		profileStoredStripList(stripped, "servers", profileOpenVPNRemoteKeys)
		profileStoredStripList(stripped, "pull_filters", profileOpenVPNPullFilterKeys)
	case "openconnect":
		profileStoredStripBlock(stripped, "token", profileOpenConnectTokenKeys)
		profileStoredStripBlock(stripped, "mobile", profileOpenConnectMobileKeys)
		profileStoredStripBlock(stripped, "csd", profileOpenConnectWrapperKeys)
		profileStoredStripBlock(stripped, "hip", profileOpenConnectWrapperKeys)
		profileStoredStripBlock(stripped, "tncc", profileOpenConnectTNCCKeys)
		if tncc, ok := stripped["tncc"].(map[string]any); ok {
			profileStoredStripList(tncc, "certificates", profileOpenConnectTNCCCertificateKeys)
		}
		profileStoredStripBlock(stripped, "fortinet_host_check", profileOpenConnectFortinetKeys)
		profileStoredStripList(stripped, "form_entries", profileOpenConnectFormEntryKeys)
	}
	return stripped
}

// profileStoredStripBlock filters one nested object in place. A non-object
// value is left alone: the strict reader names it, and stripping cannot fix a
// wrong shape.
func profileStoredStripBlock(object map[string]any, key string, allowed map[string]bool) {
	block, ok := object[key].(map[string]any)
	if !ok {
		return
	}
	profileStoredStripBlockInPlace(block, allowed)
}

func profileStoredStripBlockInPlace(block map[string]any, allowed map[string]bool) {
	for key := range block {
		if !allowed[key] {
			delete(block, key)
		}
	}
}

// profileStoredStripMultiplex filters the multiplex block and its brutal child.
func profileStoredStripMultiplex(object map[string]any) {
	block, ok := object["multiplex"].(map[string]any)
	if !ok {
		return
	}
	profileStoredStripBlockInPlace(block, profileExportMuxKeys)
	profileStoredStripBlock(block, "brutal", profileExportMuxBrutalKeys)
}

// profileStoredStripList filters every object item of an array field.
func profileStoredStripList(object map[string]any, key string, allowed map[string]bool) {
	items, ok := object[key].([]any)
	if !ok {
		return
	}
	for _, item := range items {
		if block, ok := item.(map[string]any); ok {
			profileStoredStripBlockInPlace(block, allowed)
		}
	}
}
