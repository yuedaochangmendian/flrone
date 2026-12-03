// Polling test hub for the Kotlin host.
//
// The gomobile test entries took a Java handler object (URLTestHandler /
// IPTestHandler / SpeedTestHandler). The C ABI has no test callback slot, so
// this hub keeps the results in Go and the Kotlin side polls them:
//
//	start_url_test/start_ip_test/start_speed_test -> {"session": n}
//	poll_test {"session":n,"cursor":c} -> {"events":[...],"cursor":c2,"done":bool}
//	cancel_test -> StopTests(), then drop every session
//
// The events are the same fields the generated handlers carried, so the Kotlin
// runners only change transport. Sessions are removed once their done event has
// been drained. A session its consumer stopped polling (UI closed, engine went
// away) is reclaimed after hostTestSessionIdleTimeout, and cancel_test drops
// every session: without either, the events ring of an abandoned session stayed
// in memory until process exit.
package mobile

import (
	"encoding/json"
	"fmt"
	"sync"
	"time"
)

// hostTestSessionIdleTimeout bounds how long a session may go without a poll
// before the hub reclaims it. The Kotlin watcher polls every 100 ms while it
// owns a session, so this only catches an abandoned consumer. It is a var rather
// than a const so the reclaim test does not have to sleep.
var hostTestSessionIdleTimeout = 2 * time.Minute

type hostTestRequest struct {
	CoreConfig         string   `json:"coreConfig"`
	URL                string   `json:"url"`
	MaxConcurrency     int32    `json:"maxConcurrency"`
	TimeoutMs          int32    `json:"timeoutMs"`
	UseDefaultOutbound bool     `json:"useDefaultOutbound"`
	TestCurrent        bool     `json:"testCurrent"`
	TestDownload       bool     `json:"testDownload"`
	TestUpload         bool     `json:"testUpload"`
	SimpleDownload     bool     `json:"simpleDownload"`
	SimpleDownloadAddr string   `json:"simpleDownloadAddr"`
	OnlyCountry        bool     `json:"onlyCountry"`
	CountryConcurrency int32    `json:"countryConcurrency"`
	IPProvider         string   `json:"ipProvider"`
	ServiceChecks      string   `json:"serviceChecks"`
	SkipIPInfo         bool     `json:"skipIPInfo"`
	OutboundTags       []string `json:"outboundTags"`
	VPNEndpointTags    []string `json:"vpnEndpointTags"`
}

func (r hostTestRequest) build() *TestRequest {
	request := &TestRequest{
		CoreConfig:         r.CoreConfig,
		URL:                r.URL,
		MaxConcurrency:     r.MaxConcurrency,
		TimeoutMs:          r.TimeoutMs,
		UseDefaultOutbound: r.UseDefaultOutbound,
		TestCurrent:        r.TestCurrent,
		TestDownload:       r.TestDownload,
		TestUpload:         r.TestUpload,
		SimpleDownload:     r.SimpleDownload,
		SimpleDownloadAddr: r.SimpleDownloadAddr,
		OnlyCountry:        r.OnlyCountry,
		CountryConcurrency: r.CountryConcurrency,
		IPProvider:         r.IPProvider,
		ServiceChecks:      r.ServiceChecks,
		SkipIPInfo:         r.SkipIPInfo,
	}
	for _, tag := range r.OutboundTags {
		request.AddOutboundTag(tag)
	}
	for _, tag := range r.VPNEndpointTags {
		request.AddVPNEndpointTag(tag)
	}
	return request
}

type hostTestSession struct {
	mu     sync.Mutex
	events []map[string]any
	done   bool
	// lastPoll is the lease the reclaim sweep uses; guarded by mu. It is set at
	// creation and refreshed by every poll (a late poll revives a session
	// instead of losing to the sweep).
	lastPoll time.Time
}

func (s *hostTestSession) push(event map[string]any) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.events = append(s.events, event)
}

func (s *hostTestSession) finish() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.done = true
}

func (s *hostTestSession) touch(now time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.lastPoll = now
}

func (s *hostTestSession) idle(now time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.lastPoll.IsZero() && now.Sub(s.lastPoll) > hostTestSessionIdleTimeout
}

var hostTestSessions = struct {
	sync.Mutex
	next int64
	m    map[int64]*hostTestSession
}{m: make(map[int64]*hostTestSession)}

// sweepHostTestSessionsLocked drops sessions their consumer stopped polling.
// Callers hold hostTestSessions' lock; a session lock is taken below it, and no
// path takes them in the other order while holding the session lock.
func sweepHostTestSessionsLocked(now time.Time) {
	for id, session := range hostTestSessions.m {
		if session.idle(now) {
			delete(hostTestSessions.m, id)
		}
	}
}

// sweepHostTestSessions reclaims abandoned sessions while keeping keep, the
// session a poll is about: a late poll revives its own session instead of
// losing to the sweep.
func sweepHostTestSessions(now time.Time, keep int64) {
	hostTestSessions.Lock()
	defer hostTestSessions.Unlock()
	for id, session := range hostTestSessions.m {
		if id == keep {
			continue
		}
		if session.idle(now) {
			delete(hostTestSessions.m, id)
		}
	}
}

func newHostTestSession() (int64, *hostTestSession) {
	now := time.Now()
	hostTestSessions.Lock()
	defer hostTestSessions.Unlock()
	// Reclaiming here bounds the hub on the only path that creates sessions:
	// repeated start/poll cycles cannot accumulate abandoned event rings.
	sweepHostTestSessionsLocked(now)
	hostTestSessions.next++
	id := hostTestSessions.next
	session := &hostTestSession{lastPoll: now}
	hostTestSessions.m[id] = session
	return id, session
}

func getHostTestSession(id int64) (*hostTestSession, error) {
	hostTestSessions.Lock()
	defer hostTestSessions.Unlock()
	session := hostTestSessions.m[id]
	if session == nil {
		return nil, fmt.Errorf("unknown test session %d", id)
	}
	return session, nil
}

func dropHostTestSession(id int64) {
	hostTestSessions.Lock()
	defer hostTestSessions.Unlock()
	delete(hostTestSessions.m, id)
}

// dropAllHostTestSessions forgets every session. cancel_test calls it: a
// cancelled test's consumer may stop polling immediately, and retaining those
// rings until process exit was the leak GO-11 reported. A poll that races the
// drop answers "unknown test session", which CoreTest.watch already treats as
// the end of its session.
func dropAllHostTestSessions() {
	hostTestSessions.Lock()
	defer hostTestSessions.Unlock()
	hostTestSessions.m = make(map[int64]*hostTestSession)
}

type hostURLSink struct{ session *hostTestSession }

func (s hostURLSink) OnResult(tag string, latencyMs int32, err string) {
	s.session.push(map[string]any{"kind": "result", "tag": tag, "latencyMs": latencyMs, "error": err})
}
func (s hostURLSink) OnVPNStatus(tag string, connected bool, state string, err string) {
	s.session.push(map[string]any{"kind": "vpn", "tag": tag, "connected": connected, "state": state, "error": err})
}
func (s hostURLSink) OnDone() { s.session.finish() }

type hostIPSink struct{ session *hostTestSession }

func (s hostIPSink) OnResult(tag string, ip string, countryCode string, err string) {
	s.session.push(map[string]any{"kind": "result", "tag": tag, "ip": ip, "country": countryCode, "error": err})
}
func (s hostIPSink) OnDone() { s.session.finish() }

type hostSpeedSink struct{ session *hostTestSession }

func (s hostSpeedSink) OnResult(result *SpeedTestResult) {
	if result == nil {
		return
	}
	s.session.push(map[string]any{
		"kind": "result", "tag": result.Tag, "dlSpeed": result.DlSpeed,
		"ulSpeed": result.UlSpeed, "latency": result.Latency,
		"serverName": result.ServerName, "serverCountry": result.ServerCountry,
		"error": result.Error, "cancelled": result.Cancelled,
		"dlBytes": result.DlBytes, "ulBytes": result.UlBytes, "running": result.Running,
	})
}
func (s hostSpeedSink) OnDone() { s.session.finish() }

func startHostTest(kind string, params json.RawMessage) (any, error) {
	var request struct {
		Session int64           `json:"session"`
		Request hostTestRequest `json:"request"`
	}
	if err := decodeHostParams(params, &request); err != nil {
		return nil, err
	}
	sessionID := request.Session
	created := sessionID == 0
	var session *hostTestSession
	if created {
		sessionID, session = newHostTestSession()
	} else {
		var err error
		session, err = getHostTestSession(sessionID)
		if err != nil {
			return nil, err
		}
	}
	testRequest := request.Request.build()
	var err error
	switch kind {
	case "url":
		err = StartURLTest(nil, bridgePlatform, testRequest, hostURLSink{session})
	case "ip":
		err = StartIPTest(bridgePlatform, testRequest, hostIPSink{session})
	case "speed":
		err = StartSpeedTest(nil, bridgePlatform, testRequest, hostSpeedSink{session})
	default:
		err = fmt.Errorf("unknown test kind %s", kind)
	}
	if err != nil {
		session.finish()
		// A session minted for a start that never ran has no poller: drop it
		// instead of leaking it until process death. A caller-supplied session
		// stays so its owner can still observe the done event.
		if created {
			dropHostTestSession(sessionID)
		}
		return nil, err
	}
	return map[string]any{"session": sessionID}, nil
}

func pollHostTest(params json.RawMessage) (any, error) {
	var request struct {
		Session int64 `json:"session"`
		Cursor  int   `json:"cursor"`
	}
	if err := decodeHostParams(params, &request); err != nil {
		return nil, err
	}
	session, err := getHostTestSession(request.Session)
	if err != nil {
		return nil, err
	}
	now := time.Now()
	// A poll is the session's lease renewal. Touch before sweeping so a consumer
	// that was slow is revived by its own poll, not reclaimed out from under it.
	session.touch(now)
	sweepHostTestSessions(now, request.Session)
	session.mu.Lock()
	cursor := request.Cursor
	if cursor < 0 {
		cursor = 0
	}
	if cursor > len(session.events) {
		cursor = len(session.events)
	}
	events := append([]map[string]any(nil), session.events[cursor:]...)
	next := cursor + len(events)
	done := session.done
	finished := done && next == len(session.events)
	session.mu.Unlock()
	if finished {
		dropHostTestSession(request.Session)
	}
	return map[string]any{"events": events, "cursor": next, "done": done}, nil
}
