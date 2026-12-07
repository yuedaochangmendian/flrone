package mobile

import "testing"

func TestDefaultGlobalRulesMatchBundledSplitProfile(t *testing.T) {
	rows := defaultGlobalRuleRows()
	if len(rows) != 7 {
		t.Fatalf("default global rules = %d rows, want 7 (DNS, QUIC drop, private, resolve, AI, China)", len(rows))
	}
	quic := rows[1]
	if rowString(quic, "action") != "reject" || rowString(quic, "network") != "udp" ||
		rowString(quic, "port_json") != `["443"]` || rowString(quic, "reject_method") != "drop" {
		t.Fatalf("second default rule is not the bundled QUIC drop: %#v", quic)
	}
	if rowString(rows[4], "action") != "resolve" || rowString(rows[6], "name") != "China" {
		t.Fatalf("resolve/China order drifted: %#v", rows)
	}
	for i, row := range rows {
		if got := rowInt(row, "rule_order"); got != i {
			t.Fatalf("row %d has rule_order %d, want %d", i, got, i)
		}
	}
}
