package mobile

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

// t6/t12: a route rule whose outbound names an auto-selector used to fail the
// whole config build ("profile 1 has type \"autoselector\", which the Go config
// builder does not support"). A selector is not a fixed server, so the rule is
// dropped and named in the kernel log instead; the rest of the table still routes.

// configBuildSelectorRuleRules builds the global table as the wire carries it:
// the *_json columns are JSON strings, so the rows are marshalled rather than
// hand-escaped.
func configBuildSelectorRuleRules(t *testing.T) string {
	t.Helper()
	rows := []map[string]any{
		{"id": 1, "rule_order": 0, "name": "CN direct", "type": 0, "action": "route", "outbound_id": -2, "domain_suffix_json": `["cn.example"]`},
		{"id": 2, "rule_order": 1, "name": "Selector target", "type": 0, "action": "route", "outbound_id": 1, "domain_json": `["selector.example"]`},
		{"id": 3, "rule_order": 2, "name": "Foreign proxy", "type": 0, "action": "route", "outbound_id": -1, "domain_suffix_json": `["foreign.example"]`},
	}
	encoded, err := json.Marshal(rows)
	if err != nil {
		t.Fatalf("marshal rule rows: %v", err)
	}
	return string(encoded)
}

func TestConfigBuildDropsSelectorTargetRouteRule(t *testing.T) {
	writeConfigBuildFixture(t, configBuildSelectorProfiles, baseSettingsJSON(t, "2", nil), configBuildSelectorRuleRules(t))

	data, code := configBuildActionWire(t, `{}`)
	if code != actionCodeSuccess {
		t.Fatalf("a selector-target rule must not fail the build, action code = %d", code)
	}
	coreConfig, _, involved := configBuildReplyDecode(t, data)
	if strings.Contains(coreConfig, "selector.example") {
		t.Fatalf("the selector-target rule survived the build: %s", coreConfig)
	}
	for _, id := range involved {
		if id == 1 {
			t.Fatalf("the dropped rule's selector profile was read: involvedProfileIds = %v", involved)
		}
	}

	var config map[string]any
	if err := json.Unmarshal([]byte(coreConfig), &config); err != nil {
		t.Fatalf("decode core config: %v", err)
	}
	route, _ := config["route"].(map[string]any)
	if route == nil {
		t.Fatalf("core config has no route object: %s", coreConfig)
	}
	if route["final"] != tagProxy {
		t.Fatalf("route final = %#v, want %q", route["final"], tagProxy)
	}
	rules, _ := route["rules"].([]any)
	outbounds := make([]any, 0, len(rules))
	for _, item := range rules {
		rule, ok := item.(map[string]any)
		if !ok || rule["action"] != "route" {
			continue
		}
		outbounds = append(outbounds, rule["outbound"])
	}
	if len(outbounds) != 2 || outbounds[0] != tagDirect || outbounds[1] != tagProxy {
		t.Fatalf("surviving route rules = %v, want [direct proxy]", outbounds)
	}
}

// The dropped rule is named for the action's warning line; the build keeps it so
// the drop is observable instead of a silent policy change.
func TestConfigBuildRecordsDroppedSelectorRule(t *testing.T) {
	writeConfigBuildFixture(t, configBuildSelectorProfiles, baseSettingsJSON(t, "2", nil), configBuildSelectorRuleRules(t))
	inputs, err := loadSimpleConfigInputsAt(time.Now())
	if err != nil {
		t.Fatalf("load inputs: %v", err)
	}
	outcome, err := buildCoreConfig(inputs, configBuildRequestFromSelection(inputs), nil)
	if err != nil {
		t.Fatalf("build: %v", err)
	}
	if len(outcome.droppedRouteRules) != 1 {
		t.Fatalf("droppedRouteRules = %v, want one entry", outcome.droppedRouteRules)
	}
	if dropped := outcome.droppedRouteRules[0]; !strings.Contains(dropped, `"#2"`) ||
		!strings.Contains(dropped, `outbound "route-1"`) ||
		!strings.Contains(dropped, "auto-selector") {
		t.Fatalf("dropped rule name = %q", dropped)
	}
}

func TestConfigDropSelectorRouteRules(t *testing.T) {
	profiles := []simpleConfigProfile{{ID: 1, Type: "autoselector", Name: "Selector"}}
	rows := []simpleConfigRouteRule{
		{Name: "selector route", Action: "route", OutboundID: 1},
		{Name: "selector bypass", Action: "bypass", OutboundID: 1},
		{Name: "selector reject", Action: "reject", OutboundID: 1},
		{Name: "fixed direct", Action: "route", OutboundID: outboundIDDirect},
		{Name: "missing profile", Action: "route", OutboundID: 9},
	}
	kept, dropped := configDropSelectorRouteRules(rows, profiles)
	if len(dropped) != 2 {
		t.Fatalf("dropped = %v, want the route and bypass rows", dropped)
	}
	for _, want := range []string{`"selector route" (outbound profile 1)`, `"selector bypass" (outbound profile 1)`} {
		found := false
		for _, entry := range dropped {
			if entry == want {
				found = true
			}
		}
		if !found {
			t.Fatalf("dropped = %v, want %q", dropped, want)
		}
	}
	if len(kept) != 3 {
		t.Fatalf("kept = %v, want the reject and two fixed-target rows", kept)
	}
}
