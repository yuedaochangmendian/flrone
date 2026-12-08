package mobile

import "testing"

// The custom platform JSON escape hatches are gone: endpoints, services and
// experimental carry only what the generator produced. These pin that, so a
// hand-written fragment cannot come back through a settings row.
func TestPlatformSectionsCarryOnlyGeneratedContent(t *testing.T) {
	builder := &configBuilder{settings: simpleConfigSettings{}}
	builder.endpoints = []any{map[string]any{"type": "wireguard", "tag": "warp"}}
	if got := builder.buildEndpointSection(); len(got) != 1 {
		t.Fatalf("endpoints must be exactly the generated ones: %#v", got)
	}
	if got := builder.buildServicesSection(); len(got) != 1 {
		t.Fatalf("only the api service must remain: %#v", got)
	}
	experimental := builder.buildExperimentalSection()
	if _, present := experimental["cache_file"]; !present {
		t.Fatalf("the generated cache_file key is missing: %#v", experimental)
	}
	for _, key := range []string{"geox", "v2ray_api"} {
		if _, present := experimental[key]; present {
			t.Fatalf("%s must not appear without a generator for it: %#v", key, experimental)
		}
	}
}
