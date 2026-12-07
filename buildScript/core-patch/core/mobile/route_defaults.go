// The bundled default rule table.
//
// The document store treats a missing global_route_rules.json as this table,
// not as an empty one: a fresh install starts with the same routing the router
// editor offers as its "Private/CN split" preset, and the rules are visible and
// editable there. A document that exists with an empty rows array stays empty,
// so deleting every default rule does not bring them back on the next start.
//
// The QUIC reject sits immediately after DNS: QUIC over UDP/443 stalls many
// exits (and Play downloads) while TCP works. The resolve action sits after the
// private rules and before the AI/CN rules: FakeDNS maps proxy-bound domains to
// fake addresses, and the route pre-match rejects a fake destination routed to
// an outbound without real addresses. Resolving there fills DestinationAddresses
// for both direct and proxy dials while private traffic never pays the lookup;
// domain rules still match the restored Fqdn.
//
// Keep this table in step with:
//   - flutter/lib/pages/route_rule_presets.dart (the manual re-add preset)
//   - buildScript/routeprofiles/templates/Split_CN_Direct.json (the template)
package mobile

func defaultGlobalRuleRows() []row {
	return []row{
		{
			"id": int64(1), "name": "DNS", "type": ruleTypeCustom,
			"rule_order": 0, "action": "hijack-dns", "protocol": "dns",
			"outbound_id": OutboundDirect, "disabled": false,
		},
		{
			"id": int64(2), "name": "Block QUIC", "type": ruleTypeCustom,
			"rule_order": 1, "action": "reject", "network": "udp",
			"port_json": `["443"]`, "reject_method": "drop", "disabled": false,
		},
		{
			"id": int64(3), "name": "Private IPs", "type": ruleTypeCustom,
			"rule_order": 2, "action": "route", "outbound_id": OutboundDirect,
			"ip_is_private": true, "disabled": false,
		},
		{
			"id": int64(4), "name": "Private domains", "type": ruleTypeCustom,
			"rule_order": 3, "action": "route", "outbound_id": OutboundDirect,
			"rule_set_json": `["geosite-private"]`, "disabled": false,
		},
		{
			"id": int64(5), "name": "Resolve", "type": ruleTypeCustom,
			"rule_order": 4, "action": "resolve", "disabled": false,
		},
		{
			"id": int64(6), "name": "AI", "type": ruleTypeCustom,
			"rule_order": 5, "action": "route", "outbound_id": OutboundProxy,
			"rule_set_json": `["geosite-category-ai-!cn"]`, "disabled": false,
		},
		{
			"id": int64(7), "name": "China", "type": ruleTypeCustom,
			"rule_order": 6, "action": "route", "outbound_id": OutboundDirect,
			"rule_set_json": `["geosite-cn","geosite-geolocation-cn","geoip-cn"]`,
			"disabled": false,
		},
	}
}

// upgradeDefaultRuleTable rewrites the pre-QUIC default table (six rows, DNS first)
// into the current seven-row table. It returns nil unless every row matches the old
// default exactly, so a user-edited table is never touched. Idempotent: the result
// has seven rows and fails the length check on the next start.
func upgradeDefaultRuleTable(rows []row) []row {
	if len(rows) != 6 {
		return nil
	}
	expectedNames := []string{"DNS", "Private IPs", "Private domains", "Resolve", "AI", "China"}
	expectedActions := []string{"hijack-dns", "route", "route", "resolve", "route", "route"}
	for index := range expectedNames {
		if rowString(rows[index], "name") != expectedNames[index] ||
			rowString(rows[index], "action") != expectedActions[index] ||
			rowInt(rows[index], "rule_order") != index {
			return nil
		}
	}
	if rowString(rows[1], "ip_is_private") == "" && !rowBool(rows[1], "ip_is_private") {
		return nil
	}
	quic := row{
		"id": int64(7), "name": "Block QUIC", "type": ruleTypeCustom,
		"rule_order": 1, "action": "reject", "network": "udp",
		"port_json": `["443"]`, "reject_method": "drop", "disabled": false,
	}
	upgraded := make([]row, 0, 7)
	upgraded = append(upgraded, rows[0], quic)
	for index := 1; index < len(rows); index++ {
		copied := row{}
		for key, value := range rows[index] {
			copied[key] = value
		}
		copied["rule_order"] = int64(index + 1)
		upgraded = append(upgraded, copied)
	}
	return upgraded
}