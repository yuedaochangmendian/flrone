package mobile

import (
	"testing"
)

// A whole-set save that echoes one existing id twice must not persist a duplicate
// primary key: the later occurrence is a new row. The client is the only writer,
// but a hand-edited document or a merged draft can still send the same id in two
// rows, and a duplicate id makes a later delete drop both of them.
func TestSaveGlobalRulesReallocatesDuplicateEchoedIDs(t *testing.T) {
	withRouteStore(t)
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"One"}]}`); err != nil {
		t.Fatalf("seed save: %v", err)
	}
	if _, err := callJSON(t, handleSaveGlobalRules, `{"rules":[{"id":1,"name":"One"},{"id":1,"name":"Copy"}]}`); err != nil {
		t.Fatalf("duplicate save: %v", err)
	}
	rows := storedGlobalRules(t)
	if len(rows) != 2 {
		t.Fatalf("want two rows, got %d: %#v", len(rows), rows)
	}
	first, second := rowInt64(rows[0], "id"), rowInt64(rows[1], "id")
	if first == second {
		t.Fatalf("a duplicate echoed id was persisted twice: %d", first)
	}
	if first != 1 {
		t.Fatalf("the first row must keep the echoed id 1, got %d", first)
	}
}
