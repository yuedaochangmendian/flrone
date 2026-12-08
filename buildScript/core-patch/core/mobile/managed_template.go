// The bundled managed template: DustinWin's sing-box dns/route pair.
//
// Source of truth: the upstream ruleset tutorials
//   dns:   _posts/2024-08-22-dnsbypass-singboxr-ruleset.md
//   route: _posts/2024-08-22-link-singboxr-ruleset.md
// The rule sets are his ruleset_geodata release. Two deliberate differences:
// dns_alidns is tls rather than quic (a build may omit with_quic), and the
// selector outbounds upstream names with emoji are this app's proxy/direct tags.
package mobile

// managedRuleSetBaseURL is the DustinWin rule-set release the template reads.
const managedRuleSetBaseURL = "https://github.com/DustinWin/ruleset_geodata/releases/download/sing-box-ruleset/"

// managedRuleSetCachePath keeps every downloaded set on disk. Without it the
// first start has to fetch all of them from GitHub before the tunnel is up,
// which fails on a network that needs the proxy to reach GitHub at all — and a
// set that did not load takes the whole start down when a DNS rule names it.
const managedRuleSetCachePath = "ruleset/{tag}.srs"

// managedRuleSetTags are the rule sets the default template declares.
var managedRuleSetTags = []string{
	"ads", "private", "privateip", "applications", "microsoft-cn", "apple-cn",
	"google-cn", "games-cn", "games", "media", "ai", "networktest", "proxy",
	"cn", "cnip", "telegramip", "fakeip-filter",
}

func managedRuleSetProvider(tag string) map[string]any {
	return map[string]any{
		"tag":    tag,
		"type":   "remote",
		"format": "binary",
		"url":    managedRuleSetBaseURL + tag + ".srs",
		"path":   managedRuleSetCachePath,
		// Fetch through the selected outbound: GitHub is unreachable directly on
		// the networks this template is for.
		"download_detour": tagProxy,
	}
}

// defaultManagedTemplate returns a fresh copy of the bundled dns/route pair.
func defaultManagedTemplate() map[string]any {
	ruleSets := make([]any, 0, len(managedRuleSetTags))
	for _, tag := range managedRuleSetTags {
		ruleSets = append(ruleSets, managedRuleSetProvider(tag))
	}
	return map[string]any{
		"dns": map[string]any{
			"servers": []any{
				map[string]any{
					"tag":  "hosts",
					"type": "hosts",
					"predefined": map[string]any{
						"dns.alidns.com":     []any{"223.5.5.5", "223.6.6.6", "2400:3200::1", "2400:3200:baba::1"},
						"doh.pub":            []any{"1.12.12.12", "120.53.53.53"},
						"dns.google":         []any{"8.8.8.8", "8.8.4.4", "2001:4860:4860::8888", "2001:4860:4860::8844"},
						"cloudflare-dns.com": []any{"1.1.1.1", "1.0.0.1", "2606:4700:4700::1111", "2606:4700:4700::1001"},
					},
				},
				map[string]any{"tag": "dns_local", "type": "local"},
				// tls, not quic: a host or CI build may omit with_quic, and the
				// template must start in every flavor.
				map[string]any{"tag": "dns_alidns", "type": "tls", "server": "dns.alidns.com", "domain_resolver": "hosts"},
				map[string]any{"tag": "dns_dnspod", "type": "https", "server": "doh.pub", "domain_resolver": "hosts"},
				map[string]any{"tag": "dns_google", "type": "https", "server": "dns.google", "domain_resolver": "hosts", "detour": tagProxy},
				map[string]any{"tag": "dns_cloudflare", "type": "https", "server": "cloudflare-dns.com", "domain_resolver": "hosts", "detour": tagProxy},
				map[string]any{"tag": "dns_direct", "type": "group", "servers": []any{"dns_alidns", "dns_dnspod"}},
				map[string]any{"tag": "dns_proxy", "type": "group", "servers": []any{"dns_google", "dns_cloudflare"}},
				map[string]any{"tag": "dns_fakeip", "type": "fakeip", "inet4_range": "198.18.0.0/15", "inet6_range": "2001:2::/64"},
			},
			// Upstream's seven rules, in order. fakeip-filter is the exclusion list
			// (domestic CDNs, NTP, STUN, ...): those names must get a real address.
			// The last two are the leak-free tail: an unknown name is evaluated on
			// the domestic resolver, and a response whose IP is domestic is answered
			// directly instead of falling through to the proxy resolver.
			"rules": []any{
				map[string]any{"clash_mode": []any{"Direct"}, "server": "dns_direct"},
				map[string]any{"clash_mode": []any{"Global"}, "server": "dns_proxy"},
				map[string]any{"rule_set": []any{"fakeip-filter"}, "server": "dns_direct"},
				map[string]any{"rule_set": []any{"proxy"}, "query_type": []any{"A", "AAAA"}, "server": "dns_fakeip"},
				map[string]any{"rule_set": []any{"cn"}, "server": "dns_direct"},
				map[string]any{"action": "evaluate", "server": "dns_direct"},
				map[string]any{"match_response": true, "rule_set": []any{"cnip"}, "action": "respond"},
			},
			// Unknown names go to the proxy resolver, not the domestic one: a
			// domestic answer for a foreign name is the leak this template avoids.
			"final":           "dns_proxy",
			"strategy":        "prefer_ipv4",
			"optimistic":      true,
			"reverse_mapping": true,
		},
		"route": map[string]any{
			"default_domain_resolver": "dns_direct",
			"rules": []any{
				map[string]any{"action": "sniff"},
				map[string]any{"type": "logical", "mode": "or", "rules": []any{
					map[string]any{"protocol": []any{"dns"}},
					map[string]any{"port": []any{53}},
				}, "action": "hijack-dns"},
				map[string]any{"clash_mode": []any{"Direct"}, "outbound": tagDirect},
				map[string]any{"clash_mode": []any{"Global"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"private"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"ads"}, "action": "reject"},
				// BitTorrent listens here; upstream keeps it off the tunnel.
				map[string]any{"port_range": []any{"6881:6889"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"applications"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"microsoft-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"apple-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"google-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"games-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"games"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"media"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"ai"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"networktest"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"proxy"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"privateip"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"telegramip"}, "outbound": tagProxy},
				// Resolve the name before the IP tables: without it cnip only ever
				// matches a connection that already carries an address.
				map[string]any{"action": "resolve", "match_only": true},
				map[string]any{"rule_set": []any{"cnip"}, "outbound": tagDirect},
			},
			"rule_set":              ruleSets,
			"final":                 tagProxy,
			"auto_detect_interface": true,
		},
	}
}
