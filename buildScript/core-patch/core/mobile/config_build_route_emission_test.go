package mobile

import (
	"reflect"
	"testing"
)

// Regression coverage for the route fields the pinned kernel actually supports but the
// builder used to drop: the sniff action's sniffer list and the route actions'
// tls_spoof/tls_spoof_method (option.RuleAction.Sniffer / TLSSpoof / TLSSpoofMethod).

func newRouteEmissionBuilder() *configBuilder {
	return &configBuilder{
		settings: loadSimpleConfigSettingsFromValues(map[string]string{
			"adblock_enable": "false",
		}),
		pre: configPrerequisites{
			outboundMap: map[int64]string{outboundIDProxy: tagProxy, outboundIDDirect: tagDirect},
		},
	}
}

func TestRouteRuleEmitsSnifferListForSniffAction(t *testing.T) {
	builder := newRouteEmissionBuilder()
	profile := configRouteProfile{name: "sniff", rules: []simpleConfigRouteRule{
		{Name: "sniff", Type: configRuleTypeCustom, Action: "sniff", Sniffers: []string{"tls", "http"}},
	}}

	rules, err := builder.getRouteRules(profile)
	if err != nil {
		t.Fatalf("getRouteRules: %v", err)
	}
	if len(rules) != 1 {
		t.Fatalf("rules = %#v, want one sniff rule", rules)
	}
	rule, _ := rules[0].(map[string]any)
	if got, want := rule["sniffer"], []any{"tls", "http"}; !reflect.DeepEqual(got, want) {
		t.Fatalf("sniffer = %#v, want %#v (rule %#v)", got, want, rule)
	}
}

func TestRouteRuleEmitsTLSSpoofInsteadOfStrippingIt(t *testing.T) {
	builder := newRouteEmissionBuilder()
	profile := configRouteProfile{name: "spoof", rules: []simpleConfigRouteRule{
		{Name: "spoof", Type: configRuleTypeCustom, Action: "route-options",
			DomainSuffix: []string{"spoof.example"}, TLSSpoof: "tls", TLSSpoofMethod: "wrong-sequence"},
	}}

	rules, err := builder.getRouteRules(profile)
	if err != nil {
		t.Fatalf("getRouteRules: %v", err)
	}
	// A route-options rule whose only option was tls_spoof used to be dropped together
	// with the spoof; it must survive now that the kernel carries the field.
	if len(rules) != 1 {
		t.Fatalf("tls_spoof-only route-options rule must survive, rules = %#v", rules)
	}
	rule, _ := rules[0].(map[string]any)
	if rule["tls_spoof"] != "tls" || rule["tls_spoof_method"] != "wrong-sequence" {
		t.Fatalf("tls_spoof not emitted: %#v", rule)
	}
}

func TestSniffOverrideDestinationStillEmitted(t *testing.T) {
	builder := newRouteEmissionBuilder()
	profile := configRouteProfile{name: "sniff", rules: []simpleConfigRouteRule{
		{Name: "sniff", Type: configRuleTypeCustom, Action: "sniff", Sniffers: []string{"dns"}, SniffOverrideDest: true},
	}}

	rules, err := builder.getRouteRules(profile)
	if err != nil {
		t.Fatalf("getRouteRules: %v", err)
	}
	rule, _ := rules[0].(map[string]any)
	if rule["override_destination"] != true {
		t.Fatalf("override_destination missing for sniff rule: %#v", rule)
	}
}
