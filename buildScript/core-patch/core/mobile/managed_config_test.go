package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestManagedPolicyDecodeDefaultsOn(t *testing.T) {
	// The managed template is the default surface: no document, or a document
	// that only carries switches, still runs the managed pipeline.
	if !decodeManagedPolicy(nil).Enabled {
		t.Fatal("a missing document must default the managed pipeline on")
	}
	if !decodeManagedPolicy(map[string]any{"options": map[string]any{"ai": true}}).Enabled {
		t.Fatal("a switches-only document must stay on")
	}
	// Only an explicit false opts back into the per-setting generators.
	if decodeManagedPolicy(map[string]any{"enabled": false}).Enabled {
		t.Fatal("an explicit false must turn the pipeline off")
	}
}

func TestManagedTemplateSectionsDefault(t *testing.T) {
	dns, route, err := managedTemplateSections(managedPolicy{Enabled: true})
	if err != nil {
		t.Fatalf("default template: %v", err)
	}
	// Upstream sends an unknown name to the proxy resolver: a domestic answer
	// for a foreign name is the leak the template exists to avoid.
	if dns["final"] != "dns_proxy" {
		t.Fatalf("dns final = %v, want dns_proxy", dns["final"])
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
	// Upstream leads with sniff, then the DNS hijack; every policy reject must
	// come after the hijack so DNS traffic is never rejected.
	first, _ := rules[0].(map[string]any)
	if first["action"] != "sniff" {
		t.Fatalf("first rule = %v, want sniff", first)
	}
	hijackAt, firstRejectAt := -1, -1
	for index, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		switch rule["action"] {
		case "hijack-dns":
			if hijackAt < 0 {
				hijackAt = index
			}
		case "reject":
			if firstRejectAt < 0 {
				firstRejectAt = index
			}
		}
	}
	if hijackAt < 0 || firstRejectAt < 0 || hijackAt > firstRejectAt {
		t.Fatalf("hijack=%d firstReject=%d, the hijack must precede every reject", hijackAt, firstRejectAt)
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

func TestManagedRegionsPruneRuleSets(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		Regions: []string{"ai", "games"},
	})
	if err != nil {
		t.Fatal(err)
	}
	sets, _ := route["rule_set"].([]any)
	seen := map[string]bool{}
	for _, item := range sets {
		set, _ := item.(map[string]any)
		if tag, ok := set["tag"].(string); ok {
			seen[tag] = true
		}
	}
	for _, tag := range []string{"ai", "games", "private", "cn", "cnip", "ads"} {
		if !seen[tag] {
			t.Fatalf("region selection dropped the required set %q", tag)
		}
	}
	if seen["telegramip"] {
		t.Fatal("an unselected region set must be pruned")
	}
	// A rule naming only a pruned set must go with it.
	rules, _ := route["rules"].([]any)
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		if sets, ok := rule["rule_set"].([]any); ok && len(sets) == 1 && sets[0] == "telegramip" {
			t.Fatal("a rule for a pruned set survived")
		}
	}
}

func TestManagedOrderRanksRulesAndKeepsHijackFirst(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		Order:   []string{"ai", "cn"},
	})
	if err != nil {
		t.Fatal(err)
	}
	rules, _ := route["rules"].([]any)
	first, _ := rules[0].(map[string]any)
	if first["action"] != "hijack-dns" {
		t.Fatalf("first = %v, the DNS hijack must stay first", first)
	}
	var aiIndex, cnIndex = -1, -1
	for index, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		sets, _ := rule["rule_set"].([]any)
		if len(sets) == 0 {
			continue
		}
		if sets[0] == "ai" && aiIndex < 0 {
			aiIndex = index
		}
		if sets[0] == "cn" && cnIndex < 0 {
			cnIndex = index
		}
	}
	if aiIndex < 0 || cnIndex < 0 || aiIndex >= cnIndex {
		t.Fatalf("ai=%d cn=%d, the policy order must rank ai ahead of cn", aiIndex, cnIndex)
	}
}

func TestManagedRegionGroupsBucketSelectorMembers(t *testing.T) {
	profiles := []simpleConfigProfile{
		{ID: 1, Name: "HK 01"},
		{ID: 2, Name: "Hong Kong 02"},
		{ID: 3, Name: "Japan Tokyo"},
		{ID: 4, Name: "Unlabelled"},
	}
	members := []configSelectorBuiltMember{
		{index: 0, id: 1}, {index: 1, id: 2}, {index: 2, id: 3}, {index: 3, id: 4},
	}
	policy := managedPolicy{Enabled: true, Options: map[string]bool{"regionGroups": true}}
	base := []any{map[string]any{"type": "direct", "tag": tagDirect}}
	got := managedRegionGroups(policy, base, members, profiles)
	if len(got) != 3 {
		t.Fatalf("outbounds = %d, want the base plus hk and jp", len(got))
	}
	byTag := map[string][]any{}
	for _, item := range got[1:] {
		group, _ := item.(map[string]any)
		if group["type"] != "urltest" {
			t.Fatalf("group type = %v, want urltest", group["type"])
		}
		tag, _ := group["tag"].(string)
		list, _ := group["outbounds"].([]any)
		byTag[tag] = list
	}
	if len(byTag["region-hk"]) != 2 {
		t.Fatalf("hk members = %v, want both HK nodes", byTag["region-hk"])
	}
	if len(byTag["region-jp"]) != 1 {
		t.Fatalf("jp members = %v", byTag["region-jp"])
	}
	if _, present := byTag["region-us"]; present {
		t.Fatal("a region with no member must not get a group")
	}
}

func TestManagedRegionGroupsOffLeavesOutboundsAlone(t *testing.T) {
	base := []any{map[string]any{"type": "direct", "tag": tagDirect}}
	members := []configSelectorBuiltMember{{index: 0, id: 1}}
	profiles := []simpleConfigProfile{{ID: 1, Name: "HK 01"}}
	got := managedRegionGroups(managedPolicy{Enabled: true}, base, members, profiles)
	if len(got) != 1 {
		t.Fatalf("an off switch added %d outbounds", len(got)-1)
	}
	// No selector members means nothing to group, even with the switch on.
	got = managedRegionGroups(
		managedPolicy{Enabled: true, Options: map[string]bool{"regionGroups": true}},
		base, nil, profiles,
	)
	if len(got) != 1 {
		t.Fatalf("a build without a selector added %d outbounds", len(got)-1)
	}
}

func TestManagedRouteListMarksEditableRules(t *testing.T) {
	rows := managedRouteList(map[string]any{})
	if len(rows) == 0 {
		t.Fatal("the editor needs a routing table to render")
	}
	var sawSet, sawAction bool
	for _, item := range rows {
		row, _ := item.(map[string]any)
		if row["key"] == "" || row["key"] == nil {
			t.Fatalf("a row has no key: %v", row)
		}
		if row["editable"] == true {
			sawSet = true
			if row["outbound"] == "" || row["outbound"] == nil {
				t.Fatalf("an editable row must carry its outbound: %v", row)
			}
		} else {
			sawAction = true
		}
	}
	if !sawSet || !sawAction {
		t.Fatalf("editable=%v actionOnly=%v, the table has both kinds", sawSet, sawAction)
	}
}

func TestManagedRouteOutboundOverrideAppliesAndCanReject(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		RouteOutbounds: map[string]string{
			"ai":  tagDirect,
			"cn":  "reject",
			"nosuchkey": tagProxy,
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	var aiOutbound, cnAction string
	for _, item := range route["rules"].([]any) {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		switch managedRouteKey(rule) {
		case "ai":
			aiOutbound, _ = rule["outbound"].(string)
		case "cn":
			cnAction, _ = rule["action"].(string)
			if _, still := rule["outbound"]; still {
				t.Fatal("a rejected rule must not keep an outbound")
			}
		}
	}
	if aiOutbound != tagDirect {
		t.Fatalf("ai outbound = %q, want the saved direct choice", aiOutbound)
	}
	if cnAction != "reject" {
		t.Fatalf("cn action = %q, want reject", cnAction)
	}
}

// The pipeline's own steps must never be retargeted by a saved choice.
func TestManagedRouteOutboundCannotRetargetPipelineSteps(t *testing.T) {
	_, route, err := managedTemplateSections(managedPolicy{
		Enabled: true,
		RouteOutbounds: map[string]string{
			"action:sniff":       tagDirect,
			"action:hijack-dns":  tagDirect,
			"action:resolve":     tagDirect,
		},
	})
	if err != nil {
		t.Fatal(err)
	}
	for _, item := range route["rules"].([]any) {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		switch rule["action"] {
		case "sniff", "hijack-dns", "resolve":
			if _, present := rule["outbound"]; present {
				t.Fatalf("a pipeline step was retargeted: %v", rule)
			}
		}
	}
}
