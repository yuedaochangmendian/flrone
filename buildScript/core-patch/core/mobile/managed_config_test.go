package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestManagedPolicyDecodeDefaultsOff(t *testing.T) {
	policy := decodeManagedPolicy(nil)
	if policy.Enabled {
		t.Fatal("a missing document must leave the managed pipeline off")
	}
	policy = decodeManagedPolicy(map[string]any{"options": map[string]any{"ai": true}})
	if policy.Enabled {
		t.Fatal("options alone must not enable the pipeline")
	}
}

func TestManagedTemplateSectionsDefault(t *testing.T) {
	dns, route, err := managedTemplateSections(managedPolicy{Enabled: true})
	if err != nil {
		t.Fatalf("default template: %v", err)
	}
	if dns["final"] != "dns_direct" {
		t.Fatalf("dns final = %v", dns["final"])
	}
	if route["final"] != tagProxy {
		t.Fatalf("route final = %v", route["final"])
	}
	sets, _ := route["rule_set"].([]any)
	if len(sets) != len(managedRuleSetTags) {
		t.Fatalf("rule sets = %d, want %d", len(sets), len(managedRuleSetTags))
	}
}

func TestManagedTemplatePrependsPolicyRules(t *testing.T) {
	extra := map[string]any{"domain_suffix": []any{"example.test"}, "outbound": tagDirect}
	dns, route, err := managedTemplateSections(managedPolicy{Enabled: true, Rules: []any{extra}})
	if err != nil || dns == nil {
		t.Fatalf("template: %v", err)
	}
	rules, _ := route["rules"].([]any)
	if len(rules) == 0 {
		t.Fatal("no rules")
	}
	first, _ := rules[0].(map[string]any)
	if first["outbound"] != tagDirect {
		t.Fatalf("first rule = %v, want the policy rule", first)
	}
}

func TestManagedTemplateRejectsPartialTemplate(t *testing.T) {
	_, _, err := managedTemplateSections(managedPolicy{
		Enabled:  true,
		Template: map[string]any{"dns": map[string]any{}},
	})
	if err == nil {
		t.Fatal("a template without route must be refused")
	}
}

func TestReadManagedConfigAtMissingIsOff(t *testing.T) {
	dir := t.TempDir()
	raw, revision, err := readManagedConfigAt(dir)
	if err != nil || raw != nil || revision != 0 {
		t.Fatalf("missing doc = %v %d %v", raw, revision, err)
	}
}

func TestReadManagedConfigAtRoundTrip(t *testing.T) {
	dir := t.TempDir()
	doc := map[string]any{
		"version": 1, "name": managedConfigDocumentName, "revision": 3,
		"managed": map[string]any{"enabled": true, "regions": []any{"hk", "jp"}},
	}
	data, _ := json.Marshal(doc)
	if err := os.WriteFile(filepath.Join(dir, managedConfigDocumentName+".json"), data, 0o644); err != nil {
		t.Fatal(err)
	}
	raw, revision, err := readManagedConfigAt(dir)
	if err != nil {
		t.Fatal(err)
	}
	if revision != 3 {
		t.Fatalf("revision = %d", revision)
	}
	policy := decodeManagedPolicy(raw)
	if !policy.Enabled || len(policy.Regions) != 2 {
		t.Fatalf("policy = %+v", policy)
	}
}

func TestManagedBuildReplacesDNSAndRoute(t *testing.T) {
	inputs := &simpleConfigInputs{Managed: map[string]any{"enabled": true}}
	policy := decodeManagedPolicy(inputs.Managed)
	if !policy.Enabled {
		t.Fatal("managed must be enabled")
	}
	dns, route, err := managedTemplateSections(policy)
	if err != nil {
		t.Fatal(err)
	}
	encoded, err := MarshalCanonicalJSON(map[string]any{"dns": dns, "route": route})
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(encoded), "dns_fakeip") {
		t.Fatal("managed dns must carry the fakeip server")
	}
}

func TestManagedOptionsBlockQuicAndAdblock(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		Options: map[string]bool{"blockQuic": true, "adblock": true},
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, _ := route["rules"].([]any)
	var quic, ads bool
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil || rule["action"] != "reject" {
			continue
		}
		if rule["network"] == "udp" {
			quic = true
		}
		if sets, ok := rule["rule_set"].([]any); ok && len(sets) == 1 && sets[0] == "ads" {
			ads = true
		}
	}
	if !quic || !ads {
		t.Fatalf("quic=%v ads=%v, both rejects must be present", quic, ads)
	}
	// The DNS hijack must stay ahead of every policy reject.
	first, _ := rules[0].(map[string]any)
	if first["action"] != "hijack-dns" {
		t.Fatalf("first rule = %v, want the DNS hijack", first)
	}
}

func TestManagedOptionsIPv6Prefer(t *testing.T) {
	dns, _, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		Options: map[string]bool{"ipv6Prefer": true},
	})
	if err != nil {
		t.Fatal(err)
	}
	if dns["strategy"] != "prefer_ipv6" {
		t.Fatalf("strategy = %v", dns["strategy"])
	}
}

func TestManagedOptionsAbsentLeaveTemplateAlone(t *testing.T) {
	dns, route, err := managedTemplateSections(managedPolicy{Enabled: true})
	if err != nil {
		t.Fatal(err)
	}
	if dns["strategy"] != "prefer_ipv4" {
		t.Fatalf("strategy = %v", dns["strategy"])
	}
	rules, _ := route["rules"].([]any)
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule != nil && rule["network"] == "udp" {
			t.Fatal("an off blockQuic switch must not add a reject")
		}
	}
}

func TestManagedRemovedDropsRulesForHiddenGroups(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		Removed: []string{tagDirect},
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, _ := route["rules"].([]any)
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule != nil && rule["outbound"] == tagDirect {
			t.Fatal("a removed group must lose its rules")
		}
	}
	if len(rules) == 0 {
		t.Fatal("the proxy rules must survive")
	}
}
