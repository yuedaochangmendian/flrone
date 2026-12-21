package mobile

import (
	"strings"
	"testing"
)

// The default route is what a fresh install actually runs, and no fixture built a
// full config from it: the golden cases all carry hand-written route documents.
// Two defects lived there because of that — the mirror setting never reached the
// default route's rule-set URLs, and the default resolver dropped the outbound
// domain strategy — so this builds from defaultRouteObject and asserts both.

func defaultRouteBuilder(t *testing.T, mirror int, strategy string) *configBuilder {
	t.Helper()
	catalog := simpleRuleSetCatalog{}
	inputs := &simpleConfigInputs{
		Profiles: []simpleConfigProfile{},
		Settings: simpleConfigSettings{
			RuleSetMirror:          mirror,
			OutboundDomainStrategy: strategy,
		},
		RouteObject: defaultRouteObject(catalog),
	}
	// The production path fills this in at config_build.go:262
	// (defaultDomainStrategy: inputs.Settings.OutboundDomainStrategy); the
	// sections read it off ctx, not off settings.
	return &configBuilder{
		inputs:      inputs,
		settings:    inputs.Settings,
		nativeRoute: defaultRouteObject(catalog),
		ctx: configBuildContext{
			defaultDomainStrategy: strategy,
		},
	}
}

// Every remote provider of the default route must go through the chosen mirror.
// Before the fix only the adblock and prerequisite sets were mirrored, so the
// default route fetched straight from raw.githubusercontent.com and, on a
// network that blocks it, started with empty rule-sets — the private / CN / AI
// split silently did nothing.
func TestDefaultRouteProvidersUseTheMirror(t *testing.T) {
	providers, err := defaultRouteBuilder(t, 2, "").nativeRuleSetProviders()
	if err != nil {
		t.Fatalf("nativeRuleSetProviders: %v", err)
	}
	remote := 0
	for _, item := range providers {
		provider, ok := item.(map[string]any)
		if !ok {
			continue
		}
		if typeName, _ := provider["type"].(string); typeName != "remote" {
			continue
		}
		remote++
		url, _ := provider["url"].(string)
		if url == "" {
			t.Fatalf("provider %v has no url", provider["tag"])
		}
		// mirror 2 is gcore.jsdelivr.net; a raw.githubusercontent.com URL means
		// the mirror was not applied.
		if strings.Contains(url, "raw.githubusercontent.com") {
			t.Fatalf("provider %v still fetches from raw.githubusercontent.com: %s", provider["tag"], url)
		}
		if !strings.Contains(url, "gcore.jsdelivr.net") {
			t.Fatalf("provider %v did not use the configured mirror: %s", provider["tag"], url)
		}
	}
	if remote == 0 {
		t.Fatal("the default route has no remote providers")
	}
}

// Mirror 0 means "no mirror": the URL must stay exactly as the catalog wrote it.
func TestDefaultRouteProvidersKeepRawURLWithoutMirror(t *testing.T) {
	providers, err := defaultRouteBuilder(t, 0, "").nativeRuleSetProviders()
	if err != nil {
		t.Fatalf("nativeRuleSetProviders: %v", err)
	}
	for _, item := range providers {
		provider, ok := item.(map[string]any)
		if !ok {
			continue
		}
		if typeName, _ := provider["type"].(string); typeName != "remote" {
			continue
		}
		url, _ := provider["url"].(string)
		if !strings.Contains(url, "raw.githubusercontent.com") {
			t.Fatalf("mirror 0 rewrote provider %v: %s", provider["tag"], url)
		}
	}
}

// The default route names dns-direct with no strategy. Taking that verbatim left
// the "Outbound domain strategy" setting with no effect on the route's resolver;
// the build now fills the gap from the setting, while a document that spells a
// strategy out still wins.
func TestDefaultRouteResolverTakesTheSettingStrategy(t *testing.T) {
	builder := defaultRouteBuilder(t, 0, "prefer_ipv4")
	route, err := builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("buildNativeRouteSection: %v", err)
	}
	resolver, ok := route["default_domain_resolver"].(map[string]any)
	if !ok {
		t.Fatalf("default_domain_resolver = %#v, want an object", route["default_domain_resolver"])
	}
	if resolver["server"] != tagDNSDirect {
		t.Fatalf("resolver server = %v, want %v", resolver["server"], tagDNSDirect)
	}
	if resolver["strategy"] != "prefer_ipv4" {
		t.Fatalf("resolver strategy = %v, want the setting's prefer_ipv4", resolver["strategy"])
	}
}

// A document that names its own strategy keeps it: the setting only fills a gap.
func TestRouteResolverKeepsTheDocumentStrategy(t *testing.T) {
	builder := defaultRouteBuilder(t, 0, "prefer_ipv4")
	builder.nativeRoute["default_domain_resolver"] = map[string]any{
		"server":   tagDNSDirect,
		"strategy": "ipv6_only",
	}
	route, err := builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("buildNativeRouteSection: %v", err)
	}
	resolver, _ := route["default_domain_resolver"].(map[string]any)
	if resolver["strategy"] != "ipv6_only" {
		t.Fatalf("resolver strategy = %v, want the document's ipv6_only", resolver["strategy"])
	}
}
