package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

// The bundled preset must produce a table the pinned kernel accepts, with a
// provider for every tag its rules reference. The asset carries no URLs, so the
// mirror choice is applied here exactly as for the default table.
func TestBundledRoutePresetBuildsAValidTable(t *testing.T) {
	withRouteStore(t)
	_, here, _, _ := runtime.Caller(0)
	// core/mobile -> core -> Throne checkout root is not the app repo; the asset
	// path is passed in so the test does not guess a relative layout.
	root := os.Getenv("FLRONE_ROUTE_PRESET_DIR")
	if root == "" {
		t.Skip("set FLRONE_ROUTE_PRESET_DIR=<repo>/app/src/main/assets/routeprofiles/profile")
	}
	_ = here
	data, err := os.ReadFile(filepath.Join(root, "Split_CN_Direct.json"))
	if err != nil {
		t.Fatal(err)
	}
	var preset struct {
		Name  string `json:"name"`
		Rules []any  `json:"rules"`
	}
	if err := json.Unmarshal(data, &preset); err != nil {
		t.Fatal(err)
	}
	if len(preset.Rules) == 0 {
		t.Fatal("the preset carries no rules")
	}
	catalog, err := readSimpleRuleSetCatalog()
	if err != nil {
		t.Fatal(err)
	}
	route, err := routeObjectFromPresetRules(catalog, preset.Rules)
	if err != nil {
		t.Fatalf("the bundled preset must build: %v", err)
	}
	providers, _ := route["rule_set"].([]any)
	if len(providers) == 0 {
		t.Fatal("the preset references rule sets but produced no provider")
	}
	for _, item := range providers {
		provider, _ := item.(map[string]any)
		if provider["url"] == "" {
			t.Fatalf("provider without a url: %#v", provider)
		}
	}
}
