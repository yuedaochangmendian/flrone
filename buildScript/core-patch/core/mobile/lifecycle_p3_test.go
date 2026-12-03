package mobile

import (
	"encoding/json"
	"errors"
	"testing"

	"github.com/sagernet/sing-box/adapter"
)

// --- test seams -------------------------------------------------------------
//
// The throne_* exports take C types, which a Go test file cannot name (cgo in
// test files is unsupported). The CORE-11/14/15/19 behaviours therefore live in
// plain-Go bodies — attachMessagePort / detachMessagePort, statusSnapshotJSON,
// updateRuleSetsFor — and the exports are thin thunks over them. These tests
// pin the behaviour at that seam; symbol_audit.py pins the thunk itself.

// panicConnections is an adapter.ConnectionManager whose Count panics. Status()
// reads it from the heartbeat, so it reproduces the "box closing under the read"
// race throne_status_snapshot's fence exists for.
type panicConnections struct{ adapter.ConnectionManager }

func (panicConnections) Count() int { panic("status read raced a closing box") }

// lastErrText reads the typed error channel without consuming it (the C ABI's
// read-once throne_last_error is not callable from a plain Go test).
func lastErrText() string {
	errMu.Lock()
	defer errMu.Unlock()
	return lastError
}

// resetMessagePort detaches and restores the process-wide port so a test cannot
// leak its fake port into another test.
func resetMessagePort(t *testing.T) {
	t.Helper()
	previous := messagePortSnapshot()
	attachMessagePort(-1)
	t.Cleanup(func() { attachMessagePort(previous) })
}

// --- CORE-19: message port detach lifecycle --------------------------------

func TestDetachMessagePortOnlyClearsTheAttachedPort(t *testing.T) {
	resetMessagePort(t)

	attachMessagePort(4242)
	if got := messagePortSnapshot(); got != 4242 {
		t.Fatalf("attach published port %d, want 4242", got)
	}
	if !detachMessagePort(4242) {
		t.Fatal("detaching the attached port must report success")
	}
	if got := messagePortSnapshot(); got != -1 {
		t.Fatalf("messagePort = %d after detach, want -1 (detached)", got)
	}

	// A late detach from a torn-down engine must not silence its replacement.
	attachMessagePort(5151)
	if detachMessagePort(4242) {
		t.Fatal("a detach with a stale token must report failure")
	}
	if got := messagePortSnapshot(); got != 5151 {
		t.Fatalf("a stale detach cleared the live port: messagePort = %d", got)
	}
	if detachMessagePort(-1) {
		t.Fatal("a negative port must not detach anything")
	}
	if got := messagePortSnapshot(); got != 5151 {
		t.Fatalf("a negative detach cleared the live port: messagePort = %d", got)
	}
}

func TestDetachMessagePortMakesEventsStopPosting(t *testing.T) {
	resetMessagePort(t)
	// A recorder stands in for the Dart port: with the port detached nothing may
	// reach it, and a detached port must not look like a failed post instead.
	var posted int
	previous := emitLogFrame
	emitLogFrame = func(entries []logEntry) { posted++ }
	t.Cleanup(func() { emitLogFrame = previous })

	attachMessagePort(6161)
	detachMessagePort(6161)
	sendLogFrame([]logEntry{{level: LogLevelInfo, message: "after detach"}})
	if posted != 0 {
		t.Fatalf("a detached port must not be posted to, got %d posts", posted)
	}
}

// --- CORE-14: degraded status snapshot ------------------------------------

func TestStatusSnapshotPanicAnswersDegraded(t *testing.T) {
	resetMessagePort(t)
	clearErr()
	t.Cleanup(clearErr)

	inst := &Instance{started: true}
	inst.connections = panicConnections{}
	h := handleNew(inst)
	t.Cleanup(func() { handleRelease(h) })

	got := statusSnapshotJSON(h)
	var snap map[string]int64
	if err := json.Unmarshal([]byte(got), &snap); err != nil {
		t.Fatalf("a degraded snapshot must stay parseable, got %q: %v", got, err)
	}
	if snap["alive"] != 1 || snap["degraded"] != 1 {
		t.Fatalf("a panicking status read must answer {alive:1,degraded:1}, got %q", got)
	}
	// The marker keeps the heartbeat able to tell "numbers unavailable" from a
	// healthy beat. The typed error channel must stay untouched: the next
	// Instance.start would otherwise read the heartbeat's race as its own failure.
	if msg := lastErrText(); msg != "" {
		t.Fatalf("the status panic leaked into the typed error channel: %q", msg)
	}
}

func TestStatusSnapshotHealthyReadCarriesNoDegradedMarker(t *testing.T) {
	resetMessagePort(t)
	inst := &Instance{started: true}
	h := handleNew(inst)
	t.Cleanup(func() { handleRelease(h) })

	got := statusSnapshotJSON(h)
	var snap map[string]int64
	if err := json.Unmarshal([]byte(got), &snap); err != nil {
		t.Fatalf("healthy snapshot is not JSON (%q): %v", got, err)
	}
	if len(snap) != len(statusFieldOrder) {
		t.Fatalf("healthy snapshot has %d fields, want %d: %q", len(snap), len(statusFieldOrder), got)
	}
	if _, ok := snap["degraded"]; ok {
		t.Fatalf("a healthy read must not carry a degraded marker: %q", got)
	}
}

// --- CORE-15: updateRuleSets owns the error slot --------------------------

func TestUpdateRuleSetsSuccessDropsAStaleError(t *testing.T) {
	previous := updateRuleSetsCrossing
	updateRuleSetsCrossing = func(*Instance) (*RuleSetUpdateResult, error) {
		return &RuleSetUpdateResult{Updated: 4}, nil
	}
	t.Cleanup(func() {
		updateRuleSetsCrossing = previous
		clearErr()
	})

	// A crossing that never checks its error (needWIFIState, a log sink, an
	// ExchangeContext on a dead handle) leaves this behind. The successful
	// update must not fail with it, and it must not be handed to the caller.
	clearErr()
	setErr(errors.New("stale failure from an unchecked crossing"))

	h := handleNew(&Instance{})
	t.Cleanup(func() { handleRelease(h) })

	got := updateRuleSetsFor(h)
	if got == 0 {
		t.Fatal("a successful rule-set update must return a result handle")
	}
	if msg := lastErrText(); msg != "" {
		t.Fatalf("the stale error survived a successful crossing: %q", msg)
	}
	value, ok := handleGet(got).(*RuleSetUpdateResult)
	if !ok || value.Updated != 4 {
		t.Fatalf("result handle does not hold the update result: %#v", handleGet(got))
	}
	handleRelease(got)
}

func TestUpdateRuleSetsFailureReplacesTheErrorAndReturnsNoHandle(t *testing.T) {
	previous := updateRuleSetsCrossing
	updateRuleSetsCrossing = func(*Instance) (*RuleSetUpdateResult, error) {
		return nil, errors.New("update rulesets: network unreachable")
	}
	t.Cleanup(func() {
		updateRuleSetsCrossing = previous
		clearErr()
	})

	clearErr()
	setErr(errors.New("stale failure from an unchecked crossing"))

	h := handleNew(&Instance{})
	t.Cleanup(func() { handleRelease(h) })

	if got := updateRuleSetsFor(h); got != 0 {
		t.Fatalf("a failed update must return handle 0, got %d", got)
	}
	if msg := lastErrText(); msg != "update rulesets: network unreachable" {
		t.Fatalf("the crossing must own its error, got %q", msg)
	}
}
