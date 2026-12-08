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
