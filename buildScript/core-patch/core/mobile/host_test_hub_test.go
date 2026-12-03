package mobile

import (
	"encoding/json"
	"strconv"
	"testing"
	"time"
)

// resetHostTestHub isolates one test: the session hub is process-global and the
// production code itself is the only writer outside these tests.
func resetHostTestHub(t *testing.T) {
	t.Helper()
	hostTestSessions.Lock()
	hostTestSessions.m = make(map[int64]*hostTestSession)
	hostTestSessions.next = 0
	hostTestSessions.Unlock()
	t.Cleanup(func() {
		hostTestSessions.Lock()
		hostTestSessions.m = make(map[int64]*hostTestSession)
		hostTestSessions.next = 0
		hostTestSessions.Unlock()
	})
}

// GO-11: a session its consumer stopped polling must not retain its event ring
// until process exit. Creating the next session runs the reclaim sweep.
func TestHostTestSessionSweepReclaimsAbandonedSession(t *testing.T) {
	resetHostTestHub(t)
	previous := hostTestSessionIdleTimeout
	hostTestSessionIdleTimeout = time.Minute
	t.Cleanup(func() { hostTestSessionIdleTimeout = previous })

	abandonedID, abandoned := newHostTestSession()
	abandoned.mu.Lock()
	abandoned.lastPoll = time.Now().Add(-2 * time.Minute)
	abandoned.mu.Unlock()

	freshID, _ := newHostTestSession()
	if _, err := getHostTestSession(abandonedID); err == nil {
		t.Fatal("abandoned session survived the reclaim sweep")
	}
	if _, err := getHostTestSession(freshID); err != nil {
		t.Fatalf("fresh session was reclaimed: %v", err)
	}
}

// A late poll renews its own session before the sweep runs, so a slow consumer
// revives instead of losing its events to the reclaim.
func TestHostTestSessionPollRenewsItsLease(t *testing.T) {
	resetHostTestHub(t)
	previous := hostTestSessionIdleTimeout
	hostTestSessionIdleTimeout = time.Minute
	t.Cleanup(func() { hostTestSessionIdleTimeout = previous })

	id, session := newHostTestSession()
	session.mu.Lock()
	session.lastPoll = time.Now().Add(-2 * time.Minute)
	session.mu.Unlock()

	payload := json.RawMessage(`{"session":` + strconv.FormatInt(id, 10) + `}`)
	answer, err := pollHostTest(payload)
	if err != nil {
		t.Fatalf("poll: %v", err)
	}
	if done, _ := answer.(map[string]any)["done"].(bool); done {
		t.Fatalf("a fresh session answered done: %+v", answer)
	}
	if _, err := getHostTestSession(id); err != nil {
		t.Fatalf("polled session was reclaimed: %v", err)
	}
	// The poll's touch is what keeps it through the next sweep.
	sweepHostTestSessions(time.Now(), 0)
	if _, err := getHostTestSession(id); err != nil {
		t.Fatalf("renewed session did not survive the next sweep: %v", err)
	}
}

// cancel_test is the explicit "no consumer left" signal: it stops the tests and
// drops the sessions instead of waiting for a poll that may never come.
func TestCancelTestDropsHostTestSessions(t *testing.T) {
	resetHostTestHub(t)
	first, _ := newHostTestSession()
	second, _ := newHostTestSession()
	if _, err := dispatchHostCall("cancel_test", nil); err != nil {
		t.Fatalf("cancel_test: %v", err)
	}
	for _, id := range []int64{first, second} {
		if _, err := getHostTestSession(id); err == nil {
			t.Fatalf("cancel_test kept session %d", id)
		}
	}
}

// A session minted for a start that never ran has no poller; it must be dropped
// (the existing behaviour this test pins while GO-11 adds the other reclaims).
func TestStartHostTestFailureDropsMintedSession(t *testing.T) {
	resetHostTestHub(t)
	if _, err := startHostTest("url", json.RawMessage(`{"request":{}}`)); err == nil {
		t.Fatal("an empty test request started a session")
	}
	hostTestSessions.Lock()
	live := len(hostTestSessions.m)
	hostTestSessions.Unlock()
	if live != 0 {
		t.Fatalf("failed start leaked %d session(s)", live)
	}
}
