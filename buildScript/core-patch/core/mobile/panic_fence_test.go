// Regression tests for the JNI/CGO boundary hardening (WS-P2-03): the handle
// release counter (CORE-12), the async goroutine panic fence (CORE-08) and the
// close-with-timeout panic reporting. Everything runs without cgo calls into a
// real kernel; the seams are the same ones production uses.
package mobile

import (
	"errors"
	"strings"
	"testing"
	"time"
)

// --- CORE-12: handleRelease must count what it releases ----------------------

func handleStatsSnapshot() (created, released int64) {
	handlesMu.Lock()
	defer handlesMu.Unlock()
	return handleCreated, handleReleased
}

func TestHandleReleaseCountsReleased(t *testing.T) {
	created0, released0 := handleStatsSnapshot()
	h := handleNew("probe")

	handleRelease(h)

	created1, released1 := handleStatsSnapshot()
	if created1 != created0+1 {
		t.Fatalf("handleCreated = %d, want %d", created1, created0+1)
	}
	if released1 != released0+1 {
		// throne_handle_stats is documented as FFI lifetime diagnostics: a
		// created/released pair that never meets made every tun/DNS callback
		// look like a leak.
		t.Fatalf("handleReleased = %d, want %d", released1, released0+1)
	}
	handlesMu.Lock()
	_, live := handles[h]
	handlesMu.Unlock()
	if live {
		t.Fatal("released handle is still live in the table")
	}
}

func TestHandleReleaseUnknownHandleDoesNotDoubleCount(t *testing.T) {
	_, released0 := handleStatsSnapshot()
	handleRelease(0x7fffffff) // never allocated
	_, released1 := handleStatsSnapshot()
	if released1 != released0 {
		t.Fatalf("releasing an unknown handle counted a release: %d -> %d", released0, released1)
	}
}

// --- CORE-08: async goroutine panic fence ------------------------------------

func TestRecoverGoroutineFenceSurvivesBodyPanic(t *testing.T) {
	done := make(chan struct{})
	go func() {
		// The production pattern: fence registered first, runs last, catches
		// the body panic so the goroutine returns instead of aborting the
		// process; the remaining defers still run.
		defer recoverGoroutine("fence-test")
		defer close(done)
		panic("boom")
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("the panicking goroutine never returned")
	}
}

func TestRecoverGoroutineFenceSurvivesCleanupPanic(t *testing.T) {
	done := make(chan struct{})
	go func() {
		defer recoverGoroutine("fence-test")
		defer close(done)
		defer panic("cleanup exploded")
		// The body completes normally; the deferred panic above is caught by
		// the fence, and close(done) below it still runs.
	}()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("the panicking cleanup goroutine never returned")
	}
}

// --- CORE-08: closeBoxWithTimeout reports a panicking closer ------------------

type panickingCloser struct{}

func (panickingCloser) Close() error { panic("teardown exploded") }

type failingCloser struct{ err error }

func (f failingCloser) Close() error { return f.err }

func TestCloseBoxWithTimeoutSurvivesPanic(t *testing.T) {
	err := closeBoxWithTimeout(func() {}, panickingCloser{}, 5*time.Second, true)
	if err == nil || !strings.Contains(err.Error(), "panicked") {
		t.Fatalf("close error = %v, want a panic report", err)
	}
}

func TestCloseBoxWithTimeoutPropagatesCloseError(t *testing.T) {
	want := errors.New("teardown failed")
	err := closeBoxWithTimeout(func() {}, failingCloser{want}, 5*time.Second, true)
	if !errors.Is(err, want) {
		t.Fatalf("close error = %v, want %v", err, want)
	}
}
