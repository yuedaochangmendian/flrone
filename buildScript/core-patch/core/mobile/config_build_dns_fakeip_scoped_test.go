package mobile

import (
	"strconv"
	"testing"
)

// Regression coverage for the scoped FakeIP builder. The legacy mode must keep
// today's unconditional A/AAAA -> dns-fake rule; the scoped mode must let direct
// and proxy DNS routing rules win before FakeIP and fall through to dns_final_out.

func fakeipScopedTestRules(t *testing.T, scoped bool, finalOut string) []map[string]any {
	t.Helper()
	builder := &configBuilder{
		settings: loadSimpleConfigSettingsFromValues(map[string]string{
			"fakedns":               "true",
			"dns_fakeip_scoped":     strconv.FormatBool(scoped),
			"dns_final_out":         finalOut,
			"enable_dns_routing":    "true",
			"dns_predefined_enable": "false",
		}),
		ctx: configBuildContext{directDNSDisableIPv6: false},
		pre: configPrerequisites{
			directDNS:          configDomainSelectors{domains: []string{"direct.example"}},
			needDirectDNSRules: true,
			proxyDNS:           configDomainSelectors{domains: []string{"proxy.example"}},
			needProxyDNSRules:  true,
		},
	}
	dns, err := builder.buildDNSSection(false)
	if err != nil {
		t.Fatalf("buildDNSSection: %v", err)
	}
	raw, ok := dns["rules"].([]any)
	if !ok {
		t.Fatalf("dns rules have type %T", dns["rules"])
	}
	rules := make([]map[string]any, 0, len(raw))
	for _, item := range raw {
		rule, ok := item.(map[string]any)
		if !ok {
			t.Fatalf("DNS rule %T is not an object", item)
		}
		rules = append(rules, rule)
	}
	return rules
}

func fakeipScopedDomainIndex(rules []map[string]any, domain string) int {
	for index, rule := range rules {
		if values, ok := rule["domain"].([]any); ok && len(values) == 1 && values[0] == domain {
			return index
		}
	}
	return -1
}

func fakeipScopedIsGlobalRule(rule map[string]any) bool {
	if rule["action"] != "route" || rule["server"] != tagDNSFake {
		return false
	}
	if _, ok := rule["domain"]; ok {
		return false
	}
	if _, ok := rule["rule_set"]; ok {
		return false
	}
	queryTypes, _ := rule["query_type"].([]any)
	return len(queryTypes) == 2 && queryTypes[0] == "A" && queryTypes[1] == "AAAA"
}

func TestConfigBuildDNSFakeIPLegacyKeepsGlobalRule(t *testing.T) {
	rules := fakeipScopedTestRules(t, false, "direct")
	global := -1
	for index, rule := range rules {
		if fakeipScopedIsGlobalRule(rule) {
			global = index
			break
		}
	}
	if global < 0 {
		t.Fatalf("legacy mode lost the global A/AAAA FakeIP rule: %#v", rules)
	}
	direct := fakeipScopedDomainIndex(rules, "direct.example")
	if direct < 0 || global > direct {
		t.Fatalf("legacy global FakeIP rule must shadow direct DNS rule: global=%d direct=%d", global, direct)
	}
}

func TestConfigBuildDNSFakeIPScoped(t *testing.T) {
	for _, finalOut := range []string{"direct", "remote"} {
		t.Run(finalOut, func(t *testing.T) {
			rules := fakeipScopedTestRules(t, true, finalOut)
			for index, rule := range rules {
				if fakeipScopedIsGlobalRule(rule) {
					t.Fatalf("scoped mode must not emit a global A/AAAA FakeIP rule (index %d)", index)
				}
			}
			direct := fakeipScopedDomainIndex(rules, "direct.example")
			proxy := fakeipScopedDomainIndex(rules, "proxy.example")
			if direct < 0 || proxy < 0 {
				t.Fatalf("missing direct/proxy DNS rules: direct=%d proxy=%d rules=%#v", direct, proxy, rules)
			}
			if rules[direct]["server"] != tagDNSDirect {
				t.Fatalf("direct site must resolve through direct DNS: %#v", rules[direct])
			}
			if rules[proxy]["server"] != tagDNSFake {
				t.Fatalf("proxy site must resolve through FakeIP: %#v", rules[proxy])
			}
			if direct > proxy {
				t.Fatalf("direct DNS rule must precede FakeIP: direct=%d proxy=%d", direct, proxy)
			}
			final := -1
			for index, rule := range rules {
				if _, ok := rule["domain"]; ok {
					continue
				}
				if _, ok := rule["rule_set"]; ok {
					continue
				}
				if _, ok := rule["query_type"]; ok {
					continue
				}
				if rule["action"] == "route" {
					final = index
					break
				}
			}
			if final < 0 || final < proxy {
				t.Fatalf("final DNS rule must follow FakeIP: final=%d proxy=%d rules=%#v", final, proxy, rules)
			}
			wantFinal := tagDNSRemote
			if finalOut == "direct" {
				wantFinal = tagDNSDirect
			}
			if rules[final]["server"] != wantFinal {
				t.Fatalf("dns_final_out=%s: final server = %v, want %v", finalOut, rules[final]["server"], wantFinal)
			}
		})
	}
}

func fakeipScopedServer(t *testing.T, vpnMode, vpnIPv6, fakeIPDisableIPv6 bool) map[string]any {
	t.Helper()
	builder := &configBuilder{
		settings: loadSimpleConfigSettingsFromValues(map[string]string{
			"fakedns":               "true",
			"fakeip_disable_ipv6":   strconv.FormatBool(fakeIPDisableIPv6),
			"vpn_ipv6":              strconv.FormatBool(vpnIPv6),
			"dns_predefined_enable": "false",
		}),
		vpnMode: vpnMode,
	}
	dns, err := builder.buildDNSSection(false)
	if err != nil {
		t.Fatalf("buildDNSSection: %v", err)
	}
	servers, ok := dns["servers"].([]any)
	if !ok {
		t.Fatalf("dns servers have type %T", dns["servers"])
	}
	for _, item := range servers {
		server, ok := item.(map[string]any)
		if ok && server["tag"] == tagDNSFake {
			return server
		}
	}
	t.Fatalf("FakeIP server missing: %#v", servers)
	return nil
}

// Defect #3: a VPN with IPv6 disabled must not advertise the FakeIP IPv6 range,
// while proxy mode (and a VPN with IPv6 on) keeps it unless explicitly disabled.
func TestConfigBuildDNSFakeIPIPv6Range(t *testing.T) {
	cases := []struct {
		name              string
		vpnMode           bool
		vpnIPv6           bool
		fakeIPDisableIPv6 bool
		wantRange         bool
	}{
		{"vpn-ipv6-off-suppresses", true, false, false, false},
		{"vpn-ipv6-on-keeps", true, true, false, true},
		{"proxy-mode-keeps", false, false, false, true},
		{"explicit-disable-suppresses", true, true, true, false},
	}
	for _, testCase := range cases {
		t.Run(testCase.name, func(t *testing.T) {
			server := fakeipScopedServer(t, testCase.vpnMode, testCase.vpnIPv6, testCase.fakeIPDisableIPv6)
			_, hasRange := server["inet6_range"]
			if hasRange != testCase.wantRange {
				t.Fatalf("inet6_range present = %v, want %v: %#v", hasRange, testCase.wantRange, server)
			}
		})
	}
}
