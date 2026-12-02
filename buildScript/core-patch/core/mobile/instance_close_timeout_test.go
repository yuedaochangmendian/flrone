// CORE-06: a third-party Box.Close that never returns used to hold the JNI
// close crossing forever (the old `<-done` had no second deadline). These
// tests pin the bounded behaviour without a real kernel.
package mobile

import (
	"errors"
	"strings"
	"testing"
	"time"
)

type stuckCloser struct {
	release chan struct{}
}

func (s stuckCloser) Close() error {
	<-s.release
	return nil
}

type failedCloser struct{}

func (failedCloser) Close() error { return errors.New("teardown failed") }

func TestCloseBoxWithTimeoutIsBounded(t *testing.T) {
	closer := stuckCloser{release: make(chan struct{})}
	start := time.Now()
	err := closeBoxWithTimeout(func() {}, closer, 40*time.Millisecond, true)
	elapsed := time.Since(start)
	// The stuck closer must never be waited on without a deadline; a goroutine
	// may still be running, but the caller gets control back.
	close(closer.release)
	if err == nil || !strings.Contains(err.Error(), "did not finish") {
		t.Fatalf("close error = %v, want a timeout report", err)
	}
	if elapsed > time.Second {
		t.Fatalf("bounded close took %s", elapsed)
	}
}

func TestCloseBoxWithTimeoutReturnsCloserError(t *testing.T) {
	err := closeBoxWithTimeout(func() {}, failedCloser{}, time.Second, true)
	if err == nil || !strings.Contains(err.Error(), "teardown failed") {
		t.Fatalf("close error = %v, want the closer's error", err)
	}
}
