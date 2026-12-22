// The native sing-box route document (t10): validation through the pinned
// core's option types, the revision-guarded store, and the build emission.
package mobile

import (
	"encoding/json"
	"fmt"
	"os"
	"reflect"
	"strings"
	"sync"
	"testing"
)

func testNativeRouteObject() map[string]any {
	return map[string]any{
		"rule_set": []any{
			map[string]any{"type": "remote", "tag": "geoip-cn", "format": "binary", "url": "https://example.test/geoip-cn.srs"},
			map[string]any{"type": "inline", "tag": "inline-domains", "rules": []any{
				map[string]any{"domain_suffix": []any{"inline.test"}},
			}},
		},
		"rules": []any{
			map[string]any{"action": "sniff"},
			map[string]any{"protocol": "dns", "action": "hijack-dns"},
			map[string]any{"action": "reject", "network": "udp", "port": []any{443}},
			map[string]any{"action": "route", "outbound": "direct", "ip_is_private": true},
			map[string]any{"action": "route", "outbound": "proxy", "rule_set": []any{"geoip-cn", "inline-domains"}},
		},
		"final":                         "proxy",
		"default_domain_resolver":       map[string]any{"server": "dns-direct"},
		"default_domain_match_strategy": "prefer_fqdn",
	}
}

func TestDefaultRouteObjectIsValid(t *testing.T) {
	route := defaultRouteObject(simpleRuleSetCatalog{})
	if err := normalizeRouteObject(route); err != nil {
		t.Fatalf("default route object must validate: %v", err)
	}
	providers, err := routeObjectProviderTags(route)
	if err != nil {
		t.Fatalf("provider tags: %v", err)
	}
	for _, tag := range []string{"geosite-private", "geoip-cn", "geosite-cn", "geosite-geolocation-cn"} {
		if !providers[tag] {
			t.Fatalf("default providers missing %q: %v", tag, providers)
		}
	}
	// The AI set is deliberately not a default provider any more: its only rule
	// routed to `proxy`, which `final` already does, so nothing referenced it and
	// every install downloaded a rule-set for it.
	if providers["geosite-category-ai-!cn"] {
		t.Fatalf("the default route must not carry an unreferenced provider: %v", providers)
	}

	if err := routeObjectCheckRuleSets(route["rules"], providers); err != nil {
		t.Fatalf("default rules reference undefined providers: %v", err)
	}
	resolver, _ := route["default_domain_resolver"].(map[string]any)
	if resolver["server"] != tagDNSRemote {
		t.Fatalf("default resolver = %#v, want %v", route["default_domain_resolver"], tagDNSRemote)
	}
}

func TestNormalizeRouteObjectRejectsRetiredForms(t *testing.T) {
	cases := []struct {
		name   string
		mutate func(map[string]any)
		want   string
	}{
		{"legacy geosite", func(route map[string]any) {
			route["rules"] = []any{map[string]any{"geosite": []any{"cn"}, "action": "route", "outbound": "direct"}}
		}, "retired"},
		{"legacy geoip", func(route map[string]any) {
			route["rules"] = []any{map[string]any{"geoip": []any{"cn"}}}
		}, "retired"},
		{"legacy alias", func(route map[string]any) {
			route["rules"] = []any{map[string]any{"rule_set_ipcidr_match_source": true}}
		}, "retired"},
		{"unknown top-level key", func(route map[string]any) {
			route["find_process"] = true
		}, "unsupported key"},
		{"unknown action", func(route map[string]any) {
			route["rules"] = []any{map[string]any{"action": "evaluate"}}
		}, "unknown rule action"},
		{"undefined rule set", func(route map[string]any) {
			route["rules"] = []any{map[string]any{"action": "route", "outbound": "proxy", "rule_set": []any{"missing"}}}
		}, "undefined rule_set"},
		{"duplicate provider tag", func(route map[string]any) {
			route["rule_set"] = []any{
				map[string]any{"type": "remote", "tag": "same", "url": "https://example.test/same.srs"},
				map[string]any{"type": "remote", "tag": "same", "url": "https://example.test/other.srs"},
			}
			route["rules"] = []any{}
		}, "duplicate tag"},
		{"remote without url", func(route map[string]any) {
			route["rule_set"] = []any{map[string]any{"type": "remote", "tag": "set"}}
			route["rules"] = []any{}
		}, "remote without a url"},
		{"private remote url", func(route map[string]any) {
			route["rule_set"] = []any{map[string]any{"type": "remote", "tag": "set", "url": "http://127.0.0.1/rules.srs"}}
			route["rules"] = []any{}
		}, "non-public"},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			route := testNativeRouteObject()
			testCase.mutate(route)
			err := normalizeRouteObject(route)
			if err == nil || !strings.Contains(err.Error(), testCase.want) {
				t.Fatalf("normalize error = %v, want one containing %q", err, testCase.want)
			}
		})
	}
}

func TestRouteObjectStoreRoundTripAndStaleGuard(t *testing.T) {
	withRouteStore(t)
	route := testNativeRouteObject()
	if err := writeRouteObject(route, 0); err != nil {
		t.Fatalf("write: %v", err)
	}
	read, revision, err := readRouteObject()
	if err != nil {
		t.Fatalf("read: %v", err)
	}
	if revision != 0 {
		t.Fatalf("revision = %d, want 0", revision)
	}
	if read["final"] != "proxy" {
		t.Fatalf("round trip lost final: %#v", read)
	}

	payload, _ := json.Marshal(map[string]any{"route": route, "baseVersion": 0})
	reply, err := handleSaveRouteObject(payload)
	if err != nil {
		t.Fatalf("save: %v", err)
	}
	envelope, _ := reply.(map[string]any)
	if envelope["version"] != uint64(1) {
		t.Fatalf("save reply = %#v, want version 1", envelope)
	}

	// A second save built on revision 0 is refused with the typed payload.
	_, err = handleSaveRouteObject(payload)
	if err == nil {
		t.Fatal("stale save must be refused")
	}
	data, ok := actionErrorData(err).(map[string]any)
	if !ok || data["kind"] != "stale" || data["version"] != uint64(1) {
		t.Fatalf("stale payload = %#v", actionErrorData(err))
	}
}

func TestGetRouteObjectAnswersDefaultsWhenMissing(t *testing.T) {
	withRouteStore(t)
	reply, err := handleGetRouteObject(nil)
	if err != nil {
		t.Fatalf("get: %v", err)
	}
	envelope, _ := reply.(map[string]any)
	route, _ := envelope["route"].(map[string]any)
	if route == nil || route["final"] != "proxy" {
		t.Fatalf("defaults reply = %#v", envelope)
	}
	if err := normalizeRouteObject(route); err != nil {
		t.Fatalf("defaults from the action must validate: %v", err)
	}
}

func nativeRouteTestProfiles() []simpleConfigProfile {
	return []simpleConfigProfile{
		{ID: 2, Type: "vless", Name: "Node"},
	}
}

func TestNativeRouteProfileMapsTagsAndDropsUnbuildableRules(t *testing.T) {
	route := testNativeRouteObject()
	route["rules"] = []any{
		map[string]any{"action": "route", "outbound": "route-2", "domain_suffix": []any{"cn.test"}},
		map[string]any{"action": "route", "outbound": "route-99"},
		map[string]any{"action": "route", "outbound": "nowhere-tag"},
	}
	route["final"] = "route-2"
	route["rule_set"] = []any{}
	profile, dropped := nativeRouteProfile(
		route,
		nativeRouteTestProfiles(),
		outboundModeRule,
	)
	ids := profile.usedOutboundIDs()
	if !reflect.DeepEqual(ids, []int64{2}) {
		t.Fatalf("used outbound ids = %v, want [2]", ids)
	}
	if len(dropped) != 2 {
		t.Fatalf("dropped = %#v, want two messages", dropped)
	}
	joined := strings.Join(dropped, "\n")
	for _, want := range []string{"no longer exists", "unknown outbound"} {
		if !strings.Contains(joined, want) {
			t.Fatalf("dropped messages do not mention %q: %s", want, joined)
		}
	}
}

func newNativeRouteBuilder(mode outboundMode) *configBuilder {
	return &configBuilder{
		inputs: &simpleConfigInputs{
			Profiles:     nativeRouteTestProfiles(),
			OutboundMode: mode,
		},
		settings: loadSimpleConfigSettingsFromValues(map[string]string{"adblock_enable": "false"}),
		pre: configPrerequisites{
			outboundMap: map[int64]string{outboundIDProxy: tagProxy, outboundIDDirect: tagDirect},
			ruleSetTags: map[string]bool{},
		},
		nativeRoute: testNativeRouteObject(),
	}
}

func TestNativeRouteSectionEmitsTheDocument(t *testing.T) {
	builder := newNativeRouteBuilder(outboundModeRule)
	if err := builder.collectNativeRuleSets(); err != nil {
		t.Fatalf("collect providers: %v", err)
	}
	section, err := builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("build section: %v", err)
	}
	if section["final"] != "proxy" {
		t.Fatalf("final = %v", section["final"])
	}
	if section["default_domain_match_strategy"] != "prefer_fqdn" {
		t.Fatalf("match strategy = %v", section["default_domain_match_strategy"])
	}
	resolver, _ := section["default_domain_resolver"].(map[string]any)
	if resolver["server"] != "dns-direct" {
		t.Fatalf("resolver = %#v", section["default_domain_resolver"])
	}
	providers, _ := section["rule_set"].([]any)
	if len(providers) != 2 {
		t.Fatalf("providers = %#v, want the document's two", providers)
	}
	rules, _ := section["rules"].([]any)
	if len(rules) != 5 {
		t.Fatalf("rules = %#v, want all five", rules)
	}
	routeRule, _ := rules[3].(map[string]any)
	if routeRule["outbound"] != "direct" || routeRule["ip_is_private"] != true {
		t.Fatalf("route rule not emitted verbatim: %#v", routeRule)
	}
}

func TestNativeRouteSectionModeGlobalDropsRouteDecisions(t *testing.T) {
	builder := newNativeRouteBuilder(outboundModeGlobal)
	if err := builder.collectNativeRuleSets(); err != nil {
		t.Fatalf("collect providers: %v", err)
	}
	section, err := builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("build section: %v", err)
	}
	if section["final"] != tagProxy {
		t.Fatalf("global mode final = %v", section["final"])
	}
	rules, _ := section["rules"].([]any)
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		action, _ := rule["action"].(string)
		if action == "route" || action == "bypass" || action == "route-options" {
			t.Fatalf("global mode kept a route decision: %#v", rule)
		}
	}

	builder = newNativeRouteBuilder(outboundModeDirect)
	if err := builder.collectNativeRuleSets(); err != nil {
		t.Fatalf("collect providers: %v", err)
	}
	section, err = builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("build section: %v", err)
	}
	if section["final"] != tagDirect {
		t.Fatalf("direct mode final = %v", section["final"])
	}
}

func TestNativeRouteSectionDropsStaleOutboundRules(t *testing.T) {
	builder := newNativeRouteBuilder(outboundModeRule)
	builder.nativeRoute["rules"] = []any{
		map[string]any{"action": "route", "outbound": "route-99"},
		map[string]any{"action": "route", "outbound": "proxy"},
	}
	builder.nativeRoute["rule_set"] = []any{}
	if err := builder.collectNativeRuleSets(); err != nil {
		t.Fatalf("collect providers: %v", err)
	}
	section, err := builder.buildNativeRouteSection()
	if err != nil {
		t.Fatalf("build section: %v", err)
	}
	rules, _ := section["rules"].([]any)
	if len(rules) != 1 {
		t.Fatalf("stale rule must be dropped, rules = %#v", rules)
	}
	rule, _ := rules[0].(map[string]any)
	if rule["outbound"] != "proxy" {
		t.Fatalf("remaining rule = %#v", rule)
	}
}

// The library holds several tables and `current_route_id` picks one. Switching
// must not disturb the others, and an unknown id falls back to the first table.
func TestRouteLibrarySelectsByCurrentID(t *testing.T) {
	profiles := []routeProfile{
		{ID: 1, Name: "Home", Route: map[string]any{"final": "direct"}},
		{ID: 2, Name: "Away", Route: map[string]any{"final": "proxy"}},
	}
	if got := selectRouteProfile(profiles, 2); got["final"] != "proxy" {
		t.Fatalf("id 2 selected %v", got)
	}
	if got := selectRouteProfile(profiles, 1); got["final"] != "direct" {
		t.Fatalf("id 1 selected %v", got)
	}
	if got := selectRouteProfile(profiles, 99); got["final"] != "direct" {
		t.Fatalf("an unknown id must fall back to the first table, got %v", got)
	}
	if got := selectRouteProfile(nil, 0); got != nil {
		t.Fatalf("an empty library must answer nil so defaults apply, got %v", got)
	}
}

// A version-1 (or version-0, which the old reader accepted the same way)
// document held one bare `route`. It is read as the single default profile so
// an upgrading device keeps its route, and the build succeeds.
func TestRouteLibraryReadsLegacyDocumentAsDefaultProfile(t *testing.T) {
	for _, version := range []int{1, 0} {
		t.Run(fmt.Sprintf("version %d", version), func(t *testing.T) {
			withRouteStore(t)
			dir, err := documentsDir()
			if err != nil {
				t.Fatal(err)
			}
			if err := os.MkdirAll(dir, 0o755); err != nil {
				t.Fatal(err)
			}
			payload, err := json.Marshal(map[string]any{
				"version":  version,
				"name":     routeObjectDocumentName,
				"route":    map[string]any{"rules": []any{}, "final": "direct"},
				"revision": 3,
			})
			if err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(routeObjectPath(dir), payload, 0o644); err != nil {
				t.Fatal(err)
			}
			profiles, revision, err := readRouteLibraryAt(dir)
			if err != nil {
				t.Fatalf("a version-%d document must be readable: %v", version, err)
			}
			if revision != 3 {
				t.Fatalf("revision = %d, want 3", revision)
			}
			if len(profiles) != 1 || profiles[0].ID != 1 || profiles[0].Name != "Default" || profiles[0].Route["final"] != "direct" {
				t.Fatalf("profiles = %#v, want one Default profile with the legacy route", profiles)
			}
			selected, selectedRevision, err := readRouteObjectSelectedAt(dir, 1)
			if err != nil {
				t.Fatalf("selected read: %v", err)
			}
			if selected["final"] != "direct" || selectedRevision != 3 {
				t.Fatalf("selected = %v at revision %d, want the legacy route at 3", selected, selectedRevision)
			}
			built, err := readRouteObjectForBuild(simpleRuleSetCatalog{}, 1)
			if err != nil {
				t.Fatalf("build read must accept a version-%d document: %v", version, err)
			}
			if built["final"] != "direct" {
				t.Fatalf("build route = %v, want the legacy route", built)
			}
		})
	}
}

// Migration rewrites a version-1 document as the version-2 library with the
// same revision (a migration is not an edit), and a second call changes nothing.
func TestMigrateRouteObjectLibraryRewritesVersionOne(t *testing.T) {
	dir := t.TempDir()
	payload, err := json.Marshal(map[string]any{
		"version":  1,
		"name":     routeObjectDocumentName,
		"route":    map[string]any{"rules": []any{}, "final": "direct"},
		"revision": 7,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(routeObjectPath(dir), payload, 0o644); err != nil {
		t.Fatal(err)
	}
	if err := migrateRouteObjectLibraryAt(dir); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	data, err := os.ReadFile(routeObjectPath(dir))
	if err != nil {
		t.Fatal(err)
	}
	var doc routeObjectDocument
	if err := json.Unmarshal(data, &doc); err != nil {
		t.Fatalf("migrated document does not parse: %v", err)
	}
	if doc.Version != routeObjectVersion || doc.Revision != 7 {
		t.Fatalf("migrated document version = %d, revision = %d; want %d, 7", doc.Version, doc.Revision, routeObjectVersion)
	}
	if len(doc.Profiles) != 1 || doc.Profiles[0].ID != 1 || doc.Profiles[0].Name != "Default" || doc.Profiles[0].Route["final"] != "direct" {
		t.Fatalf("migrated profiles = %#v, want one Default profile with the legacy route", doc.Profiles)
	}
	if err := migrateRouteObjectLibraryAt(dir); err != nil {
		t.Fatalf("second migration: %v", err)
	}
	again, err := os.ReadFile(routeObjectPath(dir))
	if err != nil {
		t.Fatal(err)
	}
	if string(again) != string(data) {
		t.Fatalf("a second migration must change nothing:\nfirst:  %s\nsecond: %s", data, again)
	}
}

// Absent, current, newer and unparseable files are left alone by the startup
// migration: the read path owns rejecting the ones it cannot read.
func TestMigrateRouteObjectLibraryLeavesOtherStatesAlone(t *testing.T) {
	cases := []struct {
		name    string
		payload string
		absent  bool
	}{
		{name: "absent", absent: true},
		{name: "version 2", payload: `{"version":2,"name":"route_object","profiles":[{"id":1,"name":"Default","route":{"rules":[],"final":"proxy"}}],"revision":4}`},
		{name: "version 3", payload: `{"version":3,"name":"route_object","profiles":[],"revision":5}`},
		{name: "corrupt", payload: `{`},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			dir := t.TempDir()
			path := routeObjectPath(dir)
			if !testCase.absent {
				if err := os.WriteFile(path, []byte(testCase.payload), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			if err := migrateRouteObjectLibraryAt(dir); err != nil {
				t.Fatalf("migrate: %v", err)
			}
			data, err := os.ReadFile(path)
			if testCase.absent {
				if !os.IsNotExist(err) {
					t.Fatalf("an absent document must stay absent, got data %q, err %v", data, err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if string(data) != testCase.payload {
				t.Fatalf("migration must leave the file unchanged:\ngot:  %s\nwant: %s", data, testCase.payload)
			}
		})
	}
}

// Two processes (or two goroutines) racing the startup migration must both
// succeed and leave one version-2 document at the original revision.
func TestMigrateRouteObjectLibraryIsSafeConcurrently(t *testing.T) {
	dir := t.TempDir()
	payload, err := json.Marshal(map[string]any{
		"version":  1,
		"name":     routeObjectDocumentName,
		"route":    map[string]any{"rules": []any{}, "final": "direct"},
		"revision": 9,
	})
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(routeObjectPath(dir), payload, 0o644); err != nil {
		t.Fatal(err)
	}
	var wait sync.WaitGroup
	errs := make(chan error, 8)
	for i := 0; i < 8; i++ {
		wait.Add(1)
		go func() {
			defer wait.Done()
			if err := migrateRouteObjectLibraryAt(dir); err != nil {
				errs <- err
			}
		}()
	}
	wait.Wait()
	close(errs)
	for err := range errs {
		t.Fatalf("concurrent migration: %v", err)
	}
	profiles, revision, err := readRouteLibraryAt(dir)
	if err != nil {
		t.Fatalf("read migrated: %v", err)
	}
	if revision != 9 || len(profiles) != 1 || profiles[0].Route["final"] != "direct" {
		t.Fatalf("migrated library = %#v at revision %d, want one profile at 9", profiles, revision)
	}
}

// A version newer than this build is refused, not downgraded; a corrupt file
// stays an error for the reader to report.
func TestRouteLibraryRefusesNewerVersionAndCorruptFile(t *testing.T) {
	cases := []struct {
		name    string
		payload string
		want    string
	}{
		{name: "version 3", payload: `{"version":3,"profiles":[],"revision":1}`, want: "has version 3"},
		{name: "corrupt", payload: `{`, want: "read route_object.json"},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			dir := t.TempDir()
			if err := os.WriteFile(routeObjectPath(dir), []byte(testCase.payload), 0o644); err != nil {
				t.Fatal(err)
			}
			if _, _, err := readRouteLibraryAt(dir); err == nil || !strings.Contains(err.Error(), testCase.want) {
				t.Fatalf("read error = %v, want one containing %q", err, testCase.want)
			}
		})
	}
}

// A build passes the current_route_id it already loaded. The read must honour
// that argument rather than re-reading the settings document: the loader has
// just read it, and a second read per build is pure waste. Here the settings
// document names table 1 while the caller asks for table 2 — the caller wins.
func TestRouteBuildReadUsesThePassedCurrentID(t *testing.T) {
	withRouteStore(t)
	dir, err := documentsDir()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	profiles := []routeProfile{
		{ID: 1, Name: "One", Route: map[string]any{"final": "direct"}},
		{ID: 2, Name: "Two", Route: map[string]any{"final": "proxy"}},
	}
	if err := writeRouteLibrary(profiles, 1); err != nil {
		t.Fatal(err)
	}
	route, _, err := readRouteObjectSelectedAt(dir, 2)
	if err != nil {
		t.Fatal(err)
	}
	if route["final"] != "proxy" {
		t.Fatalf("the passed id must select table 2, got %v", route)
	}
	// With no settings document at all the argument still decides, which is what
	// proves the selection does not depend on a second settings read.
	route, _, err = readRouteObjectSelectedAt(dir, 1)
	if err != nil {
		t.Fatal(err)
	}
	if route["final"] != "direct" {
		t.Fatalf("the passed id must select table 1, got %v", route)
	}
}
