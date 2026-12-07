package mobile

import "testing"

func oldDefaultRuleRows() []row {
	return []row{
		{"id": int64(1), "name": "DNS", "type": ruleTypeCustom, "rule_order": 0, "action": "hijack-dns", "protocol": "dns", "outbound_id": OutboundDirect, "disabled": false},
		{"id": int64(2), "name": "Private IPs", "type": ruleTypeCustom, "rule_order": 1, "action": "route", "outbound_id": OutboundDirect, "ip_is_private": true, "disabled": false},
		{"id": int64(3), "name": "Private domains", "type": ruleTypeCustom, "rule_order": 2, "action": "route", "outbound_id": OutboundDirect, "rule_set_json": `["geosite-private"]`, "disabled": false},
		{"id": int64(4), "name": "Resolve", "type": ruleTypeCustom, "rule_order": 3, "action": "resolve", "disabled": false},
		{"id": int64(5), "name": "AI", "type": ruleTypeCustom, "rule_order": 4, "action": "route", "outbound_id": OutboundProxy, "rule_set_json": `["geosite-category-ai-!cn"]`, "disabled": false},
		{"id": int64(6), "name": "China", "type": ruleTypeCustom, "rule_order": 5, "action": "route", "outbound_id": OutboundDirect, "rule_set_json": `["geosite-cn","geosite-geolocation-cn","geoip-cn"]`, "disabled": false},
	}
}

func TestUpgradeDefaultRuleTableAddsQUICOnce(t *testing.T) {
	upgraded := upgradeDefaultRuleTable(oldDefaultRuleRows())
	if upgraded == nil || len(upgraded) != 7 {
		t.Fatalf("upgrade = %v, want 7 rows", upgraded)
	}
	if rowString(upgraded[1], "name") != "Block QUIC" || rowString(upgraded[1], "action") != "reject" {
		t.Fatalf("index 1 = %v, want Block QUIC reject", upgraded[1])
	}
	for index, row := range upgraded {
		if rowInt(row, "rule_order") != index {
			t.Fatalf("row %d order = %d", index, rowInt(row, "rule_order"))
		}
	}
	if again := upgradeDefaultRuleTable(upgraded); again != nil {
		t.Fatalf("migration is not idempotent: %v", again)
	}
}

func TestUpgradeDefaultRuleTableLeavesUserTablesAlone(t *testing.T) {
	rows := oldDefaultRuleRows()
	rows[2]["name"] = "My private"
	if upgraded := upgradeDefaultRuleTable(rows); upgraded != nil {
		t.Fatalf("user-edited table migrated: %v", upgraded)
	}
	if upgraded := upgradeDefaultRuleTable(defaultGlobalRuleRows()); upgraded != nil {
		t.Fatalf("current default migrated: %v", upgraded)
	}
}