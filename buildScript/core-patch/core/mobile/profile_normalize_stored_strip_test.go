package mobile

import (
	stdjson "encoding/json"
	"strings"
	"testing"
)

func normalizeStoredStripDocument(t *testing.T, document string) profileStoredNormalizeResult {
	t.Helper()
	format := profileFormatStoredStrip
	payload, err := stdjson.Marshal(profileDocumentRequest{JSON: &document, Format: &format})
	if err != nil {
		t.Fatalf("encode payload: %v", err)
	}
	answer, err := handleProfileNormalize(payload)
	if err != nil {
		t.Fatalf("handleProfileNormalize(stored-strip): %v", err)
	}
	result, ok := answer.(profileStoredNormalizeResult)
	if !ok {
		t.Fatalf("handleProfileNormalize answered %T, want profileStoredNormalizeResult", answer)
	}
	return result
}

// strictStoredJSON normalises a document through the strict stored path and
// fails the test when it is refused. The strip tests use it as the oracle: the
// padded document must canonicalise to exactly what the same document without
// the unknown keys answers, so no expectation has to be hand-written twice.
func strictStoredJSON(t *testing.T, document string) string {
	t.Helper()
	result := normalizeStoredProfileDocument(t, document)
	if !result.Supported {
		t.Fatalf("the oracle document was refused: %s", result.Reason)
	}
	return result.JSON
}

// TestProfileNormalizeStoredStripMatchesStrict pins the contract: the unknown
// keys disappear and the strict normalizer sees exactly the plain document.
func TestProfileNormalizeStoredStripMatchesStrict(t *testing.T) {
	tests := []struct {
		name    string
		plain   string
		padded  string
		refusal string
	}{
		{
			name: "simple: top-level and tls",
			plain: `{"type":"http","server":"h","server_port":8080,"username":"u",` +
				`"tls":{"enabled":true,"server_name":"sni.example"}}`,
			padded: `{"type":"http","server":"h","server_port":8080,"username":"u",` +
				`"future":1,"tls":{"enabled":true,"server_name":"sni.example","future":"x"}}`,
			refusal: "future",
		},
		{
			name:  "simple: a block that belongs to another type is removed",
			plain: `{"type":"socks","server":"h","server_port":1080,"username":"u"}`,
			padded: `{"type":"socks","server":"h","server_port":1080,"username":"u",` +
				`"tls":{"enabled":true,"server_name":"sni.example"}}`,
			refusal: "tls",
		},
		{
			name: "advanced: top-level, tls, transport and multiplex",
			plain: `{"type":"vmess","server":"h","server_port":443,"uuid":"u","packet_encoding":"xudp",` +
				`"tls":{"enabled":true,"server_name":"sni.example","utls":{"enabled":true,"fingerprint":"chrome"}},` +
				`"transport":{"type":"ws","path":"/ws"},` +
				`"multiplex":{"enabled":true,"protocol":"smux","brutal":{"enabled":true,"up_mbps":10,"down_mbps":10}}}`,
			padded: `{"type":"vmess","server":"h","server_port":443,"uuid":"u","packet_encoding":"xudp",` +
				`"future":true,` +
				`"tls":{"enabled":true,"server_name":"sni.example","future":1,` +
				`"utls":{"enabled":true,"fingerprint":"chrome"}},` +
				`"transport":{"type":"ws","path":"/ws","future":1},` +
				`"multiplex":{"enabled":true,"protocol":"smux","future":1,` +
				`"brutal":{"enabled":true,"up_mbps":10,"down_mbps":10,"future":1}}}`,
			refusal: "future",
		},
		{
			name: "advanced: shadowsocks multiplex",
			plain: `{"type":"shadowsocks","server":"h","server_port":8388,"method":"aes-256-gcm",` +
				`"password":"p","multiplex":{"enabled":false}}`,
			padded: `{"type":"shadowsocks","server":"h","server_port":8388,"method":"aes-256-gcm",` +
				`"password":"p","future":1,"multiplex":{"enabled":false,"future":1}}`,
			refusal: "future",
		},
		{
			name: "hysteria2: top-level, obfs and realm",
			plain: `{"type":"hysteria2","server":"h","server_port":443,"password":"p",` +
				`"obfs":{"type":"salamander","password":"q","min_packet_size":0,"max_packet_size":0},` +
				`"realm":{"server_url":"https://realm.example","realm_id":"room",` +
				`"port_mapping":{"enabled":true,"timeout":"30s"}}}`,
			padded: `{"type":"hysteria2","server":"h","server_port":443,"password":"p","future":1,` +
				`"obfs":{"type":"salamander","password":"q","min_packet_size":0,"max_packet_size":0,"future":1},` +
				`"realm":{"server_url":"https://realm.example","realm_id":"room","future":1,` +
				`"port_mapping":{"enabled":true,"timeout":"30s","future":1}}}`,
			refusal: "future",
		},
		{
			name: "openvpn: top-level, servers, tls, control wrap and pull filters",
			plain: `{"type":"openvpn","server":"h","server_port":1194,` +
				`"servers":[{"server":"a.example.com","server_port":443,"network":"tcp"}],` +
				`"tls":{"server_name":"vpn.example",` +
				`"control_wrap":{"type":"tls-crypt","key":["abc"],"direction":"client"}},` +
				`"pull_filters":[{"action":"ignore","text":"route"}]}`,
			padded: `{"type":"openvpn","server":"h","server_port":1194,"future":1,` +
				`"servers":[{"server":"a.example.com","server_port":443,"network":"tcp","future":1}],` +
				`"tls":{"server_name":"vpn.example","future":1,` +
				`"control_wrap":{"type":"tls-crypt","key":["abc"],"direction":"client","future":1}},` +
				`"pull_filters":[{"action":"ignore","text":"route","future":1}]}`,
			refusal: "future",
		},
		{
			name: "openconnect: token, mobile, csd, tncc and form entries",
			plain: `{"type":"openconnect","server":"h","server_port":443,"username":"u",` +
				`"token":{"mode":"totp","secret":"s"},` +
				`"mobile":{"platform_version":"14","device_type":"phone"},` +
				`"csd":{"wrapper_path":"/csd"},` +
				`"tncc":{"user_agent":"ua","certificates":[{"certificate_path":"/c.pem"}]},` +
				`"form_entries":[{"form_id":"f","name":"n","value":"v"}]}`,
			padded: `{"type":"openconnect","server":"h","server_port":443,"username":"u","future":1,` +
				`"token":{"mode":"totp","secret":"s","future":1},` +
				`"mobile":{"platform_version":"14","device_type":"phone","future":1},` +
				`"csd":{"wrapper_path":"/csd","future":1},` +
				`"tncc":{"user_agent":"ua","future":1,` +
				`"certificates":[{"certificate_path":"/c.pem","future":1}]},` +
				`"form_entries":[{"form_id":"f","name":"n","value":"v","future":1}]}`,
			refusal: "future",
		},
		{
			name: "wireguard: peer fields",
			plain: `{"type":"wireguard","private_key":"` + wgPrivateKey + `",` +
				`"peers":[{"address":"p.example.com","port":51820,"public_key":"` + wgPublicKey + `"}]}`,
			padded: `{"type":"wireguard","private_key":"` + wgPrivateKey + `","future":1,` +
				`"peers":[{"address":"p.example.com","port":51820,"public_key":"` + wgPublicKey + `","future":1}]}`,
			refusal: "future",
		},
	}
	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			// The padded document must actually be refused by the strict path,
			// otherwise the pair would not test the strip at all.
			strict := normalizeStoredProfileDocument(t, test.padded)
			if strict.Supported {
				t.Fatalf("the strict path accepted the padded document: %s", strict.JSON)
			}
			if !strings.Contains(strict.Reason, test.refusal) {
				t.Fatalf("strict reason = %q, want it to name %q", strict.Reason, test.refusal)
			}
			want := strictStoredJSON(t, test.plain)
			result := normalizeStoredStripDocument(t, test.padded)
			if !result.Supported {
				t.Fatalf("strip refused the padded document: %s", result.Reason)
			}
			if result.JSON != want {
				t.Fatalf("strip answer = %s\nwant            %s", result.JSON, want)
			}
			// A stripped document is canonical already: stripping it again must
			// answer the same bytes.
			again := normalizeStoredStripDocument(t, result.JSON)
			if !again.Supported || again.JSON != result.JSON {
				t.Fatalf("strip is not idempotent: %+v", again)
			}
		})
	}
}

// TestProfileNormalizeStoredStripCanonicalBytes pins one actual answer, so the
// equality oracle above cannot go green on a systematically wrong normalizer.
func TestProfileNormalizeStoredStripCanonicalBytes(t *testing.T) {
	document := `{"type":"http","server":"h","server_port":8080,"future":{"a":1},` +
		`"tls":{"enabled":true,"server_name":"sni.example","future":1}}`
	want := `{"server":"h","server_port":8080,"tls":{"enabled":true,"server_name":"sni.example"},"type":"http"}`
	result := normalizeStoredStripDocument(t, document)
	if !result.Supported {
		t.Fatalf("strip refused the document: %s", result.Reason)
	}
	if result.JSON != want {
		t.Fatalf("strip answer = %s\nwant          %s", result.JSON, want)
	}
}

// TestProfileNormalizeStoredStripKeepsValueRefusals pins the boundary: the
// strip only removes unknown keys, so a malformed modelled value still refuses.
func TestProfileNormalizeStoredStripKeepsValueRefusals(t *testing.T) {
	cases := []struct {
		name     string
		document string
		reason   string
	}{
		{
			name:     "hysteria2 obfs is not an object",
			document: `{"type":"hysteria2","server":"h","server_port":443,"obfs":"x"}`,
			reason:   "obfs is not an object",
		},
		{
			name: "multiplex is not an object",
			document: `{"type":"vmess","server":"h","server_port":443,"uuid":"u",` +
				`"packet_encoding":"xudp","multiplex":"x"}`,
			reason: "multiplex is not an object",
		},
		{
			name:     "openvpn servers is not an array",
			document: `{"type":"openvpn","servers":{}}`,
			reason:   "servers is not an array",
		},
		{
			name:     "unknown type",
			document: `{"type":"tailscale","future":1}`,
			reason:   "tailscale",
		},
	}
	for _, test := range cases {
		t.Run(test.name, func(t *testing.T) {
			if profileRetiredStoredDocument(test.document) {
				t.Skip("retired endpoint outbound type (t14)")
			}
			result := normalizeStoredStripDocument(t, test.document)
			if result.Supported {
				t.Fatalf("strip accepted the document: %s", result.JSON)
			}
			if !strings.Contains(result.Reason, test.reason) || result.JSON != "" {
				t.Fatalf("reason = %q, json = %q", result.Reason, result.JSON)
			}
		})
	}
}

// TestProfileNormalizeStoredStripCoversEveryNormalizerType is the drift guard:
// a normalizer type without a strip table would refuse the escape hatch for a
// reason the user cannot act on.
func TestProfileNormalizeStoredStripCoversEveryNormalizerType(t *testing.T) {
	for rawType := range profileStoredNormalizers {
		if profileStoredStripTopKeys(rawType) == nil {
			t.Errorf("stored type %q has no strip field table", rawType)
		}
	}
}

func TestProfileNormalizeStoredStripErrors(t *testing.T) {
	format := profileFormatStoredStrip
	for _, document := range []string{"", `[]`, `{"type":""}`, `{"type":"socks"`} {
		t.Run(document, func(t *testing.T) {
			payload, err := stdjson.Marshal(profileDocumentRequest{JSON: &document, Format: &format})
			if err != nil {
				t.Fatal(err)
			}
			if _, err := handleProfileNormalize(payload); err == nil {
				t.Fatalf("document accepted: %s", document)
			}
		})
	}
}

func TestProfileNormalizeStoredStripReplyShape(t *testing.T) {
	result := normalizeStoredStripDocument(t, `{"type":"socks","future":1}`)
	if !result.Supported || result.JSON != `{"type":"socks"}` {
		t.Fatalf("reply = %+v", result)
	}
	encoded, err := stdjson.Marshal(result)
	if err != nil {
		t.Fatal(err)
	}
	var decoded map[string]any
	if err := stdjson.Unmarshal(encoded, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded["supported"] != true || decoded["json"] != `{"type":"socks"}` {
		t.Fatalf("reply = %s", encoded)
	}
	if _, present := decoded["reason"]; present {
		t.Fatalf("a successful reply carries a reason: %s", encoded)
	}
	refused := normalizeStoredStripDocument(t, `{"type":"tailscale"}`)
	encoded, err = stdjson.Marshal(refused)
	if err != nil {
		t.Fatal(err)
	}
	decoded = nil
	if err := stdjson.Unmarshal(encoded, &decoded); err != nil {
		t.Fatal(err)
	}
	if decoded["supported"] != false {
		t.Fatalf("refused reply = %s", encoded)
	}
	if _, present := decoded["json"]; present {
		t.Fatalf("a refused reply carries json: %s", encoded)
	}
	if reason, ok := decoded["reason"].(string); !ok || reason == "" {
		t.Fatalf("a refused reply carries no reason: %s", encoded)
	}
}
