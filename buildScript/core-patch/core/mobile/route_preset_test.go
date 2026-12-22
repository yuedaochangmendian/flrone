package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// The seeding logic runs on every `go test ./mobile/`: a preset's rules become a
// table with one remote provider per referenced tag, and the pinned kernel must
// accept it. The rules here are inline so the bare gate covers the path without
// needing the app repo's asset directory.
func TestRoutePresetRulesSeedProvidersAndValidate(t *testing.T) {
	withRouteStore(t)
	catalog, err := readSimpleRuleSetCatalog()
	if err != nil {
		t.Fatal(err)
	}
	rules := []any{
		map[string]any{"action": "hijack-dns", "protocol": "dns"},
		map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-cn"}},
		map[string]any{"action": "route", "outbound": "direct", "rule_set": "geoip-cn"},
		map[string]any{"action": "route", "outbound": "proxy", "rule_set": []any{"geosite-cn"}},
	}
	route, err := routeObjectFromPresetRules(catalog, rules)
	if err != nil {
		t.Fatalf("the preset must build: %v", err)
	}
	providers, _ := route["rule_set"].([]any)
	// geosite-cn appears twice and geoip-cn once as a bare string: one provider each.
	if len(providers) != 2 {
		t.Fatalf("want one provider per distinct tag, got %#v", providers)
	}
	for _, item := range providers {
		provider, _ := item.(map[string]any)
		if provider["type"] != "remote" || provider["format"] != "binary" || provider["url"] == "" {
			t.Fatalf("provider is not the shared remote shape: %#v", provider)
		}
	}
	resolver, _ := route["default_domain_resolver"].(map[string]any)
	if resolver["server"] != tagDNSRemote {
		t.Fatalf("preset resolver = %#v, want the remote default", route["default_domain_resolver"])
	}
}

// The shipped assets themselves, when the app repo is reachable. The bare gate
// above covers the logic; this covers every file the app actually bundles.
func TestBundledRoutePresetBuildsAValidTable(t *testing.T) {
	root := os.Getenv("FLRONE_ROUTE_PRESET_DIR")
	if root == "" {
		t.Skip("set FLRONE_ROUTE_PRESET_DIR=<repo>/app/src/main/assets/routeprofiles/profile")
	}
	withRouteStore(t)
	paths, err := filepath.Glob(filepath.Join(root, "*.json"))
	if err != nil || len(paths) == 0 {
		t.Fatalf("no bundled presets under %s: %v", root, err)
	}
	catalog, err := readSimpleRuleSetCatalog()
	if err != nil {
		t.Fatal(err)
	}
	for _, path := range paths {
		data, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var preset struct {
			Name  string `json:"name"`
			Rules []any  `json:"rules"`
		}
		if err := json.Unmarshal(data, &preset); err != nil {
			t.Fatalf("%s: the preset must be a {name, rules} object: %v", filepath.Base(path), err)
		}
		if preset.Name == "" || len(preset.Rules) == 0 {
			t.Fatalf("%s: the preset carries no name or rules", filepath.Base(path))
		}
		if _, err := routeObjectFromPresetRules(catalog, preset.Rules); err != nil {
			t.Fatalf("%s: the bundled preset must build: %v", filepath.Base(path), err)
		}
	}
}
