// S5c, shared link-field parsers for the advanced importer: the TLS,
// transport (ws/http/grpc/httpupgrade/quic/xhttp/mkcp) and multiplex query
// surfaces that every per-scheme importer feeds on. Split out of
// profile_import_advanced.go (which keeps the stored form and its
// identity/link emission); no behavior or symbol change.
package mobile

import (
	"encoding/json"
	"strings"
)

// --- shared link field parsers ---------------------------------------------

// profileImportTLS parses the share-link TLS field set; Go is now the only
// reader/writer of it. The field set below
// follows the stored TLS contract, and a value that contract normalizes away
// (unknown cipher/curve, invalid duration) is dropped here too; the Go vectors
// pin the resulting bytes.
//
// utlsSupported mirrors UTls.supported: Hysteria and TUIC set it false, where
// parseFromLink keeps any non-empty fp verbatim instead of validating it.
func profileImportTLS(link profileParsedLink, requireTLS bool, utlsSupported bool) (map[string]any, bool, error) {
	query := link.Query
	refuse := func(key string) (map[string]any, bool, error) {
		return nil, false, profileUnsupported("unsupported TLS field: " + key)
	}
	security := strings.ToLower(strings.TrimSpace(query.Value("security")))
	enabled := requireTLS
	securityOff := security == "none" || security == "false" || security == "0"
	if security != "" {
		// Tls.parseFromLink assigns `enabled = security in (tls,true,1,reality)`
		// and never reports an unknown value: it simply leaves TLS off (an sna
		// or a Reality key can still turn it on below).
		enabled = security == "tls" || security == "true" || security == "1" || security == "reality"
	}
	// Kotlin reads the remaining TLS keys even with security off; an sni or a
	// Reality key still turns TLS on.
	if query.Has("sni") && !securityOff {
		enabled = true
	}
	if query.Has("peer") && !securityOff {
		enabled = true
	}
	// A pbk turns Reality on even when security=none/absent (Tls.parseFromLink
	// ends with `if (reality.public_key.isNotEmpty()) enabled = true`).
	if query.Has("pbk") {
		enabled = true
	}
	if !enabled {
		return map[string]any{}, false, nil
	}
	tls := map[string]any{"enabled": true}
	if profileTLSBool(query.Value("disable_sni")) {
		tls["disable_sni"] = true
	}
	if query.Has("sni") {
		tls["server_name"] = aceShareHost(query.Value("sni"))
	}
	if query.Has("peer") {
		tls["server_name"] = aceShareHost(query.Value("peer"))
	}
	if query.Has("allowInsecure") && profileTLSBool(query.Value("allowInsecure")) {
		tls["insecure"] = true
	}
	if query.Has("allow_insecure") && profileTLSBool(query.Value("allow_insecure")) {
		tls["insecure"] = true
	}
	if query.Has("insecure") && profileTLSBool(query.Value("insecure")) {
		tls["insecure"] = true
	}
	if query.Has("alpn") {
		tls["alpn"] = stringList(query.ValueFully("alpn"))
	}
	for _, field := range []struct{ link, stored string }{
		{"tls_min_version", "min_version"}, {"tls_max_version", "max_version"},
	} {
		if !query.Has(field.link) {
			continue
		}
		value := strings.TrimSpace(query.Value(field.link))
		// checked() in Tls.parseFromLink drops an unknown version with a
		// warning; it does not refuse the link.
		switch value {
		case "1.0", "1.1", "1.2", "1.3":
			tls[field.stored] = value
		}
	}
	if query.Has("tls_cipher_suites") {
		if suites := profileImportTLSCipherSuites(profileSplitCipherSuites(query.ValueFully("tls_cipher_suites"))); len(suites) > 0 {
			tls["cipher_suites"] = suites
		}
	}
	if query.Has("cs") {
		if suites := profileImportTLSCipherSuites(profileSplitCipherSuites(query.ValueFully("cs"))); len(suites) > 0 {
			tls["cipher_suites"] = suites
		} else {
			delete(tls, "cipher_suites")
		}
	}
	if query.Has("tls_curve_preferences") {
		if curves := profileImportTLSKnownCurves(strings.Split(query.Value("tls_curve_preferences"), ",")); len(curves) > 0 {
			tls["curve_preferences"] = curves
		}
	}
	if query.Has("tls_certificate") {
		tls["certificate"] = qtStringList(query.Value("tls_certificate"), ",")
	}
	if query.Has("tls_certificate_path") {
		tls["certificate_path"] = query.Value("tls_certificate_path")
	}
	if query.Has("pcs") {
		// certificateSha256FromPcs reports an Error for a non-hex item (the
		// profile is then refused by the import check) and returns no pin; an
		// empty value is valid and leaves the field empty.
		raw := query.ValueFully("pcs")
		pins := profileCertificatePins(raw)
		if profilePCSHasInvalidItem(raw) {
			return refuse("pcs=" + strings.TrimSpace(raw))
		}
		if len(pins) > 0 {
			tls["certificate_sha256"] = pins
		}
	}
	if query.Has("tls_certificate_public_key_sha256") {
		tls["certificate_public_key_sha256"] = stringList(query.Value("tls_certificate_public_key_sha256"))
	}
	if query.Has("tls_client_certificate") {
		tls["client_certificate"] = qtStringList(query.Value("tls_client_certificate"), ",")
	}
	if query.Has("tls_client_certificate_path") {
		tls["client_certificate_path"] = query.Value("tls_client_certificate_path")
	}
	if query.Has("tls_client_key") {
		tls["client_key"] = qtStringList(query.Value("tls_client_key"), ",")
	}
	if query.Has("tls_client_key_path") {
		tls["client_key_path"] = query.Value("tls_client_key_path")
	}
	if query.Has("tls_fragment") {
		tls["fragment"] = query.Value("tls_fragment") == "true"
	}
	if query.Has("tls_fragment_fallback_delay") {
		if value := strings.TrimSpace(query.Value("tls_fragment_fallback_delay")); profileValidDuration(value) {
			tls["fragment_fallback_delay"] = value
		}
	}
	if query.Has("tls_record_fragment") && query.Value("tls_record_fragment") == "true" {
		tls["record_fragment"] = true
	}
	if query.Has("tls_spoof") {
		if value := strings.TrimSpace(query.Value("tls_spoof")); value != "" {
			tls["spoof"] = value
		}
	}
	if query.Has("tls_spoof_method") {
		if value := strings.TrimSpace(query.Value("tls_spoof_method")); value != "" {
			if _, hasSpoof := tls["spoof"]; hasSpoof {
				tls["spoof_method"] = value
			}
		}
	}
	if query.Has("tls_spoof_enabled") {
		tls["spoof_enabled"] = query.Value("tls_spoof_enabled") == "true"
	}
	if query.Has("tls_tricks") {
		tls["tls_tricks"] = map[string]any{"mixedcase_sni": query.Value("tls_tricks") == "true"}
	}
	if query.Has("fp") {
		raw := query.Value("fp")
		if utlsSupported {
			// importTlsFingerprint keeps a known value (or its lower-cased
			// spelling) and drops anything else with a warning: no uTLS block.
			if fingerprint, ok := profileTLSFingerprint(raw); ok && fingerprint != "" {
				tls["utls"] = map[string]any{"enabled": true, "fingerprint": fingerprint}
			}
		} else if raw != "" {
			tls["utls"] = map[string]any{"enabled": true, "fingerprint": raw}
		}
	}
	// Ech.parseFromLink: the short form and the explicit fields all feed the
	// same object; exportToJson writes the Ace query name and resolver.
	ech := map[string]any{}
	if query.Has("ech") {
		value := strings.TrimSpace(query.ValueFully("ech"))
		echEnabled := value != "" && value != "0" && value != "false"
		if echEnabled {
			if value != "1" && value != "true" {
				if strings.Contains(value, "://") || strings.Contains(value, ".") {
					name, resolver := profileECHTarget(value)
					if name != "" {
						ech["query_server_name"] = aceShareHost(name)
					}
					if resolver != "" {
						ech["resolver"] = resolver
					}
				} else if config := profileECHConfig([]string{value}); config != nil {
					ech["config"] = config
				}
			}
			ech["enabled"] = true
		}
	}
	if query.Has("ech_enabled") {
		ech["enabled"] = query.Value("ech_enabled") == "true"
	}
	if query.Has("ech_config") {
		items := qtSplitSkipEmpty(query.ValueFully("ech_config"), ",")
		if config := profileECHConfig(items); config != nil {
			ech["config"] = config
		}
	}
	if query.Has("ech_config_path") {
		ech["config_path"] = query.Value("ech_config_path")
	}
	if query.Has("ech_server_name") {
		if name := query.Value("ech_server_name"); name != "" {
			ech["query_server_name"] = aceShareHost(name)
		}
	}
	if enabledValue, _ := ech["enabled"].(bool); enabledValue {
		tls["ech"] = ech
	}
	// Reality.parseFromLink plus Xray's pqv (ML-DSA-65) key.
	if query.Has("pbk") {
		publicKey := strings.TrimSpace(query.Value("pbk"))
		if strings.HasSuffix(publicKey, "=") {
			// importRealityPublicKey drops trailing '=' only when the unpadded
			// key is a valid 32-byte base64url value.
			unpadded := strings.TrimRight(publicKey, "=")
			if decoded, ok := profileBase64Decode(unpadded, true); ok && len(decoded) == 32 {
				publicKey = unpadded
			}
		}
		shortID := strings.TrimSpace(query.Value("sid"))
		reality := map[string]any{"enabled": true}
		if publicKey != "" {
			reality["public_key"] = publicKey
		}
		if shortID != "" {
			reality["short_id"] = shortID
		}
		if query.Has("pqv") {
			verify := strings.TrimSpace(query.Value("pqv"))
			if verify != "" {
				if !profileValidMLDSA(verify) {
					return refuse("pqv")
				}
				reality["mldsa65_verify"] = verify
			}
		}
		tls["reality"] = reality
		// A public key turns Reality on even when security=none/absent.
		tls["enabled"] = true
	}
	return tls, true, nil
}

// qtStringList is QtStrings.split(value, sep): every part, including empty
// ones, is kept. tlsLinkList (stringList) drops empties instead.
func qtStringList(value, sep string) []any {
	parts := strings.Split(value, sep)
	out := make([]any, 0, len(parts))
	for _, part := range parts {
		out = append(out, part)
	}
	return out
}

// qtSplitSkipEmpty is QtStrings.splitSkipEmpty.
func qtSplitSkipEmpty(value, sep string) []string {
	parts := strings.Split(value, sep)
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

// profileCertificatePins mirrors certificateSha256FromPcs: only valid 64-hex
// pins are kept, exactly as Kotlin's import does for the `pcs` link key.
func profileCertificatePins(text string) []any {
	var out []any
	for _, item := range qtSplitSkipEmpty(text, ",") {
		if pin, ok := profileHexSHA256B64(item); ok {
			out = append(out, pin)
		}
	}
	return out
}

// profilePCSHasInvalidItem is the Error half of certificateSha256FromPcs: an
// item that is neither empty nor a 64-digit hex SHA-256 is reported, and the
// import check then refuses the profile.
func profilePCSHasInvalidItem(text string) bool {
	for _, item := range qtSplitSkipEmpty(text, ",") {
		value := strings.TrimSpace(item)
		if value == "" {
			continue
		}
		if _, ok := profileHexSHA256B64(value); !ok {
			return true
		}
	}
	return false
}

func profileTLSBool(value string) bool {
	return strings.ReplaceAll(value, "1", "true") == "true"
}

func validFingerprint(fingerprint string) bool {
	return profileFingerprintValues[fingerprint]
}

func aceShareHost(host string) string {
	if host == "" || configIsASCII(host) {
		return host
	}
	if ace, ok := configToACE(host); ok {
		return ace
	}
	return host
}

func stringList(value string) []any {
	parts := strings.Split(value, ",")
	items := make([]any, 0, len(parts))
	for _, part := range parts {
		trimmed := strings.TrimSpace(part)
		if trimmed != "" {
			items = append(items, trimmed)
		}
	}
	return items
}

// profileImportTransport parses the link transport field set.
// Supported: ws/http/grpc/httpupgrade/quic with their common headers/early-data
// fields, plus xhttp (including the Xray `extra` object's scalar fields, raw
// xmux and headers map) and mkcp. Fields that fail validation (an invalid
// method or duration) are dropped; a type or mode the core rejects is refused,
// as the stored transport contract requires.
func profileImportTransport(link profileParsedLink, tlsEnabled bool) (map[string]any, bool, error) {
	query := link.Query
	linkType := singBoxTransportType(query.Value("type"))
	rawHTTP := (linkType == "" || linkType == "tcp" || linkType == "raw") && query.Value("headerType") == "http"
	kind := ""
	if query.Has("type") {
		kind = linkType
		if kind == "raw" {
			kind = "tcp"
		}
	}
	if rawHTTP || kind == "h2" {
		kind = "http"
	}
	if kind == "" || kind == "tcp" {
		// Transport.exportToJson returns {} for tcp, so Kotlin reads the other
		// transport keys onto the model and then never writes them: a plain
		// TCP link carries no transport block, whatever else it names.
		return nil, false, nil
	}
	switch kind {
	case "ws", "http", "httpupgrade", "grpc", "quic", "xhttp", "mkcp":
	default:
		// Transport.validate reports an Error for a type outside
		// singBoxTransports, so the profile is refused exactly as Kotlin does.
		return nil, false, profileUnsupported("transport type not supported by the core: " + kind)
	}
	if kind == "mkcp" {
		return profileImportKCPTransport(query)
	}
	if kind == "xhttp" {
		return profileImportXHTTPTransport(query)
	}
	transport := map[string]any{"type": kind}
	path := query.ValueFully("path")
	if rawHTTP {
		path = qtSectionFirstSkipEmpty(path, ',')
	}
	if kind == "grpc" {
		if value := query.ValueFully("serviceName"); value != "" {
			transport["service_name"] = value
		}
	} else if path != "" {
		transport["path"] = path
	}
	if rawHeaders := query.ValueFully("headers"); rawHeaders != "" {
		pairs := strings.Split(rawHeaders, "|")
		if len(pairs)%2 != 0 {
			// Kotlin warns and clears the headers list; it is not a refusal.
			pairs = nil
		}
		if len(pairs) > 0 {
			headers := map[string]any{}
			for index := 0; index < len(pairs); index += 2 {
				headers[pairs[index]] = pairs[index+1]
			}
			transport["headers"] = headers
		}
	}
	host := query.ValueFully("host")
	if host != "" {
		switch kind {
		case "ws":
			headers, _ := transport["headers"].(map[string]any)
			if headers == nil {
				headers = map[string]any{}
			}
			headers["Host"] = aceShareHost(host)
			transport["headers"] = headers
		case "http", "httpupgrade":
			// Transport.exportToJson writes `host` only for these two types;
			// grpc/quic keep the parsed value on the model but drop it from the
			// stored form.
			transport["host"] = aceShareHost(host)
		}
	}
	if query.Has("method") {
		// checked() drops a token Validation.httpToken refuses.
		if method := strings.TrimSpace(query.Value("method")); profileValidHTTPToken(method) && method != "" {
			transport["method"] = method
		}
	} else if rawHTTP || kind == "h2" {
		transport["method"] = "GET"
	}
	for _, field := range []struct{ link, stored string }{
		{"idle_timeout", "idle_timeout"}, {"ping_timeout", "ping_timeout"},
	} {
		if !query.Has(field.link) {
			continue
		}
		value := strings.TrimSpace(query.Value(field.link))
		// checked() drops an invalid duration.
		if value != "" && profileValidDuration(value) {
			transport[field.stored] = value
		}
	}
	if query.Has("max_early_data") {
		// A negative or unparsable number keeps the default (0), so the
		// field stays unset.
		if value := profileImportQtInt(query.Value("max_early_data")); value > 0 {
			transport["max_early_data"] = value
		}
	}
	if query.Has("early_data_header_name") {
		if value := query.Value("early_data_header_name"); value != "" {
			transport["early_data_header_name"] = value
		}
	}
	// Transport.exportToJson splits `?ed=` out of the ws path into the same
	// two fields; the importer must reproduce that normalization.
	if path, ok := transport["path"].(string); ok && strings.Contains(path, "?ed=") {
		parts := strings.Split(path, "?ed=")
		if len(parts) >= 2 {
			transport["path"] = parts[0]
			if value := profileImportQtInt(parts[1]); value > 0 {
				transport["max_early_data"] = value
			}
			transport["early_data_header_name"] = "Sec-WebSocket-Protocol"
		}
	}
	return transport, true, nil
}

// profileValidHTTPToken is Validation.httpToken restricted to ASCII tokens
// (the only forms a share link writes): non-empty visible ASCII minus delimiters.
func profileValidHTTPToken(text string) bool {
	if text == "" {
		return true
	}
	for _, r := range text {
		if r < 0x21 || r > 0x7e || strings.ContainsRune("()<>@,;:\\\"/[]?={} \t", r) {
			return false
		}
	}
	return true
}

func qtSectionFirstSkipEmpty(value string, separator rune) string {
	for _, part := range strings.Split(value, string(separator)) {
		if part != "" {
			return part
		}
	}
	return ""
}

// profileImportKCPTransport parses the Xray KCP link keys into the kernel's
// mkcp transport block (Transport.parseKcpLink + exportToJson).
func profileImportKCPTransport(query profileLinkQuery) (map[string]any, bool, error) {
	transport := map[string]any{"type": "mkcp"}
	for _, field := range []struct{ link, stored string }{
		{"mtu", "mtu"}, {"tti", "tti"},
		{"uplinkCapacity", "uplink_capacity"}, {"downlinkCapacity", "downlink_capacity"},
		{"readBufferSize", "read_buffer_size"}, {"writeBufferSize", "write_buffer_size"},
	} {
		if !query.Has(field.link) {
			continue
		}
		if value := profileImportQtInt(query.Value(field.link)); value > 0 {
			transport[field.stored] = value
		}
	}
	if query.Has("congestion") {
		switch strings.ToLower(strings.TrimSpace(query.Value("congestion"))) {
		case "1", "true", "yes":
			transport["congestion"] = true
		}
	}
	if query.Has("headerType") {
		if value := strings.TrimSpace(query.Value("headerType")); value != "" {
			transport["header_type"] = value
		}
	}
	if query.Has("seed") {
		if value := query.ValueFully("seed"); value != "" {
			transport["seed"] = value
		}
	}
	return transport, true, nil
}

// profileImportXHTTPTransport parses the link's xhttp form (extra fields).
// The xhttp mode list and x_padding_bytes default are pinned to the stored
// transport contract. The Xray `extra` object keeps every subfield the writer
// emits, including `xmux` (verbatim) and `headers` (as the stored headers object).
func profileImportXHTTPTransport(query profileLinkQuery) (map[string]any, bool, error) {
	transport := map[string]any{"type": "xhttp"}
	if query.Has("host") {
		transport["host"] = aceShareHost(query.ValueFully("host"))
	}
	if path := query.ValueFully("path"); path != "" {
		transport["path"] = path
	}
	if rawHeaders := query.ValueFully("headers"); rawHeaders != "" {
		if headers := profileHeaderPairs(rawHeaders); len(headers) > 0 {
			transport["headers"] = headers
		}
	}
	mode := strings.TrimSpace(query.Value("mode"))
	if mode != "" {
		transport["mode"] = mode
	}
	xPadding := strings.TrimSpace(query.Value("x_padding_bytes"))
	if raw := query.ValueFully("extra"); strings.TrimSpace(raw) != "" {
		var extra map[string]any
		if err := json.Unmarshal([]byte(raw), &extra); err != nil || len(extra) == 0 {
			// Kotlin warns and keeps the defaults; an unusable blob stores no
			// field, which matches the JVM oracle's exportToJson.
		} else {
			var err error
			xPadding, mode, err = profileXHTTPExtra(extra, transport, xPadding, mode)
			if err != nil {
				return nil, false, err
			}
		}
	}
	if xPadding == "" {
		xPadding = "100-1000"
	}
	// Transport.parseXhttpLink applies the explicit query key after `extra`:
	// an x_padding_bytes in the link wins over the one inside the blob.
	if query.Has("x_padding_bytes") {
		if value := strings.TrimSpace(query.Value("x_padding_bytes")); value != "" {
			xPadding = value
		}
	}
	transport["x_padding_bytes"] = xPadding
	if mode != "" && !profileXHTTPModeKnown(mode) {
		// The `extra` object can carry the mode too; Transport.validate refuses
		// a value outside XHTTP_MODES wherever it came from.
		return nil, false, profileUnsupported("transport mode not supported by the core: " + mode)
	}
	if mode != "" {
		transport["mode"] = mode
	}
	return transport, true, nil
}

// profileHeaderPairs splits the link's `headers` value the way
// Transport.parseFromLink does: "|"-separated key/value pairs; an odd count
// clears the list (a warning, not a refusal).
func profileHeaderPairs(raw string) map[string]any {
	pairs := strings.Split(raw, "|")
	if len(pairs)%2 != 0 {
		return nil
	}
	headers := map[string]any{}
	for index := 0; index < len(pairs); index += 2 {
		headers[pairs[index]] = pairs[index+1]
	}
	return headers
}

func profileXHTTPModeKnown(mode string) bool {
	switch mode {
	case "", "auto", "packet-up", "stream-up", "stream-one":
		return true
	}
	return false
}

// profileXHTTPExtra applies the fields of Xray's xhttp `extra` object.
// `xmux` is kept verbatim (a raw object the core accepts, so every subfield
// round-trips); `headers` becomes the stored headers object exactly as
// JsonValues.objectToPairList/pairListToObject would write it.
func profileXHTTPExtra(extra map[string]any, transport map[string]any, xPadding, mode string) (string, string, error) {
	str := func(keys ...string) string {
		for _, key := range keys {
			if value, ok := extra[key].(string); ok {
				return value
			}
		}
		return ""
	}
	boolean := func(keys ...string) bool {
		for _, key := range keys {
			if value, ok := extra[key].(bool); ok && value {
				return true
			}
		}
		return false
	}
	if value := str("mode"); value != "" {
		mode = strings.TrimSpace(value)
	}
	if value := str("xPaddingBytes", "x_padding_bytes"); value != "" {
		xPadding = strings.TrimSpace(value)
	}
	for _, field := range []struct {
		keys   []string
		stored string
	}{
		{[]string{"noGRPCHeader", "no_grpc_header"}, "no_grpc_header"},
		{[]string{"noSSEHeader", "no_sse_header"}, "no_sse_header"},
		{[]string{"xPaddingObfsMode", "x_padding_obfs_mode"}, "x_padding_obfs_mode"},
	} {
		if boolean(field.keys...) {
			transport[field.stored] = true
		}
	}
	stringsList := []struct {
		keys   []string
		stored string
	}{
		{[]string{"scMaxEachPostBytes", "sc_max_each_post_bytes"}, "sc_max_each_post_bytes"},
		{[]string{"scMinPostsIntervalMs", "sc_min_posts_interval_ms"}, "sc_min_posts_interval_ms"},
		{[]string{"scStreamUpServerSecs", "sc_stream_up_server_secs"}, "sc_stream_up_server_secs"},
		{[]string{"xPaddingKey", "x_padding_key"}, "x_padding_key"},
		{[]string{"xPaddingHeader", "x_padding_header"}, "x_padding_header"},
		{[]string{"xPaddingPlacement", "x_padding_placement"}, "x_padding_placement"},
		{[]string{"xPaddingMethod", "x_padding_method"}, "x_padding_method"},
		{[]string{"uplinkHTTPMethod", "uplink_http_method"}, "uplink_http_method"},
		{[]string{"sessionIDPlacement", "session_placement"}, "session_placement"},
		{[]string{"sessionIDKey", "session_key"}, "session_key"},
		{[]string{"seqPlacement", "seq_placement"}, "seq_placement"},
		{[]string{"seqKey", "seq_key"}, "seq_key"},
		{[]string{"uplinkDataPlacement", "uplink_data_placement"}, "uplink_data_placement"},
		{[]string{"uplinkDataKey", "uplink_data_key"}, "uplink_data_key"},
		{[]string{"uplinkChunkSize", "uplink_chunk_size"}, "uplink_chunk_size"},
		{[]string{"sessionIDTable", "session_id_table"}, "session_id_table"},
		{[]string{"sessionIDLength", "session_id_length"}, "session_id_length"},
		{[]string{"congestionController", "congestion_controller"}, "congestion_controller"},
	}
	for _, field := range stringsList {
		if value := strings.TrimSpace(str(field.keys...)); value != "" {
			transport[field.stored] = value
		}
	}
	for _, field := range []struct {
		keys   []string
		stored string
	}{
		{[]string{"scMaxBufferedPosts", "sc_max_buffered_posts"}, "sc_max_buffered_posts"},
		{[]string{"cwnd"}, "cwnd"},
	} {
		for _, key := range field.keys {
			if value, ok := extra[key]; ok {
				if number := configJSONInt(value); number > 0 {
					transport[field.stored] = number
				}
				break
			}
		}
	}
	// xmux: Transport.parseXhttpExtra copies the raw object; exportToJson only
	// writes it back when it is not empty.
	if value, present := extra["xmux"]; present {
		if nested, ok := value.(map[string]any); ok && len(nested) > 0 {
			transport["xmux"] = nested
		}
	}
	// headers: only when the link itself carried none (stored-transport guard).
	if value, present := extra["headers"]; present {
		if nested, ok := value.(map[string]any); ok && len(nested) > 0 {
			if existing, _ := transport["headers"].(map[string]any); len(existing) == 0 {
				headers := map[string]any{}
				for key, item := range nested {
					if text, ok := item.(string); ok {
						headers[key] = text
					} else {
						headers[key] = ""
					}
				}
				transport["headers"] = headers
			}
		}
	}
	return xPadding, mode, nil
}

// profileImportMultiplex mirrors Multiplex.parseFromLink + exportToJson:
// `mux` marks the state (unspecified when absent, off/on when present).
// Without `mux` the settings are dropped even when the mux_* keys are present,
// exactly as Kotlin does (exportToJson returns {}).
func profileImportMultiplex(query profileLinkQuery) (map[string]any, bool, error) {
	if !query.Has("mux") {
		return nil, false, nil
	}
	enabled := query.Value("mux") == "true"
	block := map[string]any{"enabled": enabled}
	if !enabled {
		return block, true, nil
	}
	if query.Has("mux_protocol") {
		// A protocol outside the three supported mux kinds is dropped; the
		// multiplex block itself stays (Custom multiplex with no protocol is
		// valid).
		protocol := strings.TrimSpace(query.Value("mux_protocol"))
		switch protocol {
		case "smux", "yamux", "h2mux":
			block["protocol"] = protocol
		}
	}
	for _, field := range []struct{ key, stored string }{
		{"mux_max_connections", "max_connections"},
		{"mux_min_streams", "min_streams"},
		{"mux_max_streams", "max_streams"},
	} {
		if query.Has(field.key) {
			if value := profileImportQtInt(query.Value(field.key)); value > 0 {
				block[field.stored] = value
			}
		}
	}
	if profileTLSBool(query.Value("mux_padding")) {
		block["padding"] = true
	}
	if profileTLSBool(query.Value("brutal_enabled")) {
		brutal := map[string]any{"enabled": true}
		up := profileImportQtInt(query.Value("brutal_up_mbps"))
		if up <= 0 {
			up = 1
		}
		down := profileImportQtInt(query.Value("brutal_down_mbps"))
		if down <= 0 {
			down = 1
		}
		brutal["up_mbps"] = up
		brutal["down_mbps"] = down
		block["brutal"] = brutal
	}
	return block, true, nil
}

func singBoxTransportType(value string) string {
	text := strings.ToLower(strings.TrimSpace(value))
	switch text {
	case "websocket":
		return "ws"
	case "kcp":
		return "mkcp"
	default:
		return text
	}
}
