// The bundled default rule table (Yixuan split).
//
// The document store treats a missing global_route_rules.json as this table,
// not as an empty one: a fresh install starts with the same routing the router
// editor offers as its "Yixuan split" preset, and the rules are visible and
// editable there. A document that exists with an empty rows array stays empty,
// so deleting every default rule does not bring them back on the next start.
//
// The resolve action sits after the private/reject rules and before the
// proxy/CN rules: FakeDNS maps proxy-bound domains to fake addresses, and the
// route pre-match rejects a fake destination routed to an outbound without real
// addresses. Resolving there fills DestinationAddresses for both direct and
// proxy dials while private and rejected traffic never pays the lookup; domain
// rules still match the restored Fqdn.
//
// Keep this table in step with:
//   - flutter/lib/pages/route_rule_presets.dart (the manual re-add preset)
//   - buildScript/routeprofiles/templates/Split_CN_Direct.json (the template)
package mobile

func defaultGlobalRuleRows() []row {
	return []row{
		{
			"id": int64(1), "name": "Yixuan: DNS", "type": ruleTypeCustom,
			"rule_order": 0, "action": "hijack-dns", "protocol": "dns",
			"outbound_id": OutboundDirect, "disabled": false,
		},
		{
			"id": int64(2), "name": "Yixuan: Private IPs", "type": ruleTypeCustom,
			"rule_order": 1, "action": "route", "outbound_id": OutboundDirect,
			"ip_is_private": true, "disabled": false,
		},
		{
			"id": int64(3), "name": "Yixuan: Private domains", "type": ruleTypeCustom,
			"rule_order": 2, "action": "route", "outbound_id": OutboundDirect,
			"rule_set_json": `["geosite-private"]`, "disabled": false,
		},
		{
			"id": int64(4), "name": "Yixuan: Ads", "type": ruleTypeCustom,
			"rule_order": 3, "action": "reject", "outbound_id": OutboundDirect,
			"rule_set_json": `["geosite-category-ads-all"]`, "disabled": false,
		},
		{
			"id": int64(5), "name": "Yixuan: YouTube QUIC", "type": ruleTypeCustom,
			"rule_order": 4, "action": "reject", "outbound_id": OutboundDirect,
			"network": "udp", "port_json": `["443"]`,
			"rule_set_json": `["geosite-youtube"]`, "disabled": false,
		},
		{
			"id": int64(6), "name": "Yixuan: Resolve", "type": ruleTypeCustom,
			"rule_order": 5, "action": "resolve", "disabled": false,
		},
		{
			"id": int64(7), "name": "Yixuan: AI", "type": ruleTypeCustom,
			"rule_order": 6, "action": "route", "outbound_id": OutboundProxy,
			"rule_set_json": `["geosite-category-ai-!cn"]`, "disabled": false,
		},
		{
			"id": int64(8), "name": "Yixuan: Telegram", "type": ruleTypeCustom,
			"rule_order": 7, "action": "route", "outbound_id": OutboundProxy,
			"rule_set_json": `["geosite-telegram","geoip-telegram"]`, "disabled": false,
		},
		{
			"id": int64(9), "name": "Yixuan: Foreign", "type": ruleTypeCustom,
			"rule_order": 8, "action": "route", "outbound_id": OutboundProxy,
			"rule_set_json": `["geosite-github","geosite-twitter","geosite-youtube","geosite-google","geosite-gfw"]`,
			"disabled":      false,
		},
		{
			"id": int64(10), "name": "Yixuan: China", "type": ruleTypeCustom,
			"rule_order": 9, "action": "route", "outbound_id": OutboundDirect,
			"rule_set_json": `["geosite-cn","geosite-geolocation-cn","geoip-cn"]`,
			"disabled":      false,
		},
	}
}
