package mobile

import (
	"encoding/json"
	"testing"
)

// configRegressionBuild parses one stored profile the same way the real build
// does and returns the outbound object it would hand to the kernel.
func configRegressionBuild(t *testing.T, profileType, outboundJSON string) map[string]any {
	t.Helper()
	out, err := configParseOutboundJSON(simpleConfigProfile{ID: 1, Type: profileType, OutboundJSON: outboundJSON})
	if err != nil {
		t.Fatalf("parse %s: %v", profileType, err)
	}
	object, err := configBuildOutbound(out, simpleConfigSettings{})
	if err != nil {
		t.Fatalf("build %s: %v", profileType, err)
	}
	return object
}

// hysteriaObfsType maps "none"/"plain" to an empty type; ObfsActive() then
// drops the obfs block entirely. A remembered password must not enable obfs.
func TestConfigHysteria2ObfsNoneIsInactive(t *testing.T) {
	for _, typeName := range []string{"none", "plain", "NONE", " Plain "} {
		object := configRegressionBuild(t, "hysteria2",
			`{"type":"hysteria2","server":"h.example","server_port":443,"password":"pw","obfs":{"type":"`+typeName+`","password":"secret"},"tls":{"enabled":true}}`)
		if _, ok := object["obfs"]; ok {
			encoded, _ := json.Marshal(object)
			t.Fatalf("obfs.type %q must emit no obfs block, got %s", typeName, encoded)
		}
	}
	object := configRegressionBuild(t, "hysteria2",
		`{"type":"hysteria2","server":"h.example","server_port":443,"password":"pw","obfs":{"type":"salamander","password":"secret"},"tls":{"enabled":true}}`)
	if _, ok := object["obfs"].(map[string]any); !ok {
		t.Fatal("obfs.type salamander must still emit an obfs block")
	}
}

// shadowsocks::Build emits the multiplex block (multiplex.cpp:297-299).
// The registry already parses the stored multiplex object; dropping it
// silently loses the mux setting the user saved.
func TestConfigShadowsocksMultiplexIsEmitted(t *testing.T) {
	object := configRegressionBuild(t, "shadowsocks",
		`{"type":"shadowsocks","server":"s.example","server_port":8388,"method":"aes-128-gcm","password":"pw","multiplex":{"enabled":true,"protocol":"smux","max_connections":8}}`)
	multiplex, ok := object["multiplex"].(map[string]any)
	if !ok {
		encoded, _ := json.Marshal(object)
		t.Fatalf("shadowsocks multiplex must be emitted, got %s", encoded)
	}
	if multiplex["enabled"] != true || multiplex["protocol"] != "smux" || multiplex["max_connections"] != 8 {
		t.Fatalf("multiplex = %#v", multiplex)
	}
}
