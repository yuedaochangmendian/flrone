package mobile

import "testing"

// The editor's picker offers the whole bett-rules catalog, so a rule can name a
// tag the table has no provider for. The save path must give it one — and must
// still refuse a name the catalog does not know. The catalog is injected so this
// runs under a bare `go test`, with no installed srslist.h.
func routeTestCatalog() simpleRuleSetCatalog {
	return parseSimpleRuleSetCatalog("srslist.h", `
		{"geosite-cn", "https://example.invalid/geosite-cn.srs"}
		{"geoip-cn", "https://example.invalid/geoip-cn.srs"}
	`)
}

func TestSaveDerivesCatalogProvidersForReferencedTags(t *testing.T) {
	route := map[string]any{
		"rules": []any{
			map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-cn", "geoip-cn"}},
			map[string]any{"action": "route", "outbound": "proxy", "rule_set": "geosite-cn"},
		},
		"final": "proxy",
	}
	missing, err := routeObjectUndeclaredTags(route)
	if err != nil {
		t.Fatal(err)
	}
	// A tag repeated across rules is derived once.
	if len(missing) != 2 {
		t.Fatalf("want two distinct undeclared tags, got %#v", missing)
	}
	routeObjectAddCatalogProviders(route, missing, routeTestCatalog())
	sets, _ := route["rule_set"].([]any)
	if len(sets) != 2 {
		t.Fatalf("want one provider per tag, got %#v", sets)
	}
	for _, item := range sets {
		provider, _ := item.(map[string]any)
		if provider["type"] != "remote" || provider["format"] != "binary" || provider["url"] == "" {
			t.Fatalf("derived provider is not the shared remote shape: %#v", provider)
		}
	}
	if err := normalizeRouteObject(route); err != nil {
		t.Fatalf("the derived table must validate: %v", err)
	}
}

func TestSaveLeavesUnknownTagsForValidationToRefuse(t *testing.T) {
	route := map[string]any{
		"rules": []any{
			map[string]any{"action": "route", "outbound": "direct", "rule_set": []any{"geosite-no-such-name-xyz"}},
		},
		"final": "proxy",
	}
	missing, err := routeObjectUndeclaredTags(route)
	if err != nil {
		t.Fatal(err)
	}
	routeObjectAddCatalogProviders(route, missing, routeTestCatalog())
	if sets, _ := route["rule_set"].([]any); len(sets) != 0 {
		t.Fatalf("an unknown name must not get a provider: %#v", sets)
	}
	if err := normalizeRouteObject(route); err == nil {
		t.Fatal("validation must still refuse the undefined provider")
	}
}

// A declared provider is left exactly as the editor wrote it: derivation adds, it
// never rewrites a local or inline provider the user configured.
func TestSaveKeepsDeclaredProvidersUntouched(t *testing.T) {
	declared := map[string]any{
		"type": "local", "tag": "geosite-cn", "format": "binary", "path": "my.srs",
	}
	route := map[string]any{
		"rule_set": []any{declared},
		"rules": []any{
			map[string]any{"action": "route", "outbound": "direct", "rule_set": "geosite-cn"},
		},
		"final": "proxy",
	}
	missing, err := routeObjectUndeclaredTags(route)
	if err != nil {
		t.Fatal(err)
	}
	if len(missing) != 0 {
		t.Fatalf("a declared tag is not missing: %#v", missing)
	}
	routeObjectAddCatalogProviders(route, missing, routeTestCatalog())
	sets, _ := route["rule_set"].([]any)
	if len(sets) != 1 {
		t.Fatalf("a declared provider must not be duplicated: %#v", sets)
	}
	if got, _ := sets[0].(map[string]any); got["type"] != "local" || got["path"] != "my.srs" {
		t.Fatalf("the declared provider was rewritten: %#v", got)
	}
}
