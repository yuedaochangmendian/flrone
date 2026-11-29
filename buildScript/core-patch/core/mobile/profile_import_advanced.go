// S5c, second half: the TLS/transport-bearing share links (vmess, vless,
// trojan, hysteria/hysteria2/hy2).
//
// Oracle: the Kotlin parsers and their exportToJson writers —
// app/src/main/java/io/nekohasekai/sagernet/outbound/types/{Vmess,Vless,Trojan,Hysteria}.kt,
// outbound/common/{Tls,Transport,Multiplex,QuicFields}.kt. The JVM test
// ProfileStoredGoParityTest pins the exact bytes this file has to emit for
// every vector the Go tests claim.
//
// Refusal contract: any link carrying a field whose Kotlin normalization has
// not been ported here — unported certificate/PEM handling, unknown uTLS
// fingerprints on uTLS-capable types, V2RayN throneExtra on the URL form,
// invalid advanced-TLS values, or an unknown transport type — is answered
// supported:false with a reason. No partially normalized node is ever
// produced.
//
// The file is split for reviewability: profile_import_advanced_fields.go
// holds the shared link-field parsers (TLS/transport/multiplex) and
// profile_import_advanced_protocols.go the per-scheme importers
// (vmess/vless/trojan/hysteria). No behavior or symbol change.
package mobile

import (
	"encoding/hex"
	"regexp"
	"strconv"
	"strings"
)

// S5 advanced: the query/Clash field surface below is ported from Kotlin's
// Tls/Transport/Multiplex/QuicFields and the Hysteria type. Each helper mirrors
// one Kotlin function so the stored JSON and exportIdentity stay byte-pinned.
//
// Fields that still have no Go/Kotlin-equivalent normalization (uTLS "custom"
// client hello blobs, TLS fragment/spoof tricks, cipher suites, certificate
// paths, xhttp `extra` xmux blobs) remain explicit refusals. No value is ever
// silently dropped to keep a link "supported".

var (
	advancedHex64RE    = regexp.MustCompile(`^[0-9a-fA-F]{64}$`)
	advancedPortListRE = regexp.MustCompile(`^:([\d,\-]+)`)
)

// profileHexSHA256B64 mirrors certificateSha256FromPcs: a 64-digit hex SHA-256
// (colons allowed) becomes the standard base64 form sing-box stores. A value
// Kotlin would drop is returned as false so callers can decide whether to
// refuse (link import) or skip (Clash pin list, matching Kotlin's warning).
func profileHexSHA256B64(text string) (string, bool) {
	hexText := strings.ReplaceAll(strings.TrimSpace(text), ":", "")
	if !advancedHex64RE.MatchString(hexText) {
		return "", false
	}
	raw, err := hex.DecodeString(hexText)
	if err != nil || len(raw) != 32 {
		return "", false
	}
	return profileBase64Encode(raw, false, true), true
}

// profileTLSFingerprint mirrors importTlsFingerprint: a known value is kept,
// case-only mistakes are lower-cased, anything else is a refusal.
func profileTLSFingerprint(raw string) (string, bool) {
	fingerprint := strings.TrimSpace(raw)
	if validFingerprint(fingerprint) {
		return fingerprint, true
	}
	lower := strings.ToLower(fingerprint)
	if validFingerprint(lower) {
		return lower, true
	}
	return "", false
}

// profileECHConfig mirrors Ech.normalizeConfig: a list of bare base64 config
// strings becomes one PEM block; a list already carrying a BEGIN line is kept.
func profileECHConfig(items []string) []any {
	joined := ""
	for _, item := range items {
		if strings.Contains(item, "-----BEGIN") {
			out := make([]any, 0, len(items))
			for _, value := range items {
				out = append(out, value)
			}
			return out
		}
		joined += item
	}
	joined = strings.TrimSpace(joined)
	if joined == "" {
		return nil
	}
	return []any{"-----BEGIN ECH CONFIGS-----", joined, "-----END ECH CONFIGS-----"}
}

// profileECHTarget mirrors Ech.setQueryTarget: `<domain>+<scheme://resolver>`,
// a bare resolver URL, or a bare domain.
func profileECHTarget(target string) (name, resolver string) {
	trimmed := strings.TrimSpace(target)
	if index := strings.Index(trimmed, "://"); index >= 0 {
		if plus := strings.Index(trimmed, "+"); plus > 0 && plus < index {
			return strings.TrimSpace(trimmed[:plus]), strings.TrimSpace(trimmed[plus+1:])
		}
		return "", trimmed
	}
	return trimmed, ""
}

// profileValidMLDSA mirrors isMldsa65VerifyKey: raw base64url of 1952 bytes,
// padding rejected (the core uses RawURLEncoding).
func profileValidMLDSA(key string) bool {
	key = strings.TrimSpace(key)
	if key == "" || strings.Contains(key, "=") {
		return false
	}
	decoded, ok := profileBase64Decode(key, true)
	return ok && len(decoded) == 1952
}

// profileValidDuration mirrors the subset of Validation.duration used by the
// advanced fields. Bare digit strings are rejected (Go needs a unit), a plain
// "0" is accepted. Negative values are rejected for these link fields.
func profileValidDuration(text string) bool {
	return profileImportValidDuration(text)
}

// profileValidMemoryBytes mirrors Validation.memoryBytes(text, true): a bare
// integer (possibly "0") or a decimal with a known byte unit.
func profileValidMemoryBytes(text string) bool {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return true
	}
	digits := 0
	for digits < len(trimmed) && trimmed[digits] >= '0' && trimmed[digits] <= '9' {
		digits++
	}
	if digits == len(trimmed) {
		_, err := strconv.ParseUint(trimmed, 10, 64)
		return err == nil
	}
	if digits == 0 {
		return false
	}
	remaining := strings.TrimSpace(trimmed[digits:])
	for _, unit := range []string{"b", "k", "kb", "m", "mb", "g", "gb", "t", "tb", "p", "pb", "e", "eb"} {
		if strings.EqualFold(remaining, unit) {
			return true
		}
	}
	return false
}

// profileFingerprintValues are the uTLS values Kotlin's singBoxFingerprint
// accepts, kept in one place so the link and Clash parsers cannot drift.
var profileFingerprintValues = map[string]bool{
	"": true, "chrome": true, "chrome_psk": true, "chrome_psk_shuffle": true,
	"chrome_padding_psk_shuffle": true, "chrome_pq": true, "chrome_pq_psk": true,
	"firefox": true, "edge": true, "safari": true, "360": true, "qq": true,
	"ios": true, "android": true, "random": true, "randomized": true,
	"custom": true, "unsafe": true,
}

// profileSecureCipherSuites is TLS_SECURE_CIPHER_SUITES (TLS.h): the names
// sing-box accepts. Kotlin's import drops insecure and unknown suites with a
// warning; the Go importer keeps exactly the entries Kotlin would keep.
var profileSecureCipherSuites = map[string]bool{
	"TLS_AES_128_GCM_SHA256": true, "TLS_AES_256_GCM_SHA384": true,
	"TLS_CHACHA20_POLY1305_SHA256":         true,
	"TLS_ECDHE_ECDSA_WITH_AES_128_CBC_SHA": true, "TLS_ECDHE_ECDSA_WITH_AES_256_CBC_SHA": true,
	"TLS_ECDHE_RSA_WITH_AES_128_CBC_SHA": true, "TLS_ECDHE_RSA_WITH_AES_256_CBC_SHA": true,
	"TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256": true, "TLS_ECDHE_ECDSA_WITH_AES_256_GCM_SHA384": true,
	"TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256": true, "TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384": true,
	"TLS_ECDHE_RSA_WITH_CHACHA20_POLY1305_SHA256":   true,
	"TLS_ECDHE_ECDSA_WITH_CHACHA20_POLY1305_SHA256": true,
}

// profileKnownTLSCurves is TlsChecks.tlsCurve: P256/P384/P521/X25519/
// X25519MLKEM768, matched case-insensitively; unknown curves are dropped.
var profileKnownTLSCurves = map[string]bool{
	"p256": true, "p384": true, "p521": true, "x25519": true, "x25519mlkem768": true,
}

// profileSplitCipherSuites mirrors splitCipherSuites (TLS.h): commas and
// colons both separate, each item is trimmed, empty items dropped.
func profileSplitCipherSuites(value string) []string {
	parts := strings.Split(strings.ReplaceAll(value, ",", ":"), ":")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if trimmed := strings.TrimSpace(part); trimmed != "" {
			out = append(out, trimmed)
		}
	}
	return out
}

// profileImportTLSCipherSuites mirrors importTlsCipherSuites: only the secure
// names survive; unknown or insecure entries are reported and dropped.
func profileImportTLSCipherSuites(names []string) []any {
	out := make([]any, 0, len(names))
	for _, name := range names {
		if profileSecureCipherSuites[name] {
			out = append(out, name)
		}
	}
	return out
}

// profileImportTLSKnownCurves mirrors tlsKnownCurves: trim, drop empty and
// unknown names, keep the spelling as written.
func profileImportTLSKnownCurves(names []string) []any {
	out := make([]any, 0, len(names))
	for _, name := range names {
		trimmed := strings.TrimSpace(name)
		if trimmed == "" {
			continue
		}
		if profileKnownTLSCurves[strings.ToLower(trimmed)] {
			out = append(out, trimmed)
		}
	}
	return out
}

// profileStoredAdvanced is the stored form of the TLS/transport types. Its
// zero fields are omitted exactly where Kotlin's exportToJson omits them; the
// marker booleans carry the "unspecified vs explicitly false" distinction.
type profileStoredAdvanced struct {
	Type      string
	Name      string
	Server    string
	Port      int
	AuthType  string // base64/string for HTTP uot etc., not used here
	Fields    map[string]any
	TLS       map[string]any
	Transport map[string]any
	Multiplex map[string]any
	QUIC      map[string]any
	HasTLS    bool
	HasTr     bool
	HasMux    bool
	HasQUIC   bool
	// TLS links always require a TLS block in the stored form, even if empty.
	AlwaysTLS bool
}

func (node *profileStoredAdvanced) object() map[string]any {
	object := map[string]any{"type": node.Type}
	realm := profileHysteriaRealmActive(node)
	if node.Name != "" {
		object["tag"] = node.Name
	}
	if node.Server != "" && !realm {
		object["server"] = node.Server
	}
	if node.Port > 0 && !realm {
		object["server_port"] = node.Port
	}
	for key, value := range node.Fields {
		if key == "realm" && node.Type != "hysteria2" {
			continue
		}
		object[key] = value
	}
	if realm {
		// Hysteria.applyRealmObject: realm replaces server/server_port/server_ports.
		delete(object, "server")
		delete(object, "server_port")
		delete(object, "server_ports")
	}
	if node.HasTLS || node.AlwaysTLS {
		object["tls"] = node.TLS
	}
	if node.HasTr {
		object["transport"] = node.Transport
	}
	if node.HasMux {
		object["multiplex"] = node.Multiplex
	}
	if node.HasQUIC {
		object["quic"] = node.QUIC
	}
	return object
}

// profileHysteriaRealmActive is Hysteria.realmActive: a hysteria2 profile
// carrying a realm object replaces the server address entirely.
func profileHysteriaRealmActive(node *profileStoredAdvanced) bool {
	if node == nil || node.Type != "hysteria2" {
		return false
	}
	_, ok := node.Fields["realm"].(map[string]any)
	return ok
}

func profileHysteriaRealmFields(node *profileStoredAdvanced) (map[string]any, bool) {
	realm, ok := node.Fields["realm"].(map[string]any)
	return realm, ok
}

func (node *profileStoredAdvanced) json() (string, error) {
	encoded, err := MarshalCanonicalJSON(node.object())
	return string(encoded), err
}

func profileAdvancedNode(node *profileStoredAdvanced) (*profileImportedNode, error) {
	return profileAdvancedNodeWithObject(node, node.object())
}

// profileAdvancedNodeWithObject is profileAdvancedNode over a caller-built
// object, for a type whose exportToJson rewrites a field the shared writer
// cannot express (TrustTunnel's custom_sni ACE spelling).
func profileAdvancedNodeWithObject(node *profileStoredAdvanced, object map[string]any) (*profileImportedNode, error) {
	encoded, err := MarshalCanonicalJSON(object)
	if err != nil {
		return nil, err
	}
	storedJSON := string(encoded)
	dedupObject := make(map[string]any, len(object))
	for key, value := range object {
		if key == "tag" {
			continue
		}
		dedupObject[key] = value
	}
	encodedDedup, err := MarshalCanonicalJSON(dedupObject)
	if err != nil {
		return nil, err
	}
	dedupJSON := string(encodedDedup)
	identity := storedJSON
	if node.Server != "" || profileHysteriaRealmActive(node) {
		encoded, encodeErr := MarshalCanonicalJSON(profileAdvancedIdentity(node))
		if encodeErr != nil {
			return nil, encodeErr
		}
		identity = string(encoded)
	}
	link, err := profileAdvancedLink(node)
	if err != nil {
		return nil, err
	}
	return &profileImportedNode{
		Type:     node.Type,
		Name:     node.Name,
		JSON:     storedJSON,
		Link:     link,
		Identity: identity,
		DedupKey: "throne://add/" + profileBase64Encode([]byte(dedupJSON), true, false),
	}, nil
}

// profileAdvancedIdentity is Outbound.exportIdentity for the TLS/transport
// types: server/port plus the identity-relevant TLS blocks (enabled,
// disable_sni, ACE server_name, uTLS fingerprint, ECH query target, REALITY
// keys) and the transport type. It must stay in lockstep with
// Tls.exportIdentity/Utls.exportIdentity/Ech.exportIdentity/
// Reality.exportIdentity/Transport.exportIdentity -- subscription reconcile
// hashes these bytes, so a missed field collapses distinct nodes.
func profileAdvancedIdentity(node *profileStoredAdvanced) map[string]any {
	// Hysteria overrides exportIdentity under realm: the server keys disappear
	// and the rendezvous coordinates take their place (hysteria.cpp:371-389).
	if realm, ok := profileHysteriaRealmFields(node); ok && node.Type == "hysteria2" {
		identity := map[string]any{
			"protocol_version": "2",
			"realm_server_url": profileJSONString(realm, "server_url"),
			"realm_id":         profileJSONString(realm, "realm_id"),
		}
		if tlsIdentity := profileAdvancedTLSIdentity(node.TLS); len(tlsIdentity) > 0 {
			identity["tls"] = tlsIdentity
		}
		return identity
	}
	object := map[string]any{
		"server":      node.Server,
		"server_port": node.Port,
	}
	if node.HasTLS || node.AlwaysTLS {
		if tlsIdentity := profileAdvancedTLSIdentity(node.TLS); len(tlsIdentity) > 0 {
			object["tls"] = tlsIdentity
		}
	}
	if node.HasTr {
		if transportType, _ := node.Transport["type"].(string); transportType != "" && transportType != "tcp" {
			object["transport"] = map[string]any{"type": transportType}
		}
	}
	// Hysteria overrides exportIdentity: the protocol version is always part of
	// the identity, an obfs block collapses to `obfs: true`, and listed server
	// ports are joined into one string.
	if node.Type == "hysteria" || node.Type == "hysteria2" {
		if node.Type == "hysteria" {
			object["protocol_version"] = "1"
		} else {
			object["protocol_version"] = "2"
		}
		if ports, ok := node.Fields["server_ports"]; ok {
			switch typed := ports.(type) {
			case string:
				if typed != "" {
					object["server_ports"] = typed
				}
			case []any:
				parts := make([]string, 0, len(typed))
				for _, item := range typed {
					if text, ok := item.(string); ok && text != "" {
						parts = append(parts, text)
					}
				}
				if len(parts) > 0 {
					object["server_ports"] = strings.Join(parts, ",")
				}
			}
		}
		if obfs, ok := node.Fields["obfs"]; ok && obfs != nil {
			object["obfs"] = true
		}
	}
	// ShadowTls overrides exportIdentity and always adds its protocol version.
	if node.Type == "shadowtls" {
		object["version"] = profileJSONInt(node.Fields, "version")
	}
	return object
}

// profileAdvancedTLSIdentity is Tls.exportIdentity: only enabled,
// disable_sni, the ACE server name and the identity-bearing blocks.
func profileAdvancedTLSIdentity(tls map[string]any) map[string]any {
	if tls == nil {
		return nil
	}
	enabled, _ := tls["enabled"].(bool)
	if !enabled {
		return nil
	}
	identity := map[string]any{"enabled": true}
	if disableSNI, _ := tls["disable_sni"].(bool); disableSNI {
		identity["disable_sni"] = true
	}
	if serverName, _ := tls["server_name"].(string); serverName != "" {
		identity["server_name"] = configToACEHost(serverName)
	}
	if utls, ok := tls["utls"].(map[string]any); ok {
		if utlsEnabled, _ := utls["enabled"].(bool); utlsEnabled {
			if fingerprint, _ := utls["fingerprint"].(string); fingerprint != "" {
				identity["utls"] = map[string]any{"fingerprint": fingerprint}
			}
		}
	}
	if ech, ok := tls["ech"].(map[string]any); ok {
		if echEnabled, _ := ech["enabled"].(bool); echEnabled {
			echIdentity := map[string]any{"enabled": true}
			if queryName, _ := ech["query_server_name"].(string); queryName != "" {
				echIdentity["query_server_name"] = configToACEHost(queryName)
			}
			if resolver, _ := ech["resolver"].(string); resolver != "" {
				echIdentity["resolver"] = resolver
			}
			identity["ech"] = echIdentity
		}
	}
	if reality, ok := tls["reality"].(map[string]any); ok {
		realityIdentity := map[string]any{}
		if realityEnabled, _ := reality["enabled"].(bool); realityEnabled {
			realityIdentity["enabled"] = true
		}
		for _, key := range []string{"public_key", "short_id", "mldsa65_verify"} {
			if value, _ := reality[key].(string); value != "" {
				realityIdentity[key] = value
			}
		}
		if len(realityIdentity) > 0 {
			identity["reality"] = realityIdentity
		}
	}
	return identity
}

// profileAdvancedLink emits the type's canonical share link from the stored
// form. It is the inverse of the parsers below, using the same helpers the
// simple exporter uses. Links are reconstructed from the parsed fields rather
// than echoing the input: a Kotlin re-export would do the same.
func profileAdvancedLink(node *profileStoredAdvanced) (string, error) {
	if profileHysteriaRealmActive(node) {
		// hysteria.cpp:264-331: no link form carries realm.
		return "", nil
	}
	// juicity, naive, ssh and trusttunnel build their own links (each has a
	// query shape Tls.exportToLink/baseLinkQuery alone cannot express). They
	// also export a link for a blank server ("juicity://:0"), which their
	// Kotlin LinkBuilder does.
	if profileS5NewTypes[node.Type] {
		return profileS5NewLink(node)
	}
	if node.Server == "" {
		return "", nil
	}
	if profileExportAdvancedTypes[node.Type] {
		return profileExportAdvancedLink(profileAdvancedAsExport(node))
	}
	builder := profileStoredLinkBuilder{
		scheme:      node.Type,
		host:        node.Server,
		port:        node.Port,
		fragment:    node.Name,
		hasFragment: node.Name != "",
	}
	if node.Server == "" {
		return "", nil
	}
	q := node.Fields
	switch node.Type {
	case "vmess":
		// Kotlin always exports the V2RayN JSON form. Rebuild the envelope.
		builder.scheme = "vmess"
		envelope := map[string]any{
			"v": "2", "ps": node.Name, "add": node.Server,
			"port": strconv.Itoa(node.Port),
			"id":   q["uuid"],
			"aid":  "0",
			"scy":  "auto",
			"net":  "tcp",
			"type": "none",
			"host": "", "path": "", "tls": "", "sni": "", "alpn": "", "fp": "",
		}
		if tls := node.TLS; tls != nil {
			if enabled, _ := tls["enabled"].(bool); enabled {
				envelope["tls"] = "tls"
			}
			if serverName, _ := tls["server_name"].(string); serverName != "" {
				envelope["sni"] = serverName
			}
		}
		encoded, err := MarshalCanonicalJSON(envelope)
		if err != nil {
			return "", err
		}
		return "vmess://" + profileBase64Encode(encoded, false, false), nil
	case "vless":
		builder.scheme = "vless"
		if uuid, _ := q["uuid"].(string); uuid != "" {
			builder.username, builder.hasUsername = uuid, true
		}
		builder.query = append(builder.query, profileStoredQueryItem{key: "encryption", value: profileJSONString(q, "encryption")})
		if flow, _ := q["flow"].(string); flow != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "flow", value: flow})
		}
		builder.query = append(builder.query, profileTLSQuery(node.TLS)...)
		builder.query = append(builder.query, profileTransportQuery(node.Transport)...)
		// Kotlin's Vless.exportToLink always writes packetEncoding (xudp, or
		// "none" when the stored value is empty). The importer accepts this
		// key, so emitting it keeps the link round-trippable and byte-equal
		// to the JVM oracle -- including the migrated Xray rows in S5d.
		packetEncoding, _ := q["packet_encoding"].(string)
		if packetEncoding == "" {
			packetEncoding = "none"
		}
		builder.query = append(builder.query, profileStoredQueryItem{key: "packetEncoding", value: packetEncoding})
	case "trojan":
		builder.scheme = "trojan"
		if password, _ := q["password"].(string); password != "" {
			builder.username, builder.hasUsername = password, true
		}
		builder.query = append(builder.query, profileTLSQuery(node.TLS)...)
		builder.query = append(builder.query, profileTransportQuery(node.Transport)...)
	case "hysteria", "hysteria2":
		builder.scheme = node.Type
		if node.Type == "hysteria2" {
			if password, _ := q["password"].(string); password != "" {
				builder.username, builder.hasUsername = password, true
			}
		} else {
			if auth, _ := q["auth_str"].(string); auth != "" {
				builder.query = append(builder.query, profileStoredQueryItem{key: "auth", value: auth})
			}
		}
		builder.query = append(builder.query, profileTLSQuery(node.TLS)...)
	case "tuic":
		builder.scheme = "tuic"
		if uuid, _ := q["uuid"].(string); uuid != "" {
			builder.username, builder.hasUsername = uuid, true
		}
		if password, _ := q["password"].(string); password != "" {
			builder.password, builder.hasPassword = password, true
		}
		builder.query = append(builder.query, profileTuicLinkQuery(node)...)
		builder.query = append(builder.query, profileExportTLSQuery(node.TLS)...)
		builder.query = append(builder.query, profileQUICLinkQuery(node)...)
		builder.query = append(builder.query, profileAdvancedDialQuery(node)...)
	case "anytls":
		builder.scheme = "anytls"
		if password, _ := q["password"].(string); password != "" {
			builder.username, builder.hasUsername = password, true
		}
		if value, _ := q["idle_session_check_interval"].(string); value != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "idle_session_check_interval", value: value})
		}
		if value, _ := q["idle_session_timeout"].(string); value != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "idle_session_timeout", value: value})
		}
		if value := profileJSONInt(q, "min_idle_session"); value > 0 {
			builder.query = append(builder.query, profileStoredQueryItem{key: "min_idle_session", value: strconv.Itoa(value)})
		}
		builder.query = append(builder.query, profileExportTLSQuery(node.TLS)...)
		builder.query = append(builder.query, profileAdvancedDialQuery(node)...)
	case "mieru":
		// Mieru.exportToLink: the `mierus` scheme, no authority port, one
		// port+protocol pair per stored port, then the tuning and dial fields.
		builder.scheme = "mierus"
		builder.port = -1
		if username, _ := q["username"].(string); username != "" {
			builder.username, builder.hasUsername = username, true
		}
		if password, _ := q["password"].(string); password != "" {
			builder.password, builder.hasPassword = password, true
		}
		builder.query = append(builder.query, profileStoredQueryItem{key: "profile", value: "default"})
		protocol, ok := profileNewASCIIUpper(profileJSONString(q, "transport"))
		if !ok {
			return "", profileUnsupported("mieru transport is not ASCII")
		}
		if protocol == "" {
			protocol = "TCP"
		}
		if node.Port > 0 {
			builder.query = append(builder.query,
				profileStoredQueryItem{key: "port", value: strconv.Itoa(node.Port)},
				profileStoredQueryItem{key: "protocol", value: protocol})
		}
		for _, item := range profileNewAnyToStrings(q["server_ports"]) {
			part := strings.TrimSpace(item)
			if part == "" {
				continue
			}
			builder.query = append(builder.query,
				profileStoredQueryItem{key: "port", value: part},
				profileStoredQueryItem{key: "protocol", value: protocol})
		}
		if value, _ := q["multiplexing"].(string); value != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "multiplexing", value: value})
		}
		if value, _ := q["traffic_pattern"].(string); value != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "traffic-pattern", value: value})
		}
		builder.query = append(builder.query, profileAdvancedDialQuery(node)...)
	case "snell":
		// Snell.exportToLink: psk as the user name, the authority port always,
		// then version and the fields of the selected Snell version.
		builder.scheme = "snell"
		if psk, _ := q["psk"].(string); psk != "" {
			builder.username, builder.hasUsername = psk, true
		}
		version := profileJSONInt(q, "version")
		builder.query = append(builder.query, profileStoredQueryItem{key: "version", value: strconv.Itoa(version)})
		if userkey, _ := q["userkey"].(string); userkey != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "userkey", value: userkey})
		}
		if reuse, _ := q["reuse"].(bool); reuse {
			builder.query = append(builder.query, profileStoredQueryItem{key: "reuse", value: "1"})
		}
		if network, _ := q["network"].(string); network != "" {
			builder.query = append(builder.query, profileStoredQueryItem{key: "network", value: network})
		}
		if version == 6 {
			if mode, _ := q["mode"].(string); mode != "" {
				builder.query = append(builder.query, profileStoredQueryItem{key: "mode", value: mode})
			}
		} else {
			if obfs, _ := q["obfs_mode"].(string); obfs != "" {
				builder.query = append(builder.query, profileStoredQueryItem{key: "obfs", value: obfs})
			}
			if host, _ := q["obfs_host"].(string); host != "" {
				builder.query = append(builder.query, profileStoredQueryItem{key: "obfs-host", value: host})
			}
		}
		builder.query = append(builder.query, profileAdvancedDialQuery(node)...)
	case "shadowtls":
		// ShadowTls.exportToLink: the password goes to the password slot (the
		// user name stays absent), version first, then TLS and dial fields.
		builder.scheme = "shadowtls"
		version := profileJSONInt(q, "version")
		if version > 1 {
			if password, _ := q["password"].(string); password != "" {
				builder.password, builder.hasPassword = password, true
			}
		}
		builder.query = append(builder.query, profileStoredQueryItem{key: "version", value: strconv.Itoa(version)})
		builder.query = append(builder.query, profileExportTLSQuery(node.TLS)...)
		builder.query = append(builder.query, profileAdvancedDialQuery(node)...)
	}
	return builder.build(), nil
}

// profileAdvancedAsExport maps the import-side node onto the export-side model
// so both slices share one link/identity implementation.
func profileAdvancedAsExport(node *profileStoredAdvanced) *profileExportAdvanced {
	return &profileExportAdvanced{
		Type: node.Type, Name: node.Name, Server: node.Server, Port: node.Port,
		Fields: node.Fields, TLS: node.TLS, Transport: node.Transport,
		Multiplex: node.Multiplex, QUIC: node.QUIC,
		HasTLS: node.HasTLS, HasTr: node.HasTr, HasMux: node.HasMux, HasQUIC: node.HasQUIC,
		AlwaysTLS: node.AlwaysTLS,
	}
}

// profileAdvancedDialQuery maps an advanced node's flat dial fields back to
// the share-link query items DialFields.exportToLink writes, in the same
// order as the simple exporter.
func profileAdvancedDialQuery(node *profileStoredAdvanced) []profileStoredQueryItem {
	simple := &profileStoredSimple{}
	if node == nil {
		return nil
	}
	fields := node.Fields
	if reuse, _ := fields["reuse_addr"].(bool); reuse {
		simple.ReuseAddr = true
	}
	simple.ConnectTimeout, _ = fields["connect_timeout"].(string)
	if tfo, _ := fields["tcp_fast_open"].(bool); tfo {
		simple.TCPFastOpen = true
	}
	if mptcp, _ := fields["tcp_multi_path"].(bool); mptcp {
		simple.TCPMultiPath = true
	}
	if frag, _ := fields["udp_fragment"].(bool); frag {
		simple.UDPFragment = true
	}
	simple.BindInterface, _ = fields["bind_interface"].(string)
	simple.Inet4Bind, _ = fields["inet4_bind_address"].(string)
	simple.Inet6Bind, _ = fields["inet6_bind_address"].(string)
	return profileStoredDialQuery(simple)
}

func profileJSONInt(object map[string]any, key string) int {
	if object == nil {
		return 0
	}
	return configJSONInt(object[key])
}

func profileTuicLinkQuery(node *profileStoredAdvanced) []profileStoredQueryItem {
	q := node.Fields
	query := []profileStoredQueryItem{}
	if value, _ := q["congestion_control"].(string); value != "" {
		query = append(query, profileStoredQueryItem{key: "congestion_control", value: value})
	}
	udpOverStream, _ := q["udp_over_stream"].(bool)
	if !udpOverStream {
		if value, _ := q["udp_relay_mode"].(string); value != "" {
			query = append(query, profileStoredQueryItem{key: "udp_relay_mode", value: value})
		}
	}
	if udpOverStream {
		query = append(query, profileStoredQueryItem{key: "udp_over_stream", value: "true"})
	}
	if zero, _ := q["zero_rtt_handshake"].(bool); zero {
		query = append(query, profileStoredQueryItem{key: "zero_rtt_handshake", value: "true"})
	}
	if value, _ := q["heartbeat"].(string); value != "" {
		query = append(query, profileStoredQueryItem{key: "heartbeat", value: value})
	}
	return query
}

func profileQUICLinkQuery(node *profileStoredAdvanced) []profileStoredQueryItem {
	q := node.Fields
	query := []profileStoredQueryItem{}
	for _, pair := range [][2]string{
		{"idle_timeout", "quic_idle_timeout"},
		{"keep_alive_period", "quic_keep_alive_period"},
		{"stream_receive_window", "quic_stream_receive_window"},
		{"connection_receive_window", "quic_connection_receive_window"},
	} {
		if value, _ := q[pair[0]].(string); value != "" {
			query = append(query, profileStoredQueryItem{key: pair[1], value: value})
		}
	}
	if value := profileJSONInt(q, "max_concurrent_streams"); value > 0 {
		query = append(query, profileStoredQueryItem{key: "quic_max_concurrent_streams", value: strconv.Itoa(value)})
	}
	if value := profileJSONInt(q, "initial_packet_size"); value > 0 {
		query = append(query, profileStoredQueryItem{key: "quic_initial_packet_size", value: strconv.Itoa(value)})
	}
	if value, present := q["disable_path_mtu_discovery"]; present {
		flag, _ := value.(bool)
		query = append(query, profileStoredQueryItem{key: "quic_disable_path_mtu_discovery", value: strconv.FormatBool(flag)})
	}
	return query
}

func profileJSONString(object map[string]any, key string) string {
	value, _ := object[key].(string)
	return value
}

func profileTLSQuery(tls map[string]any) []profileStoredQueryItem {
	var query []profileStoredQueryItem
	if tls == nil {
		return query
	}
	if enabled, _ := tls["enabled"].(bool); enabled {
		query = append(query, profileStoredQueryItem{key: "security", value: "tls"})
	}
	if disableSNI, _ := tls["disable_sni"].(bool); disableSNI {
		query = append(query, profileStoredQueryItem{key: "disable_sni", value: "true"})
	}
	if serverName, _ := tls["server_name"].(string); serverName != "" {
		query = append(query, profileStoredQueryItem{key: "sni", value: serverName})
	}
	if insecure, _ := tls["insecure"].(bool); insecure {
		query = append(query, profileStoredQueryItem{key: "allowInsecure", value: "true"})
	}
	if alpn, ok := tls["alpn"].([]any); ok {
		parts := make([]string, 0, len(alpn))
		for _, item := range alpn {
			if text, ok := item.(string); ok {
				parts = append(parts, text)
			}
		}
		query = append(query, profileStoredQueryItem{key: "alpn", value: strings.Join(parts, ",")})
	}
	if utls, ok := tls["utls"].(map[string]any); ok {
		if fingerprint, _ := utls["fingerprint"].(string); fingerprint != "" {
			query = append(query, profileStoredQueryItem{key: "fp", value: fingerprint})
		}
	}
	return query
}

func profileTransportQuery(transport map[string]any) []profileStoredQueryItem {
	var query []profileStoredQueryItem
	if transport == nil {
		return query
	}
	if kind, _ := transport["type"].(string); kind != "" {
		query = append(query, profileStoredQueryItem{key: "type", value: kind})
	}
	if path, _ := transport["path"].(string); path != "" {
		query = append(query, profileStoredQueryItem{key: "path", value: path})
	}
	if serviceName, _ := transport["service_name"].(string); serviceName != "" {
		query = append(query, profileStoredQueryItem{key: "serviceName", value: serviceName})
	}
	return query
}
