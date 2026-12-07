package mobile

import "testing"

// The platform JSON fallbacks (t11): custom endpoints/services are appended, the
// experimental object is merged over the generated keys, and broken text is
// tolerated exactly like customInbound (an empty object).
func TestCustomPlatformJSONSections(t *testing.T) {
	builder := &configBuilder{settings: simpleConfigSettings{
		CustomEndpoints:    `{"endpoints":[{"type":"wireguard","tag":"wg","address":["10.0.0.2/32"],"private_key":"k","peers":[]}]}`,
		CustomServices:     `{"services":[{"type":"ccm","tag":"ccm"}]}`,
		CustomExperimental: `{"geox":{"enabled":true},"v2ray_api":{"listen":"127.0.0.1:8080"}}`,
	}}
	builder.endpoints = []any{map[string]any{"type": "wireguard", "tag": "warp"}}
	endpoints := builder.buildEndpointSection()
	if len(endpoints) != 2 {
		t.Fatalf("endpoints = %#v", endpoints)
	}
	custom, ok := endpoints[1].(map[string]any)
	if !ok || custom["type"] != "wireguard" || custom["tag"] != "wg" {
		t.Fatalf("custom endpoint = %#v", endpoints[1])
	}
	services := builder.buildServicesSection()
	if len(services) != 2 {
		t.Fatalf("services = %#v", services)
	}
	if services[0].(map[string]any)["type"] != "api" || services[1].(map[string]any)["type"] != "ccm" {
		t.Fatalf("services = %#v", services)
	}
	experimental := builder.buildExperimentalSection()
	if _, present := experimental["cache_file"]; !present {
		t.Fatalf("generated experimental keys missing: %#v", experimental)
	}
	if _, present := experimental["geox"]; !present {
		t.Fatalf("custom experimental not merged: %#v", experimental)
	}
	if _, present := experimental["v2ray_api"]; !present {
		t.Fatalf("custom experimental not merged: %#v", experimental)
	}
}

func TestCustomPlatformJSONToleratesEmptyAndBrokenText(t *testing.T) {
	builder := &configBuilder{settings: simpleConfigSettings{
		CustomEndpoints: "not json",
	}}
	if got := builder.buildEndpointSection(); len(got) != 0 {
		t.Fatalf("broken endpoints JSON must add nothing: %#v", got)
	}
	if got := builder.buildServicesSection(); len(got) != 1 {
		t.Fatalf("the api service must stay: %#v", got)
	}
	if got := builder.buildExperimentalSection(); len(got) != 1 {
		t.Fatalf("only cache_file must stay: %#v", got)
	}
}
