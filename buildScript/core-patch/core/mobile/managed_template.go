// The bundled managed template: a DustinWin-style sing-box dns/route pair.
//
// It is the fallback the managed pipeline emits when the policy carries no
// saved template. Rule sets come from the DustinWin ruleset_geodata release;
// DNS keeps domestic domains on domestic resolvers and everything else on
// FakeIP, with the proxy resolvers reached through the selected outbound.
package mobile

// managedRuleSetBaseURL is the DustinWin rule-set release the template reads.
const managedRuleSetBaseURL = "https://github.com/DustinWin/ruleset_geodata/releases/download/sing-box-ruleset/"

// managedRuleSetTags are the rule sets the default template declares.
var managedRuleSetTags = []string{
	"ads", "private", "applications", "microsoft-cn", "apple-cn", "google-cn",
	"games-cn", "games", "ai", "networktest", "proxy", "cn", "cnip", "telegramip",
}

func managedRuleSetProvider(tag string) map[string]any {
	return map[string]any{
		"tag":    tag,
		"type":   "remote",
		"format": "binary",
		"url":    managedRuleSetBaseURL + tag + ".srs",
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
						"dns.alidns.com":      []any{"223.5.5.5", "223.6.6.6"},
						"doh.pub":             []any{"1.12.12.12", "120.53.53.53"},
						"dns.google":          []any{"8.8.8.8", "8.8.4.4"},
						"cloudflare-dns.com":  []any{"1.1.1.1", "1.0.0.1"},
					},
				},
				map[string]any{"tag": "dns_local", "type": "local"},
				// tls, not quic: the lite/full tag lists both carry with_utls but a
				// host or CI build may omit with_quic, and the template must start
				// in every flavor.
				map[string]any{"tag": "dns_alidns", "type": "tls", "server": "dns.alidns.com", "domain_resolver": "hosts"},
				map[string]any{"tag": "dns_dnspod", "type": "https", "server": "doh.pub", "domain_resolver": "hosts"},
				map[string]any{"tag": "dns_google", "type": "https", "server": "dns.google", "domain_resolver": "hosts", "detour": tagProxy},
				map[string]any{"tag": "dns_cloudflare", "type": "https", "server": "cloudflare-dns.com", "domain_resolver": "hosts", "detour": tagProxy},
				map[string]any{"tag": "dns_direct", "type": "group", "servers": []any{"dns_alidns", "dns_dnspod"}},
				map[string]any{"tag": "dns_proxy", "type": "group", "servers": []any{"dns_google", "dns_cloudflare"}},
				map[string]any{"tag": "dns_fakeip", "type": "fakeip", "inet4_range": "198.18.0.0/15", "inet6_range": "2001:2::/64"},
			},
			// DNS rules must not name route rule sets: the kernel builds the DNS
			// router (box.go dns.NewRouter) before it initializes the route rule
			// sets, so a `rule_set` here fails the start with "rule-set not found".
			// Domain conditions carry the same intent and resolve at construction.
			"rules": []any{
				map[string]any{"preferred_by": []any{"hosts"}, "server": "hosts"},
				map[string]any{"domain_suffix": []any{"lan", "local", "localhost", "home.arpa", "in-addr.arpa", "ip6.arpa"}, "server": "dns_local"},
				map[string]any{"domain_suffix": managedDirectDNSSuffixes, "server": "dns_direct"},
				map[string]any{"domain_keyword": managedProxyDNSKeywords, "query_type": []any{"A", "AAAA"}, "server": "dns_fakeip"},
				map[string]any{"domain_suffix": []any{"cn"}, "server": "dns_direct"},
			},
			"final":             "dns_direct",
			"strategy":          "prefer_ipv4",
			"optimistic":        true,
			"reverse_mapping":   true,
		},
		"route": map[string]any{
			"default_domain_resolver": "dns_direct",
			"rules": []any{
				map[string]any{"type": "logical", "mode": "or", "rules": []any{
					map[string]any{"protocol": []any{"dns"}},
					map[string]any{"port": []any{53}},
				}, "action": "hijack-dns"},
				map[string]any{"rule_set": []any{"private"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"applications"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"microsoft-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"apple-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"google-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"games-cn"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"games"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"ai"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"networktest"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"proxy"}, "outbound": tagProxy},
				map[string]any{"rule_set": []any{"cn"}, "outbound": tagDirect},
				map[string]any{"ip_is_private": true, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"cnip"}, "outbound": tagDirect},
				map[string]any{"rule_set": []any{"telegramip"}, "outbound": tagProxy},
			},
			"rule_set":              ruleSets,
			"final":                 tagProxy,
			"auto_detect_interface": true,
		},
	}
}

// managedDirectDNSSuffixes are the domestic services whose names must resolve
// through the domestic resolvers. They mirror the microsoft-cn / apple-cn /
// google-cn / games-cn route sets without depending on a downloaded rule set.
var managedDirectDNSSuffixes = []any{
	"microsoft.com", "windows.com", "office.com", "live.com", "msn.com",
	"apple.com", "icloud.com", "mzstatic.com",
	"googleapis.cn", "gstatic.cn", "google.cn",
	"steamcontent.com", "steampowered.cn", "qq.com", "weixin.qq.com",
}

// managedProxyDNSKeywords are the services that must resolve through FakeIP so
// the tunnel, not the local resolver, decides the address.
var managedProxyDNSKeywords = []any{
	"google", "youtube", "github", "openai", "chatgpt", "anthropic", "claude",
	"telegram", "twitter", "facebook", "instagram", "netflix", "cloudflare",
}
