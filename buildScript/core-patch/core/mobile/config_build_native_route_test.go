package mobile

import "testing"

// A rule's `name` is the editor's own label — the route page renders it in the
// list and deliberately keeps it when saving — but it is not a field of the
// kernel's rule structs. Forwarding it made the kernel refuse the whole route
// object with `route.rules[0].name: json: unknown field "name"`, so any rule the
// user named broke every build. The label stays in the stored document; it must
// never reach the kernel.
func TestNativeRuleDropsEditorName(t *testing.T) {
	builder := &configBuilder{inputs: &simpleConfigInputs{}}
	rule := map[string]any{
		"name":     "my rule",
		"action":   "route",
		"outbound": "proxy",
	}
	prepared, keep := builder.prepareNativeRule(rule, outboundModeRule)
	if !keep {
		t.Fatal("a named route rule must survive preparation")
	}
	if _, present := prepared["name"]; present {
		t.Fatalf("the editor's name reached the kernel: %#v", prepared)
	}
	if prepared["action"] != "route" || prepared["outbound"] != "proxy" {
		t.Fatalf("preparation changed the rule's own fields: %#v", prepared)
	}
	// The stored document keeps its label: preparation copies, it does not edit.
	if rule["name"] != "my rule" {
		t.Fatalf("preparation edited the stored rule: %#v", rule)
	}
}

// A nested logical rule's children go through the same preparation, so a named
// child must lose its name too.
func TestNativeRuleDropsNameInNestedLogicalRule(t *testing.T) {
	builder := &configBuilder{inputs: &simpleConfigInputs{}}
	rule := map[string]any{
		"action": "logical",
		"type":   "logical",
		"mode":   "and",
		"rules": []any{
			map[string]any{"name": "inner", "action": "route", "outbound": "proxy"},
		},
	}
	prepared, keep := builder.prepareNativeRule(rule, outboundModeRule)
	if !keep {
		t.Fatal("a logical rule with a named child must survive preparation")
	}
	nested, ok := prepared["rules"].([]any)
	if !ok || len(nested) != 1 {
		t.Fatalf("nested rules = %#v, want one child", prepared["rules"])
	}
	child, ok := nested[0].(map[string]any)
	if !ok {
		t.Fatalf("nested child = %#v, want an object", nested[0])
	}
	if _, present := child["name"]; present {
		t.Fatalf("a nested child's name reached the kernel: %#v", child)
	}
}
