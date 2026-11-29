// S5c, protocol-family importers: profileImportAdvanced dispatches a share
// link to the vmess (URL and V2RayN JSON), vless, trojan and
// hysteria/hysteria2/hy2 parsers, each mirroring its Kotlin type's
// parseFromLink (see profile_import_advanced.go for the oracle and the
// refusal contract). Split out of profile_import_advanced.go; no behavior
// or symbol change.
package mobile

import (
	"encoding/json"
	"strconv"
	"strings"
	"time"
)

// profileImportVMessV2RayN mirrors Vmess.parseV2RayN (Vmess.kt:106) for the
// subset of the V2RayN JSON schema the parity vector exercises. A link with
// fields outside that subset is refused rather than quietly defaulted.
func profileImportVMessV2RayN(payload string) (*profileStoredAdvanced, error) {
	var object map[string]any
	if err := json.Unmarshal([]byte(payload), &object); err != nil {
		return nil, profileUnsupported("vmess base64 body is not a JSON object")
	}
	// Vmess.parseV2RayN reads a fixed key set; every other key (v2rayN's own
	// extras: v/type/ps variants, security, remarks ...) is ignored, not
	// refused.
	uuid := configJSONString(object, "id")
	server := configJSONString(object, "add")
	if uuid == "" || server == "" {
		return nil, profileUnsupported("vmess V2RayN link lacks a valid uuid or address")
	}
	port := profileJSONVariantInt(object["port"])
	if port <= 0 {
		port = 443
	}
	node := &profileStoredAdvanced{
		Type:   "vmess",
		Name:   configJSONString(object, "ps"),
		Server: aceShareHost(server),
		Port:   port,
		Fields: map[string]any{"uuid": uuid, "packet_encoding": "xudp"},
	}
	security := strings.ToLower(strings.TrimSpace(configJSONString(object, "scy")))
	if security != "" && security != "auto" && vmessSecurityKnown(security) {
		node.Fields["security"] = security
	}
	if aid := profileJSONVariantInt(object["aid"]); aid > 0 {
		node.Fields["alter_id"] = aid
	}
	net := singBoxTransportType(configJSONString(object, "net"))
	if net == "raw" {
		net = "tcp"
	}
	// The raw HTTP header: a `type: http` on a tcp/empty net, exactly
	// Vmess.parseV2RayN's rawHttp.
	rawHTTP := (net == "" || net == "tcp") && configJSONString(object, "type") == "http"
	if net == "h2" || rawHTTP {
		net = "http"
	}
	transport := map[string]any{"type": net}
	if net != "" && net != "tcp" {
		if net == "grpc" {
			if serviceName := configJSONString(object, "path"); serviceName != "" {
				transport["service_name"] = serviceName
			}
		} else if path := configJSONString(object, "path"); path != "" {
			if rawHTTP {
				// the raw header's server accepts a comma list of paths
				path = qtSectionFirstSkipEmpty(path, ',')
			}
			if path != "" {
				transport["path"] = path
			}
		}
		if rawHTTP {
			transport["method"] = "GET"
		}
		if host := configJSONString(object, "host"); host != "" {
			if net == "ws" {
				transport["headers"] = map[string]any{"Host": aceShareHost(host)}
			} else {
				transport["host"] = aceShareHost(host)
			}
		}
		node.Transport, node.HasTr = transport, true
	}
	tlsValue := strings.TrimSpace(configJSONString(object, "tls"))
	if tlsValue != "" && !strings.EqualFold(tlsValue, "tls") && !strings.EqualFold(tlsValue, "none") {
		// Vmess.parseV2RayN reports an Error for any other tls mode, which the
		// import check turns into a refusal.
		return nil, profileUnsupported("vmess tls mode not supported by the core: " + tlsValue)
	}
	if strings.EqualFold(tlsValue, "tls") {
		tls := map[string]any{"enabled": true}
		if serverName := configJSONString(object, "sni"); serverName != "" {
			tls["server_name"] = aceShareHost(serverName)
		}
		if alpn := configJSONString(object, "alpn"); alpn != "" {
			tls["alpn"] = stringList(alpn)
		}
		if fingerprint := configJSONString(object, "fp"); fingerprint != "" {
			// importTlsFingerprint drops an unknown fingerprint.
			if normalized, ok := profileTLSFingerprint(fingerprint); ok && normalized != "" {
				tls["utls"] = map[string]any{"enabled": true, "fingerprint": normalized}
			}
		}
		insecure := profileJSONVariantString(object["allowInsecure"])
		if value := profileJSONVariantString(object["insecure"]); value == "1" || value == "true" {
			insecure = "1"
		}
		if insecure == "1" || insecure == "true" {
			tls["insecure"] = true
		}
		if cs := configJSONString(object, "cs"); cs != "" {
			// importTlsCipherSuites keeps the secure suites and drops the rest.
			if suites := profileImportTLSCipherSuites(profileSplitCipherSuites(cs)); len(suites) > 0 {
				tls["cipher_suites"] = suites
			}
		}
		node.TLS, node.HasTLS = tls, true
	}
	// throneExtra carries the TLS/transport/multiplex fields the V2RayN JSON
	// schema has no room for; Vmess.parseV2RayN re-parses it as a query and
	// feeds the same parsers.
	if extra := configJSONString(object, "throneExtra"); extra != "" {
		extraLink := profileParsedLink{Query: profileLinkParseQuery(extra)}
		if transport, hasTransport, err := profileImportTransport(extraLink, node.HasTLS); err != nil {
			return nil, err
		} else if hasTransport {
			node.Transport, node.HasTr = transport, true
		}
		if mux, hasMux, err := profileImportMultiplex(extraLink.Query); err != nil {
			return nil, err
		} else if hasMux {
			node.Multiplex, node.HasMux = mux, true
		}
		if extraLink.Query.Has("globalPadding") && extraLink.Query.Value("globalPadding") == "true" {
			node.Fields["global_padding"] = true
		}
		if extraLink.Query.Has("authenticatedLength") && extraLink.Query.Value("authenticatedLength") == "true" {
			node.Fields["authenticated_length"] = true
		}
		if value := strings.TrimSpace(extraLink.Query.Value("packetEncoding")); value != "" {
			switch value {
			case "xudp", "packetaddr":
				node.Fields["packet_encoding"] = value
			case "none":
				node.Fields["packet_encoding"] = ""
			}
		}
	}
	return node, nil
}

// profileJSONVariantString is JsonObject::variantString: a string keeps its
// text, a number/bool is stringified. V2RayN writes port/aid/insecure as
// strings as often as numbers.
func profileJSONVariantString(value any) string {
	switch typed := value.(type) {
	case string:
		return typed
	case bool:
		if typed {
			return "true"
		}
		return "false"
	case json.Number:
		return typed.String()
	case float64:
		return strconv.FormatFloat(typed, 'g', -1, 64)
	case int:
		return strconv.Itoa(typed)
	case int64:
		return strconv.FormatInt(typed, 10)
	}
	return ""
}

// profileJSONVariantInt is JsonObject::variantInt: a decimal string or a whole
// number, 0 otherwise.
func profileJSONVariantInt(value any) int {
	if text, ok := value.(string); ok {
		number, err := strconv.Atoi(strings.TrimSpace(text))
		if err != nil {
			return 0
		}
		return number
	}
	return configJSONInt(value)
}

func vmessSecurityKnown(security string) bool {
	switch security {
	case "auto", "none", "zero", "aes-128-gcm", "chacha20-poly1305", "aes-128-cfb":
		return true
	}
	return false
}

// profileImportAdvanced dispatches a share link to one of the advanced types.
func profileImportAdvanced(scheme string, link profileParsedLink, raw string) (*profileImportedNode, error) {
	switch scheme {
	case "vmess":
		return profileImportVMess(link, raw)
	case "vless":
		return profileImportVLESS(link)
	case "trojan":
		return profileImportTrojan(link)
	case "hysteria", "hysteria2", "hy2":
		return profileImportHysteria(scheme, link)
	}
	return nil, profileUnsupported("scheme not handled by the advanced importer: " + scheme)
}

func profileImportVMess(link profileParsedLink, raw string) (*profileImportedNode, error) {
	// Vmess.kt:81: the V2RayN base64 JSON form is tried before the URL form.
	payload := raw
	if index := strings.Index(payload, "vmess://"); index >= 0 {
		payload = payload[index+len("vmess://"):]
	}
	if hash := strings.IndexByte(payload, '#'); hash >= 0 {
		payload = payload[:hash]
	}
	if decoded, ok := profileBase64Decode(payload, false); ok && len(decoded) > 0 {
		if node, err := profileImportVMessV2RayN(string(decoded)); err == nil {
			return profileAdvancedNode(node)
		} else if refused, ok := err.(profileImportUnsupported); !ok || refused.Reason != "vmess base64 body is not a JSON object" {
			// Vmess.parseFromLink only falls through to the URL form when the
			// decoded body is not a JSON object; every other V2RayN failure
			// (an invalid tls mode, a missing uuid/add) refuses the profile.
			return nil, err
		}
		// A non-JSON base64 body falls through to the URL form, as Kotlin does.
	}
	if !link.IsValid() || link.Host == "" {
		return nil, profileUnsupported("malformed vmess link")
	}
	node := &profileStoredAdvanced{
		Type:   "vmess",
		Name:   link.Fragment,
		Server: link.Host,
		Port:   link.PortOrDefault(443),
		Fields: map[string]any{"uuid": link.UserName, "packet_encoding": "xudp"},
	}
	if security := link.Query.Value("encryption"); security != "" {
		// vmessImportSecurity: an unknown name warns and falls back to auto.
		lower := strings.ToLower(strings.TrimSpace(security))
		if vmessSecurityKnown(lower) && lower != "auto" {
			node.Fields["security"] = lower
		}
	}
	if link.Query.Has("alterId") {
		if alterID := profileImportQtInt(link.Query.Value("alterId")); alterID > 0 {
			node.Fields["alter_id"] = alterID
		}
	}
	if link.Query.Has("globalPadding") && link.Query.Value("globalPadding") == "true" {
		node.Fields["global_padding"] = true
	}
	if link.Query.Has("authenticatedLength") && link.Query.Value("authenticatedLength") == "true" {
		node.Fields["authenticated_length"] = true
	}
	if value := link.Query.Value("packetEncoding"); value != "" {
		// vmessImportPacketEncoding: none and unknown values both mean "".
		trimmed := strings.TrimSpace(value)
		switch trimmed {
		case "xudp", "packetaddr":
			node.Fields["packet_encoding"] = trimmed
		case "none":
			node.Fields["packet_encoding"] = ""
		}
	}
	// Vmess.parseFromLink's URL form reads neither throneExtra nor pinSHA256
	// (only parseV2RayN reads throneExtra; pinSHA256 belongs to Hysteria), so
	// both are ignored exactly as Kotlin ignores them.

	tls, hasTLS, err := profileImportTLS(link, false, true)
	if err != nil {
		return nil, err
	}
	node.TLS, node.HasTLS = tls, hasTLS
	transport, hasTransport, err := profileImportTransport(link, hasTLS)
	if err != nil {
		return nil, err
	}
	node.Transport, node.HasTr = transport, hasTransport
	mux, hasMux, err := profileImportMultiplex(link.Query)
	if err != nil {
		return nil, err
	}
	node.Multiplex, node.HasMux = mux, hasMux
	return profileAdvancedNode(node)
}

func profileImportQtInt(value string) int {
	text := strings.TrimSpace(value)
	if text == "" {
		return 0
	}
	number, err := strconv.Atoi(text)
	if err != nil {
		return 0
	}
	return number
}

func profileImportVLESS(link profileParsedLink) (*profileImportedNode, error) {
	if !link.IsValid() || link.Host == "" {
		return nil, profileUnsupported("malformed vless link")
	}
	// Vless.parseFromLink reads neither throneExtra nor pinSHA256 (the latter
	// belongs to Hysteria); both are ignored, as Kotlin ignores them.
	encryption := strings.TrimSpace(link.Query.Value("encryption"))
	if encryption == "" || strings.EqualFold(encryption, "none") {
		encryption = "none"
	}
	packetEncoding := "xudp"
	if value := link.Query.Value("packetEncoding"); value != "" {
		// vlessImportPacketEncoding: none and unknown values both mean "".
		trimmed := strings.TrimSpace(value)
		switch trimmed {
		case "xudp", "packetaddr":
			packetEncoding = trimmed
		case "none":
			packetEncoding = ""
		}
	}
	fields := map[string]any{"encryption": encryption, "packet_encoding": packetEncoding}
	if uuid := link.UserName; uuid != "" {
		fields["uuid"] = uuid
	}
	if flow := strings.ToLower(strings.TrimSpace(link.Query.Value("flow"))); flow != "" && flow != "none" {
		// vlessImportFlow keeps the name; dropUnusableVlessFlow then drops an
		// unknown one with a warning, and only the udp443 flow is refused (by
		// VlessChecks.vlessFlow at validation time).
		if flow == "xtls-rprx-vision-udp443" {
			return nil, profileUnsupported("vless flow not supported by the core: " + flow)
		}
		if flow == "xtls-rprx-vision" {
			fields["flow"] = flow
		}
	}
	tls, hasTLS, err := profileImportTLS(link, false, true)
	if err != nil {
		return nil, err
	}
	transport, hasTransport, err := profileImportTransport(link, hasTLS)
	if err != nil {
		return nil, err
	}
	// dropUnusableVlessFlow: Vision works only on TLS (or REALITY) directly
	// over TCP, so it is dropped with a warning everywhere else.
	if _, hasFlow := fields["flow"]; hasFlow && (!hasTLS || hasTransport) {
		delete(fields, "flow")
	}
	mux, hasMux, err := profileImportMultiplex(link.Query)
	if err != nil {
		return nil, err
	}
	node := &profileStoredAdvanced{
		Type: "vless", Name: link.Fragment, Server: link.Host,
		Port: link.PortOrDefault(443), Fields: fields,
		TLS: tls, HasTLS: hasTLS, Transport: transport, HasTr: hasTransport,
		Multiplex: mux, HasMux: hasMux,
	}
	return profileAdvancedNode(node)
}

func profileImportTrojan(link profileParsedLink) (*profileImportedNode, error) {
	if !link.IsValid() || link.Host == "" {
		return nil, profileUnsupported("malformed trojan link")
	}
	// Trojan.parseFromLink never reads pinSHA256 (Hysteria's link key); ignore it.
	fields := map[string]any{}
	if password := link.UserName; password != "" {
		fields["password"] = password
	}
	tls, hasTLS, err := profileImportTLS(link, true, true)
	if err != nil {
		return nil, err
	}
	transport, hasTransport, err := profileImportTransport(link, hasTLS)
	if err != nil {
		return nil, err
	}
	mux, hasMux, err := profileImportMultiplex(link.Query)
	if err != nil {
		return nil, err
	}
	node := &profileStoredAdvanced{
		Type: "trojan", Name: link.Fragment, Server: link.Host,
		Port: link.PortOrDefault(443), Fields: fields,
		TLS: tls, HasTLS: hasTLS, Transport: transport, HasTr: hasTransport,
		Multiplex: mux, HasMux: hasMux,
	}
	return profileAdvancedNode(node)
}

func profileImportHysteria(scheme string, link profileParsedLink) (*profileImportedNode, error) {
	if !link.IsValid() && !link.InvalidPortOnly() || link.Host == "" {
		return nil, profileUnsupported("malformed hysteria link")
	}
	fields := map[string]any{}
	bareHopInterval := ""
	bareHopMax := ""
	outboundType := "hysteria2"
	if scheme == "hysteria" {
		outboundType = "hysteria"
		// v1 rejects any `protocol` other than udp (Kotlin rejectTransport).
		if protocol := strings.TrimSpace(link.Query.Value("protocol")); protocol != "" && !strings.EqualFold(protocol, "udp") {
			return nil, profileUnsupported("hysteria field not ported yet: protocol=" + protocol)
		}
		if auth := link.Query.Value("auth"); auth != "" {
			fields["auth_str"] = auth
		}
		if obfs := link.Query.ValueFully("obfsParam"); obfs != "" {
			fields["obfs"] = obfs
		}
		if value := link.Query.Value("recv_window_conn"); value != "" {
			if window := profileImportQtInt(value); window > 0 {
				fields["recv_window_conn"] = window
			}
		}
		if value := link.Query.Value("recv_window"); value != "" {
			if window := profileImportQtInt(value); window > 0 {
				fields["recv_window"] = window
			}
		}
		if profileTLSBool(link.Query.Value("disable_mtu_discovery")) {
			fields["disable_mtu_discovery"] = true
		}
	} else {
		password := link.UserName
		if link.Password != "" {
			password += ":" + link.Password
		}
		if password != "" {
			fields["password"] = password
		}
		obfsType := strings.ToLower(strings.TrimSpace(link.Query.ValueOr("obfs", "salamander")))
		if link.Query.Has("min_packet_size") || link.Query.Has("max_packet_size") {
			obfsType = "gecko"
		}
		minSize := 0
		maxSize := 0
		if value := link.Query.Value("min_packet_size"); value != "" {
			minSize = profileImportQtInt(value)
		}
		if value := link.Query.Value("max_packet_size"); value != "" {
			maxSize = profileImportQtInt(value)
		}
		if obfs := link.Query.ValueFully("obfs-password"); obfs != "" {
			fields["obfs"] = map[string]any{
				"type":            obfsType,
				"password":        obfs,
				"min_packet_size": minSize,
				"max_packet_size": maxSize,
			}
		}
		for _, field := range []struct{ key, stored string }{
			{"hop_interval_max", "hop_interval_max"}, {"bbr_profile", "bbr_profile"},
		} {
			if !link.Query.Has(field.key) {
				continue
			}
			raw := strings.TrimSpace(link.Query.Value(field.key))
			value := profileHopDuration(raw)
			if field.key == "bbr_profile" {
				// keep(): an unknown profile is dropped with a warning.
				switch value {
				case "standard", "conservative", "aggressive":
					fields[field.stored] = value
				}
				continue
			}
			// keep(): an invalid duration is dropped, not refused.
			if profileValidDuration(value) {
				fields[field.stored] = value
				if value != raw {
					bareHopMax = raw
				}
			}
		}
		if profileTLSBool(link.Query.Value("disable_chrome_parrot")) {
			fields["disable_chrome_parrot"] = true
		}
	}
	if up := profileImportBandwidth(link.Query.ValueFully("upmbps")); up > 0 {
		fields["up_mbps"] = up
	}
	if down := profileImportBandwidth(link.Query.ValueFully("downmbps")); down > 0 {
		fields["down_mbps"] = down
	}
	if link.Query.Has("hop_interval") {
		raw := strings.TrimSpace(link.Query.Value("hop_interval"))
		value := profileHopDuration(raw)
		// keep(): an invalid duration is dropped, not refused.
		if profileValidDuration(value) {
			fields["hop_interval"] = value
			if value != raw {
				bareHopInterval = raw
			}
		}
	}
	if link.Query.Has("mport") {
		ports := profilePortsToPorts(qtSplitSkipEmpty(link.Query.ValueFully("mport"), ","))
		anyPorts := make([]any, 0, len(ports))
		for _, value := range ports {
			anyPorts = append(anyPorts, value)
		}
		fields["server_ports"] = anyPorts
	}
	// Hysteria.dropBadBareHops: Android only. A bare-number hop interval
	// (seconds) that the hop checks reject is dropped with a warning, so the
	// profile imports with the core default instead of being refused.
	if outboundType == "hysteria2" && (bareHopInterval != "" || bareHopMax != "") {
		hopping := false
		if ports, ok := fields["server_ports"].([]any); ok && len(ports) > 0 {
			hopping = true
		}
		if bareHopInterval != "" && hopping {
			if ns, ok := profileDurationNs(profileHopDuration(bareHopInterval)); ok && ns > 0 && ns < 5_000_000_000 {
				delete(fields, "hop_interval")
			}
		}
		if hopping {
			interval, _ := fields["hop_interval"].(string)
			maximum, _ := fields["hop_interval_max"].(string)
			if interval != "" && maximum != "" {
				maxNs, maxOk := profileDurationNs(profileHopDuration(maximum))
				minNs, minOk := profileDurationNs(profileHopDuration(interval))
				bad := maxOk && minOk && maxNs > 0 && (minNs == 0 || minNs > maxNs)
				if bad {
					if bareHopMax != "" {
						delete(fields, "hop_interval_max")
					} else if bareHopInterval != "" {
						delete(fields, "hop_interval")
					}
				}
			}
		}
	}
	tls, _, err := profileImportTLS(link, true, false)
	if err != nil {
		return nil, err
	}
	// pinSHA256 is TLS.certificate_sha256 in the stored form; the Hysteria
	// link key pins a hex/base64 SHA-256, converted exactly as parsePinSha256.
	if link.Query.Has("pinSHA256") {
		pins, err := profileHysteriaPins(link.Query.ValueFully("pinSHA256"))
		if err != nil {
			return nil, err
		}
		existing, _ := tls["certificate_sha256"].([]any)
		for _, pin := range pins {
			duplicate := false
			for _, value := range existing {
				if value == pin {
					duplicate = true
					break
				}
			}
			if !duplicate {
				existing = append(existing, pin)
			}
		}
		tls["certificate_sha256"] = existing
	}
	// QuicFields.parseFromLink writes flat keys into the Hysteria stored form
	// (Kotlin merges quic.exportToJson() into the outbound object).
	if err := profileImportQuicFields(link.Query, fields); err != nil {
		return nil, err
	}
	port := link.PortOrDefault(443)
	if port == 0 && len(qtSplitSkipEmpty(link.Query.ValueFully("mport"), ",")) == 0 {
		port = 443
	}
	node := &profileStoredAdvanced{
		Type: outboundType, Name: link.Fragment, Server: link.Host,
		Port: port, Fields: fields,
		TLS: tls, AlwaysTLS: true,
	}
	return profileAdvancedNode(node)
}

// profileDurationNs is Validation.parseDurationNs: Go duration syntax, the
// same grammar the core parses hop intervals with.
func profileDurationNs(value string) (int64, bool) {
	text := strings.TrimSpace(value)
	if text == "" {
		return 0, false
	}
	duration, err := time.ParseDuration(text)
	if err != nil {
		return 0, false
	}
	return int64(duration), true
}

func profileHopDuration(value string) string {
	if value != "" && strings.Trim(value, "0123456789") == "" {
		return value + "s"
	}
	return value
}

func profilePortsToPorts(ports []string) []string {
	out := make([]string, 0, len(ports))
	for _, raw := range ports {
		value := strings.TrimSpace(raw)
		if value == "" {
			continue
		}
		parts := profilePortRangeParts(value)
		if len(parts) == 2 {
			out = append(out, parts[0]+":"+parts[1])
		} else {
			out = append(out, value+":"+value)
		}
	}
	return out
}

// profilePortRangeParts is Hysteria.portsToPorts' Regex("[:-]").split: split
// on the separator family present, with Java's trailing-empty trimming.
func profilePortRangeParts(value string) []string {
	var parts []string
	switch {
	case strings.Contains(value, ":"):
		parts = strings.Split(value, ":")
	case strings.Contains(value, "-"):
		parts = strings.Split(value, "-")
	default:
		return nil
	}
	for len(parts) > 0 && parts[len(parts)-1] == "" {
		parts = parts[:len(parts)-1]
	}
	return parts
}

// profileHysteriaPins mirrors Hysteria.parsePinSha256: comma-separated hex
// (colons/dashes stripped) or base64 values, deduplicated in order.
func profileHysteriaPins(text string) ([]any, error) {
	var out []any
	for _, raw := range qtSplitSkipEmpty(text, ",") {
		pin := strings.TrimSpace(raw)
		if hash, ok := profileHexSHA256B64(pin); ok {
			out = append(out, hash)
			continue
		}
		clean := strings.TrimSpace(strings.ReplaceAll(strings.ReplaceAll(pin, ":", ""), "-", ""))
		if hash, ok := profileHexSHA256B64(clean); ok {
			out = append(out, hash)
			continue
		}
		urlSafe := strings.ContainsAny(pin, "-_")
		if decoded, ok := profileBase64Decode(pin, urlSafe); ok && len(decoded) == 32 {
			out = append(out, profileBase64Encode(decoded, false, true))
			continue
		}
		return nil, profileUnsupported("hysteria field not ported yet: pinSHA256=" + pin)
	}
	return out, nil
}

// profileImportQuicFields mirrors QuicFields.parseFromLink + exportToJson,
// writing flat keys into the Hysteria stored object.
func profileImportQuicFields(query profileLinkQuery, fields map[string]any) error {
	for _, field := range []struct{ link, stored string }{
		{"quic_idle_timeout", "idle_timeout"}, {"quic_keep_alive_period", "keep_alive_period"},
	} {
		if !query.Has(field.link) {
			continue
		}
		// checked(): an invalid duration is dropped with a warning.
		if value := strings.TrimSpace(query.Value(field.link)); profileValidDuration(value) {
			fields[field.stored] = value
		}
	}
	for _, field := range []struct{ link, stored string }{
		{"quic_stream_receive_window", "stream_receive_window"},
		{"quic_connection_receive_window", "connection_receive_window"},
	} {
		if !query.Has(field.link) {
			continue
		}
		// checked(): an invalid memory size is dropped with a warning.
		if value := strings.TrimSpace(query.Value(field.link)); profileValidMemoryBytes(value) {
			fields[field.stored] = value
		}
	}
	if query.Has("quic_max_concurrent_streams") {
		if value := profileImportQtInt(query.Value("quic_max_concurrent_streams")); value > 0 {
			fields["max_concurrent_streams"] = value
		}
	}
	if query.Has("quic_initial_packet_size") {
		// acceptOptional: a size outside 1200..1452 is dropped, not refused.
		value := profileImportQtInt(query.Value("quic_initial_packet_size"))
		if value > 0 && value >= 1200 && value <= 1452 {
			fields["initial_packet_size"] = value
		}
	}
	if query.Has("quic_disable_path_mtu_discovery") {
		fields["disable_path_mtu_discovery"] = query.Value("quic_disable_path_mtu_discovery") == "true"
	}
	return nil
}

// profileImportBandwidth is Hysteria.clashBandwidthToMbps for the common
// bare-number and <n>Mbps forms; 0 means Kotlin would drop the field.
func profileImportBandwidth(text string) int {
	trimmed := strings.TrimSpace(text)
	if trimmed == "" {
		return 0
	}
	lower := strings.ToLower(trimmed)
	for _, suffix := range []string{"mbps", "mbit", "mb", "m"} {
		if strings.HasSuffix(lower, suffix) {
			trimmed = strings.TrimSpace(trimmed[:len(trimmed)-len(suffix)])
			break
		}
	}
	value, err := strconv.ParseFloat(trimmed, 64)
	if err != nil || value <= 0 {
		return 0
	}
	return int(value + 0.5)
}
