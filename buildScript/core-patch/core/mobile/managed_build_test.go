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
