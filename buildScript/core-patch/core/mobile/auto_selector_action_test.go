package mobile

import "testing"

func TestSelectorMemberTagMapping(t *testing.T) {
	plan := &configSelectorPlan{build: []int64{11, 22, 33}}
	cases := map[string]int64{
		"pool-0": 11,
		"pool-1": 22,
		"pool-2": 33,
		"pool-3": -1,
		"other":  -1,
		"pool-x": -1,
	}
	for tag, want := range cases {
		if got := selectorMemberID(plan, tag); got != want {
			t.Fatalf("selectorMemberID(%q) = %d, want %d", tag, got, want)
		}
	}
	if got := selectorPoolTagForMember(plan, 22); got != "pool-1" {
		t.Fatalf("selectorPoolTagForMember = %q", got)
	}
	if got := selectorPoolTagForMember(plan, 99); got != "" {
		t.Fatalf("unknown member tag = %q, want empty", got)
	}
	if got := selectorMemberID(nil, "pool-0"); got != -1 {
		t.Fatalf("nil plan = %d", got)
	}
}
