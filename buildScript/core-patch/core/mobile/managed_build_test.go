package mobile

import (
	"encoding/json"
	"testing"
)

// managedBuildInputs is one usable single-node profile plus the settings a
// start build needs; the managed policy is layered on by each test.
func managedBuildInputs() *simpleConfigInputs {
	return &simpleConfigInputs{
		Settings: simpleConfigSettings{
			InboundAddress:   "127.0.0.1",
			InboundSocksPort: 2080,
			DirectDNS:        "223.5.5.5",
			DNSCacheCapacity: 65536,
			DNSQueryTimeout:  "5s",
		},
		Profiles: []simpleConfigProfile{
			{
				ID:   1,
				Type: "shadowsocks",
				Name: "single node",
				OutboundJSON: `{"type":"shadowsocks","tag":"n","server":"198.51.100.33","server_port":8388,"method":"aes-256-gcm","password":"pw"}`,
			},
		},
		Mode:         serviceModeVPN,
		OutboundMode: outboundModeRule,
		// Production always loads a route object (the bundled default when the
		// file is absent); the fixture mirrors that.
		RouteObject: map[string]any{"rules": []any{}, "final": tagProxy},
	}
}

// TestManagedBuildPassesKernelCheck is the managed pipeline's end-to-end proof:
// a real single-node build with the policy enabled must produce a config the
// pinned core accepts, and its dns/route must be the managed template's.
func TestManagedBuildPassesKernelCheck(t *testing.T) {
	inputs := managedBuildInputs()
	inputs.Managed = map[string]any{
		"enabled": true,
		"options": map[string]any{"blockQuic": true, "adblock": true},
	}
	core, err := buildSimpleCoreConfig(inputs, configBuildRequest{profileID: 1})
	if err != nil {
		t.Fatalf("managed build: %v", err)
	}
	var object map[string]any
	if err := json.Unmarshal([]byte(core), &object); err != nil {
		t.Fatalf("decode: %v", err)
	}
	route, _ := object["route"].(map[string]any)
	if route == nil {
		t.Fatal("no route section")
	}
	if _, present := route["rule_set"]; !present {
		t.Fatal("the managed route must carry its rule_set providers")
	}
	if object["dns"] == nil {
		t.Fatal("no dns section")
	}
	// The single node's outbound must survive the managed replacement.
	outbounds, _ := object["outbounds"].([]any)
	if len(outbounds) == 0 {
		t.Fatal("the managed build dropped every outbound")
	}
	if err := CheckConfig(core); err != nil {
		t.Fatalf("the pinned core rejected the managed config: %v", err)
	}
}

// TestManagedDisabledKeepsGeneratedSections proves the opt-out still works: an
// explicit false keeps the per-setting dns/route generators.
func TestManagedDisabledKeepsGeneratedSections(t *testing.T) {
	inputs := managedBuildInputs()
	inputs.Managed = map[string]any{"enabled": false}
	core, err := buildSimpleCoreConfig(inputs, configBuildRequest{profileID: 1})
	if err != nil {
		t.Fatalf("plain build: %v", err)
	}
	var object map[string]any
	if err := json.Unmarshal([]byte(core), &object); err != nil {
		t.Fatal(err)
	}
	route, _ := object["route"].(map[string]any)
	if sets, ok := route["rule_set"].([]any); ok {
		for _, item := range sets {
			set, _ := item.(map[string]any)
			if set != nil && set["tag"] == "telegramip" {
				t.Fatal("the managed template leaked into a disabled build")
			}
		}
	}
}

// TestManagedDefaultOnForFreshContainer is the default-surface proof: a container
// with no policy document at all gets the managed template, and the pinned core
// accepts that config.
func TestManagedDefaultOnForFreshContainer(t *testing.T) {
	inputs := managedBuildInputs()
	if inputs.Managed != nil {
		t.Fatal("the fixture must start with no policy document")
	}
	core, err := buildSimpleCoreConfig(inputs, configBuildRequest{profileID: 1})
	if err != nil {
		t.Fatalf("default build: %v", err)
	}
	var object map[string]any
	if err := json.Unmarshal([]byte(core), &object); err != nil {
		t.Fatal(err)
	}
	route, _ := object["route"].(map[string]any)
	sets, _ := route["rule_set"].([]any)
	found := false
	for _, item := range sets {
		if set, ok := item.(map[string]any); ok && set["tag"] == "telegramip" {
			found = true
		}
	}
	if !found {
		t.Fatal("a fresh container must get the managed template by default")
	}
	if err := CheckConfig(core); err != nil {
		t.Fatalf("the pinned core rejected the default managed config: %v", err)
	}
}

// TestManagedGlobalModeRoutesEverythingThroughProxy proves the mode switch is
// honoured on the managed template: the routing rules stop deciding and the
// final outbound carries every connection, while DNS hijack survives.
func TestManagedGlobalModeRoutesEverythingThroughProxy(t *testing.T) {
	inputs := managedBuildInputs()
	inputs.OutboundMode = outboundModeGlobal
	core, err := buildSimpleCoreConfig(inputs, configBuildRequest{profileID: 1})
	if err != nil {
		t.Fatalf("global build: %v", err)
	}
	var object map[string]any
	if err := json.Unmarshal([]byte(core), &object); err != nil {
		t.Fatal(err)
	}
	route, _ := object["route"].(map[string]any)
	if route["final"] != tagProxy {
		t.Fatalf("global final = %v, want proxy", route["final"])
	}
	rules, _ := route["rules"].([]any)
	hijack := false
	for _, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		switch nativeRuleAction(rule) {
		case "route", "bypass", "route-options":
			t.Fatalf("a routing rule survived global mode: %v", rule)
		case "hijack-dns":
			hijack = true
		}
	}
	if !hijack {
		t.Fatal("the DNS hijack must survive global mode")
	}
	if err := CheckConfig(core); err != nil {
		t.Fatalf("the pinned core rejected the global managed config: %v", err)
	}
}

// TestManagedDirectModeStaysOffTheTunnel checks direct mode: final direct, no
// routing rules, and no FakeIP answers that only the tunnel could route.
func TestManagedDirectModeStaysOffTheTunnel(t *testing.T) {
	inputs := managedBuildInputs()
	inputs.OutboundMode = outboundModeDirect
	core, err := buildSimpleCoreConfig(inputs, configBuildRequest{profileID: 1})
	if err != nil {
		t.Fatalf("direct build: %v", err)
	}
	var object map[string]any
	if err := json.Unmarshal([]byte(core), &object); err != nil {
		t.Fatal(err)
	}
	route, _ := object["route"].(map[string]any)
	if route["final"] != tagDirect {
		t.Fatalf("direct final = %v, want direct", route["final"])
	}
	dns, _ := object["dns"].(map[string]any)
	if dns["final"] != "dns_local" {
		t.Fatalf("direct dns final = %v, want dns_local", dns["final"])
	}
	if rules, ok := dns["rules"].([]any); ok {
		for _, item := range rules {
			if rule, ok := item.(map[string]any); ok && rule["server"] == "dns_fakeip" {
				t.Fatal("direct mode must not hand out FakeIP answers")
			}
		}
	}
	if err := CheckConfig(core); err != nil {
		t.Fatalf("the pinned core rejected the direct managed config: %v", err)
	}
}

// TestManagedDNSRulesNeedNoRouteRuleSets pins the device start failure this
// template hit: the kernel builds the DNS router before it initializes the route
// rule sets, so a DNS rule naming a route-only set fails the start with
// "rule-set not found". No DNS rule may reference a rule_set.
func TestManagedDNSRulesNeedNoRouteRuleSets(t *testing.T) {
	dns, _, err := managedTemplateSections(decodeManagedPolicy(nil))
	if err != nil {
		t.Fatal(err)
	}
	rules, _ := dns["rules"].([]any)
	if len(rules) == 0 {
		t.Fatal("the managed dns must keep its rules")
	}
	for index, item := range rules {
		rule, _ := item.(map[string]any)
		if rule == nil {
			continue
		}
		if _, present := rule["rule_set"]; present {
			t.Fatalf("dns rule[%d] names a rule_set; the DNS router cannot see route sets: %v", index, rule)
		}
	}
}

// TestManagedDNSStartsWithAMissingRouteSet is the device start failure this
// template hit: "initialize dns router: dns rule[N]: rule-set not found:
// microsoft-cn". The kernel builds DNS rules against the route rule sets, so a
// set that did not load (a failed download, a tag the release does not carry)
// takes the whole start down when a DNS rule names it. The managed DNS rules use
// domain conditions instead, so a missing route set can never block the start.
func TestManagedDNSStartsWithAMissingRouteSet(t *testing.T) {
	dns, route, err := managedTemplateSections(decodeManagedPolicy(nil))
	if err != nil {
		t.Fatal(err)
	}
	route["auto_detect_interface"] = false
	// Drop one provider and the route rule that names it: the tag is now
	// unresolvable, exactly as on the device.
	const missing = "microsoft-cn"
	sets, _ := route["rule_set"].([]any)
	keptSets := make([]any, 0, len(sets))
	for _, item := range sets {
		if set, ok := item.(map[string]any); ok && set["tag"] == missing {
			continue
		}
		keptSets = append(keptSets, item)
	}
	route["rule_set"] = keptSets
	rules, _ := route["rules"].([]any)
	keptRules := make([]any, 0, len(rules))
	for _, item := range rules {
		if rule, ok := item.(map[string]any); ok {
			if tags, ok := rule["rule_set"].([]any); ok && len(tags) == 1 && tags[0] == missing {
				continue
			}
		}
		keptRules = append(keptRules, item)
	}
	route["rules"] = keptRules
	core := map[string]any{
		"log":   map[string]any{"level": "error"},
		"dns":   dns,
		"route": route,
		"outbounds": []any{
			map[string]any{"type": "direct", "tag": tagDirect},
			map[string]any{"type": "socks", "tag": tagProxy, "server": "198.51.100.7", "server_port": 1080},
		},
	}
	encoded, err := MarshalCanonicalJSON(core)
	if err != nil {
		t.Fatal(err)
	}
	if err := CheckConfig(string(encoded)); err != nil {
		t.Fatalf("a missing route set must not block the managed start: %v", err)
	}
}
