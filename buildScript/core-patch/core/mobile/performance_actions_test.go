package mobile

import (
	"encoding/json"
	"strings"
	"testing"
)

// The tests here pin the wire codecs without needing a running box: parsing is
// pure and the screen-off/doze calls are swapped for recorders.

func performanceRaw(t *testing.T, payload string) json.RawMessage {
	t.Helper()
	return json.RawMessage(payload)
}

func TestHandleSetScreenOff(t *testing.T) {
	previous := applyScreenOff
	t.Cleanup(func() { applyScreenOff = previous })
	var seen []bool
	applyScreenOff = func(off bool) { seen = append(seen, off) }

	if result, err := handleSetScreenOff(performanceRaw(t, `{"off":true}`)); err != nil || result != true {
		t.Fatalf("off=true: result = %v, err = %v", result, err)
	}
	if result, err := handleSetScreenOff(performanceRaw(t, `{"off":false}`)); err != nil || result != true {
		t.Fatalf("off=false: result = %v, err = %v", result, err)
	}
	if got := strings.Join([]string{boolString(seen[0]), boolString(seen[1])}, ","); got != "true,false" {
		t.Fatalf("applied = %q, want true,false", got)
	}
	// Screen-off (a Flutter app-backgrounding hint) must never pause the
	// instance. Device doze is the separate setDoze action: pausing here would
	// starve auto-selector/URLTest/WireGuard periodic recovery.
	if dozeMode.Load() {
		t.Fatal("setScreenOff changed the doze flag")
	}
}

// setScreenOff must not call the doze pause seam at all: install a seam that
// fails the test on any call, then drive both transitions.
func TestHandleSetScreenOffDoesNotPause(t *testing.T) {
	previousScreenOff := applyScreenOff
	previousDoze := applyDozePause
	t.Cleanup(func() {
		applyScreenOff = previousScreenOff
		applyDozePause = previousDoze
	})
	applyScreenOff = func(bool) {}
	applyDozePause = func(bool) { t.Fatal("setScreenOff applied doze pause") }
	for _, raw := range []string{`{"off":true}`, `{"off":false}`} {
		if _, err := handleSetScreenOff(performanceRaw(t, raw)); err != nil {
			t.Fatalf("%s: %v", raw, err)
		}
	}
}

func TestHandleSetDozeAppliesAndPersists(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousPause := applyDozePause
	previousOnStart := applyDozeOnStart
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozePause = previousPause
		applyDozeOnStart = previousOnStart
	})
	var applied []bool
	applyDozePause = func(enabled bool) { applied = append(applied, enabled) }

	if result, err := handleSetDoze(performanceRaw(t, `{"enabled":true}`)); err != nil || result != true {
		t.Fatalf("enabled=true: result = %v, err = %v", result, err)
	}
	if !dozeMode.Load() {
		t.Fatal("doze flag was not set")
	}
	if result, err := handleSetDoze(performanceRaw(t, `{"enabled":false}`)); err != nil || result != true {
		t.Fatalf("enabled=false: result = %v, err = %v", result, err)
	}
	if dozeMode.Load() {
		t.Fatal("doze flag was not cleared")
	}
	if got := strings.Join([]string{boolString(applied[0]), boolString(applied[1])}, ","); got != "true,false" {
		t.Fatalf("pause/wake = %q, want true,false", got)
	}
}

// The wake from doze must be a full resume, not just an un-pause: while the
// core is device-paused the OS may rotate the default network or change DNS
// servers, and waking only lifts the pause gate (the pre-fix defect that
// required an app restart to get online again). The production resume runs
// Instance.Wake followed by Instance.ResetNetwork — the same reset the Clash
// API's connectionsCloseAll and sing-box's own default-interface-change path
// run; the order is pinned by review of applyDozeResume, and the seam here
// pins the handler-side contract: which instance, how many times.
func TestHandleSetDozeWakeResumesInstance(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousPause := applyDozePause
	previousResume := applyDozeResume
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozePause = previousPause
		applyDozeResume = previousResume
	})
	instance := testInstance(nil)
	withLastInstance(t, instance)

	// Keep the production applyDozePause (Pause on a nil pauseManager is a
	// no-op) and only count the enter transition; the wake side is observed
	// through the applyDozeResume seam it delegates to.
	pauses := 0
	productionPause := applyDozePause
	applyDozePause = func(enabled bool) {
		if enabled {
			pauses++
		}
		productionPause(enabled)
	}
	resumed := 0
	applyDozeResume = func(*Instance) { resumed++ }

	// Enter doze first: only the true->false edge is a wake.
	if _, err := handleSetDoze(performanceRaw(t, `{"enabled":true}`)); err != nil {
		t.Fatalf("enabled=true: %v", err)
	}
	if _, err := handleSetDoze(performanceRaw(t, `{"enabled":false}`)); err != nil {
		t.Fatalf("enabled=false: %v", err)
	}
	if pauses != 1 || resumed != 1 {
		t.Fatalf("pause/resume calls = %d/%d, want 1/1", pauses, resumed)
	}
	if dozeMode.Load() {
		t.Fatal("doze flag was not cleared")
	}
}

// The host re-sends the current doze state on every screen/idle broadcast and
// replays it to rebuilt engines, so a repeated false must not run another
// resume (a network reset on a core that was never paused would drop live
// connections for nothing). The resume fires only on the true->false edge.
func TestHandleSetDozeRepeatedWakeDoesNotResumeAgain(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousPause := applyDozePause
	previousResume := applyDozeResume
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozePause = previousPause
		applyDozeResume = previousResume
	})
	instance := testInstance(nil)
	withLastInstance(t, instance)

	resumed := 0
	pauses := 0
	productionPause := applyDozePause
	applyDozePause = func(enabled bool) {
		if enabled {
			pauses++
		}
		productionPause(enabled)
	}
	applyDozeResume = func(*Instance) { resumed++ }

	// Start already dozing (a boot while idle), then the host repeats false.
	dozeMode.Store(true)
	for i := 0; i < 3; i++ {
		if _, err := handleSetDoze(performanceRaw(t, `{"enabled":false}`)); err != nil {
			t.Fatalf("enabled=false repeat %d: %v", i, err)
		}
	}
	if resumed != 1 {
		t.Fatalf("resume ran %d times for three repeated wakes, want 1", resumed)
	}
	// A repeated true is also idempotent (DevicePause gates twice into the
	// same pause), but the apply still goes through the seam.
	if _, err := handleSetDoze(performanceRaw(t, `{"enabled":true}`)); err != nil {
		t.Fatalf("enabled=true repeat: %v", err)
	}
	if _, err := handleSetDoze(performanceRaw(t, `{"enabled":true}`)); err != nil {
		t.Fatalf("enabled=true repeat 2: %v", err)
	}
	if pauses != 2 {
		t.Fatalf("pause applied %d times for two repeated enters, want 2 (idempotent DevicePause)", pauses)
	}
	if resumed != 1 {
		t.Fatalf("re-entering doze changed the resume count: %d", resumed)
	}
}

// Without an instance the wake edge must not reach the resume seam at all: the
// flag is durable, and the resume happens through applyPersistedDoze when an
// instance starts later.
func TestHandleSetDozeWakeWithoutInstanceSkipsResume(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousPause := applyDozePause
	previousResume := applyDozeResume
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozePause = previousPause
		applyDozeResume = previousResume
	})
	// No withLastInstance: the registry stays empty.
	resumed := 0
	applyDozeResume = func(*Instance) { resumed++ }

	dozeMode.Store(true)
	if _, err := handleSetDoze(performanceRaw(t, `{"enabled":false}`)); err != nil {
		t.Fatalf("enabled=false: %v", err)
	}
	if resumed != 0 {
		t.Fatalf("resume ran %d times without an instance, want 0", resumed)
	}
	if dozeMode.Load() {
		t.Fatal("doze flag was not cleared")
	}
}

func TestSetDozeRejectsBadInputWithoutChangingFlag(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousPause := applyDozePause
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozePause = previousPause
	})
	dozeMode.Store(false)
	called := false
	applyDozePause = func(bool) { called = true }
	for _, raw := range []string{``, `null`, `{`, `{}`, `{"enabled":"yes"}`, `{"enabled":1}`} {
		if _, err := handleSetDoze(performanceRaw(t, raw)); err == nil {
			t.Fatalf("expected an error for %q", raw)
		}
		if dozeMode.Load() || called {
			t.Fatalf("malformed %q changed the flag or applied a pause", raw)
		}
	}
}

func TestPersistedDozeAppliedOnStart(t *testing.T) {
	previousDoze := dozeMode.Load()
	previousOnStart := applyDozeOnStart
	t.Cleanup(func() {
		dozeMode.Store(previousDoze)
		applyDozeOnStart = previousOnStart
	})
	called := 0
	applyDozeOnStart = func(*Instance) { called++ }

	// A doze command with no instance at all: the flag survives and a later
	// Start applies it.
	dozeMode.Store(true)
	applyPersistedDoze(nil)
	if called != 1 {
		t.Fatalf("paused %d times with doze set, want 1", called)
	}
	dozeMode.Store(false)
	applyPersistedDoze(nil)
	if called != 1 {
		t.Fatalf("paused %d times with doze cleared, want 1", called)
	}
}

func boolString(value bool) string {
	if value {
		return "true"
	}
	return "false"
}

func TestHandleSetScreenOffRejectsBadInput(t *testing.T) {
	previous := applyScreenOff
	t.Cleanup(func() { applyScreenOff = previous })
	called := false
	applyScreenOff = func(bool) { called = true }
	for _, raw := range []string{``, `null`, `{`, `{}`, `{"off":"yes"}`} {
		if _, err := handleSetScreenOff(performanceRaw(t, raw)); err == nil {
			t.Fatalf("expected an error for %q", raw)
		}
	}
	if called {
		t.Fatal("applyScreenOff was called for a malformed request")
	}
}

func TestPerformanceActionMethodsAreRegistered(t *testing.T) {
	for _, method := range []Method{setScreenOffMethod, setDozeMethod} {
		if _, ok := actionHandlers[method]; !ok {
			t.Errorf("method %q is not registered", method)
		}
	}
}
