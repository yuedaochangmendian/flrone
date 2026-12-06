package mobile

import (
	"encoding/json"
	"errors"
	"strings"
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

// pinErrorThread pins the crossing id the typed error channel is keyed on. The
// production id is the calling OS thread (an //export body runs on its caller's
// stack, so the same caller polls its own message), but a test goroutine may
// migrate between threads, so a test pins it while it sets and reads one.
func pinErrorThread(t *testing.T) {
	t.Helper()
	previous := errThreadToken
	errThreadToken = func() int64 { return 1 }
	clearErr()
	t.Cleanup(func() {
		clearErr()
		errThreadToken = previous
	})
}

// errTextFor reads one crossing's typed error channel without consuming it (the
// C ABI's read-once throne_last_error is not callable from a plain Go test).
func errTextFor(token int64) string {
	v, ok := errSlots.Load(token)
	if !ok {
		return ""
	}
	slot := v.(*errSlot)
	slot.mu.Lock()
	defer slot.mu.Unlock()
	return slot.msg
}

func lastErrText() string { return errTextFor(errThreadToken()) }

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
	pinErrorThread(t)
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
	pinErrorThread(t)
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
	pinErrorThread(t)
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

// --- F7: one typed-error slot per crossing (thread) -------------------------

func TestErrorChannelKeepsEachCrossingsOwnMessage(t *testing.T) {
	pinErrorThread(t) // token is 1, slot cleared
	setErr(errors.New("the UI isolate's Instance.start failed"))

	// A sibling caller — the status-heartbeat isolate, an Isolate.run rule-set
	// fetch, Kotlin's JNI thread — polls while the first message is unread. It
	// must neither read it nor consume it. That is the bug this pins: one global
	// slot let the sibling throw the first caller's text as its own failure, and
	// cleared it so the owner's _checkErr saw success.
	owner := errThreadToken
	errThreadToken = func() int64 { return 2 }
	t.Cleanup(func() {
		errSlots.Delete(2)
		errThreadToken = owner
	})

	if msg := takeErr(); msg != "" {
		t.Fatalf("a sibling crossing read another caller's failure: %q", msg)
	}
	if msg := errTextFor(1); msg != "the UI isolate's Instance.start failed" {
		t.Fatalf("the sibling poll disturbed the owner's message: %q", msg)
	}

	// The owner still takes its own message, exactly once.
	errThreadToken = owner
	if msg := takeErr(); msg != "the UI isolate's Instance.start failed" {
		t.Fatalf("the owner could not read its own failure: %q", msg)
	}
	if msg := lastErrText(); msg != "" {
		t.Fatalf("a taken message stayed in the channel: %q", msg)
	}
}

// --- F8: a stale handle is reported, never panicked -----------------------

func TestUpdateRuleSetsOnHandleZeroNamesTheHandle(t *testing.T) {
	pinErrorThread(t)

	// handle 0 is what a released or never-created crossing looks like. The
	// generated body used to write handleGet(0).(*Instance) and panic;
	// guardExport then reported "interface conversion: interface {} is nil",
	// which names a Go type instead of the handle (F8).
	if got := updateRuleSetsFor(0); got != 0 {
		t.Fatalf("handle 0 must answer no result, got handle %d", got)
	}
	if msg := lastErrText(); !strings.Contains(msg, "throne_Instance_updateRuleSets") ||
		!strings.Contains(msg, "handle 0 is not a live Instance") {
		t.Fatalf("the failure must name the crossing and the handle, got %q", msg)
	}
}

func TestUpdateRuleSetsOnAForeignHandleNamesTheType(t *testing.T) {
	pinErrorThread(t)

	// A live handle of another type is a caller bug; it must report as one
	// instead of panicking through the type assertion.
	foreign := handleNew(&RuleSetUpdateResult{Updated: 1})
	t.Cleanup(func() { handleRelease(foreign) })

	if got := updateRuleSetsFor(foreign); got != 0 {
		t.Fatalf("a foreign handle must answer no result, got handle %d", got)
	}
	if msg := lastErrText(); !strings.Contains(msg, "is not a live Instance") {
		t.Fatalf("the failure must explain the expected type, got %q", msg)
	}
}
