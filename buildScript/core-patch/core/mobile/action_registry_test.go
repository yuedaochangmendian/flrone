package mobile

import (
	"encoding/json"
	"testing"
)

// GO-14: a duplicate registration keeps the first handler (so a later file
// cannot steal a live method) but is recorded instead of silently swallowed.
// registerHandler takes the maps so this test never adds a probe Method
// constant that action_contract.py's static scan would treat as a real action.
func TestRegisterRecordsDuplicateMethod(t *testing.T) {
	registry := map[Method]actionHandler{}
	duplicates := map[Method]int{}
	first := func(json.RawMessage) (any, error) { return "first", nil }
	second := func(json.RawMessage) (any, error) { return "second", nil }

	if !registerHandler(registry, duplicates, "duplicateProbe", first) {
		t.Fatal("the first registration was rejected")
	}
	if registerHandler(registry, duplicates, "duplicateProbe", second) {
		t.Fatal("a duplicate registration was accepted")
	}
	if got := duplicates[Method("duplicateProbe")]; got != 1 {
		t.Fatalf("duplicate count = %d, want 1", got)
	}
	data, err := registry[Method("duplicateProbe")](nil)
	if err != nil || data != "first" {
		t.Fatalf("registry answered %v/%v, want the first handler", data, err)
	}
}

// The production registry must stay duplicate-free. action_contract.py compares
// sets and cannot see the same Method constant registered twice, so this is the
// runtime counterpart of that audit, together with the read-only `action_registry`
// host-call diagnostics.
func TestNoDuplicateActionRegistrations(t *testing.T) {
	if len(duplicateActionRegistrations) != 0 {
		t.Fatalf("duplicate action registrations at init: %v", duplicateActionRegistrations)
	}
	if len(actionHandlers) == 0 {
		t.Fatal("the action registry is empty")
	}

	answer, err := dispatchHostCall("action_registry", nil)
	if err != nil {
		t.Fatalf("action_registry host call: %v", err)
	}
	payload, ok := answer.(map[string]any)
	if !ok {
		t.Fatalf("action_registry answer = %#v, want a map", answer)
	}
	if got, ok := payload["duplicateActions"].([]string); !ok || len(got) != 0 {
		t.Fatalf("duplicateActions = %#v, want an empty list", payload["duplicateActions"])
	}
	if got := payload["handlers"]; got != len(actionHandlers) {
		t.Fatalf("handlers = %v, want %d", got, len(actionHandlers))
	}
}
