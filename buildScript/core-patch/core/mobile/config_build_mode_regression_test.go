package mobile

import (
	"reflect"
	"strconv"
	"strings"
	"testing"
)

// Route-section regression coverage for outbound/service mode combinations.

func configModeTestRows(t *testing.T) []simpleConfigRouteRule {
	t.Helper()
	// The fixture seam still feeds the retired row shape; these three rows are
	// the policy the Global/Direct rewrite must preserve (DNS hijack, the QUIC
	// reject and a China direct rule).
	rows := []row{
		{"action": "hijack-dns", "protocol": "dns", "outbound_id": int64(outboundIDDirect)},
		{"action": "reject", "network": "udp", "port_json": `["443"]`, "reject_method": "drop"},
		{"action": "route", "outbound_id": int64(outboundIDDirect), "rule_set_json": `["geosite-cn"]`},
	}
	out := make([]simpleConfigRouteRule, 0, len(rows))
	for _, ruleRow := range rows {
		out = append(out, simpleConfigRouteRuleFromRow(ruleRow))
	}
	return out
}

func configModeTestRouteBuilder(mode serviceMode, vpnMode, disableMixed bool) *configBuilder {
	return &configBuilder{
		inputs:  &simpleConfigInputs{Mode: mode},
		vpnMode: vpnMode,
		settings: loadSimpleConfigSettingsFromValues(map[string]string{
			"domain_strategy":       "prefer_ipv4",
			"disable_mixed_inbound": strconv.FormatBool(disableMixed),
		}),
		pre: configPrerequisites{
			outboundMap: map[int64]string{
				outboundIDProxy: tagProxy, outboundIDDirect: tagDirect, outboundIDWarpBypass: tagProxy,
			},
			ruleSetTags: map[string]bool{},
		},
		echResolvers: map[string]string{},
	}
}

func configModeTestRouteRules(t *testing.T, builder *configBuilder, profile configRouteProfile) []any {
	t.Helper()
	route, err := builder.buildRouteSection(profile)
	if err != nil {
		t.Fatalf("buildRouteSection: %v", err)
	}
	rules, ok := route["rules"].([]any)
	if !ok {
		t.Fatalf("route rules have type %T", route["rules"])
	}
	return rules
}

func configModeTestQUICRejectKept(profile configRouteProfile) bool {
	for _, rule := range profile.rules {
		if configEffectiveAction(rule) != "reject" {
			continue
		}
		if strings.TrimSpace(strings.ToLower(rule.Network)) != "udp" {
			continue
		}
		for _, port := range rule.Port {
			if strings.TrimSpace(port) == "443" {
				return true
			}
		}
	}
	return false
}

// Global and Direct rewrite the rule table to one outbound; the Block QUIC
// reject is a policy drop and must survive in both.
func TestGlobalAndDirectKeepQUICReject(t *testing.T) {
	rows := configModeTestRows(t)
	for _, test := range []struct {
		mode  outboundMode
		final int64
	}{
		{outboundModeRule, outboundIDProxy},
		{outboundModeGlobal, outboundIDProxy},
		{outboundModeDirect, outboundIDDirect},
	} {
		t.Run(string(test.mode), func(t *testing.T) {
			profile := configBuildRouteProfile(rows, test.mode)
			if profile.defaultOutboundID != test.final {
				t.Fatalf("final outbound = %d, want %d", profile.defaultOutboundID, test.final)
			}
			if !configModeTestQUICRejectKept(profile) {
				t.Fatalf("%s dropped the Block QUIC udp/443 reject: %#v", test.mode, profile.rules)
			}
		})
	}
}

// The resolve rule may only name inbounds the builder actually emitted.
func TestResolveRuleInboundFollowsServiceMode(t *testing.T) {
	for _, test := range []struct {
		name         string
		mode         serviceMode
		vpnMode      bool
		disableMixed bool
		want         []any
	}{
		{"vpn", serviceModeVPN, true, false, []any{tagMixedIn, tagTunIn}},
		{"proxy", serviceModeProxy, false, false, []any{tagMixedIn}},
		{"vpn with mixed disabled", serviceModeVPN, true, true, []any{tagTunIn}},
		{"no app inbound", serviceModeVPN, false, true, nil},
	} {
		t.Run(test.name, func(t *testing.T) {
			builder := configModeTestRouteBuilder(test.mode, test.vpnMode, test.disableMixed)
			rules := configModeTestRouteRules(t, builder, configRouteProfile{name: "Default", defaultOutboundID: outboundIDProxy})
			var resolve map[string]any
			for _, item := range rules {
				if rule, ok := item.(map[string]any); ok && rule["action"] == "resolve" {
					resolve = rule
					break
				}
			}
			if resolve == nil {
				t.Fatalf("route section has no resolve rule: %#v", rules)
			}
			got, present := resolve["inbound"]
			if test.want == nil {
				if present {
					t.Fatalf("resolve rule kept inbound %v with no app inbound", got)
				}
				return
			}
			if !reflect.DeepEqual(got, test.want) {
				t.Fatalf("resolve inbound = %v, want %v", got, test.want)
			}
		})
	}
}

// The bundled table seeds a DNS hijack row in addition to the implicit Route
// DNS rule and the route section copy; only the copy and the profile rule may
// be emitted.
func TestSeededHijackDNSIsDeduplicated(t *testing.T) {
	rows := configModeTestRows(t)
	profile := configBuildRouteProfile(rows, outboundModeRule)
	count := 0
	for _, rule := range profile.rules {
		if configEffectiveAction(rule) == "hijack-dns" {
			count++
		}
	}
	if count != 1 {
		t.Fatalf("route profile carries %d identical DNS hijack rules, want 1: %#v", count, profile.rules)
	}
	builder := configModeTestRouteBuilder(serviceModeVPN, true, false)
	rules := configModeTestRouteRules(t, builder, profile)
	count = 0
	for _, item := range rules {
		if rule, ok := item.(map[string]any); ok && rule["action"] == "hijack-dns" {
			count++
		}
	}
	if count != 2 {
		t.Fatalf("route section carries %d DNS hijack rules, want 2 (profile + copy)", count)
	}
}
