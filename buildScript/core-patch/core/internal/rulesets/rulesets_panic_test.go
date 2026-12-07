package rulesets

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
)

type testRuleSetRouter struct {
	adapter.Router
	sets []adapter.RuleSet
}

func (r testRuleSetRouter) RuleSets() []adapter.RuleSet { return r.sets }

type testUpdateRuleSet struct {
	adapter.RuleSet
	name   string
	update func(context.Context) error
}

func (s testUpdateRuleSet) Name() string { return s.name }

func (s testUpdateRuleSet) Update(ctx context.Context) error { return s.update(ctx) }

func (s testUpdateRuleSet) LastUpdated() time.Time { return time.Time{} }

// A panic from a third-party rule-set decoder used to kill the process
// because UpdateAll's worker goroutine has no caller to recover it. It must
// now be reported as a failure while the healthy set in the batch updates.
func TestUpdateAllSurvivesPanickingRuleSet(t *testing.T) {
	routed := testRuleSetRouter{sets: []adapter.RuleSet{
		testUpdateRuleSet{name: "panic-set", update: func(context.Context) error { panic("bad rule set") }},
		testUpdateRuleSet{name: "good-set", update: func(context.Context) error { return nil }},
	}}
	updated, failures := UpdateAll(context.Background(), routed)
	if updated != 1 {
		t.Fatalf("updated = %d, want 1 (the healthy rule set)", updated)
	}
	if !strings.Contains(failures, "panic-set") || !strings.Contains(failures, "bad rule set") {
		t.Fatalf("panic was not reported as a rule-set failure: %q", failures)
	}
}
