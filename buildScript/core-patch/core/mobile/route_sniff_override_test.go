package mobile

import "testing"

// The rule editor stores the sniff override as a row flag. The kernel has no
// such field: it spells the behaviour as the bare `sniff-override-destination`
// action, which takes no options. Forwarding the flag made the kernel refuse the
// whole route object, so a rule saved with the toggle on could not start.
func TestNativeSniffOverrideBecomesTheKernelAction(t *testing.T) {
	builder := &configBuilder{settings: loadSimpleConfigSettings(nil)}
	prepared, keep := builder.prepareNativeRule(map[string]any{
		"action":              "sniff",
		"sniffer":             []any{"tls"},
		"timeout":             "300ms",
		"sniff_override_dest": true,
	}, outboundModeRule)
	if !keep {
		t.Fatal("the rule must survive")
	}
	if prepared["action"] != "sniff-override-destination" {
		t.Fatalf("action = %v", prepared["action"])
	}
	for _, key := range []string{"sniff_override_dest", "sniffer", "timeout"} {
		if _, present := prepared[key]; present {
			t.Fatalf("%s must not ride along on the bare action: %#v", key, prepared)
		}
	}
	if err := normalizeRouteObject(map[string]any{
		"rules": []any{prepared},
		"final": "proxy",
	}); err != nil {
		t.Fatalf("the pinned kernel must accept it: %v", err)
	}
	// Without the flag the sniff rule keeps its own options untouched.
	plain, _ := builder.prepareNativeRule(map[string]any{
		"action":  "sniff",
		"sniffer": []any{"tls"},
	}, outboundModeRule)
	if plain["action"] != "sniff" || plain["sniffer"] == nil {
		t.Fatalf("a plain sniff rule changed: %#v", plain)
	}
}
