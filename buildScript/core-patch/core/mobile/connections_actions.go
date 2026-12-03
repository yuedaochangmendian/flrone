// The action-bus surface of the core-side connection feed.
//
// `connectionsWatch` is the demand signal: the connections page asks for rows
// while it is on screen, and the traffic ledger asks for attribution while
// traffic statistics are on. The two feeds are independent, so a page close
// cannot stop the ledger and a ledger toggle cannot blank the page.
//
// A demand is a lease: the loop only stops when both feeds are off, when an
// opted-in lease (`leaseMs`) is not renewed before its deadline, or when event
// delivery itself proves the Dart consumer is gone. The last one matters most:
// the UI's Dart isolate sends no periodic renewal, so a destroyed engine leaves
// an "enabled" watch with no consumer. Every event post reports whether Dart
// accepted it; a run of failures means the receive port is dead, and the feed
// stops sampling instead of burning CPU for a consumer that no longer exists.
//
// `connectionsClose` and `connectionsCloseAll` replace the old loopback HTTP
// calls to the Clash API. They act on the same tracker rows the feed reports,
// so the list and the close button cannot disagree about which session is live.
package mobile

import (
	"encoding/json"
	stdlog "log"
	"reflect"
	"sync"
	"time"

	"github.com/gofrs/uuid/v5"
	E "github.com/sagernet/sing/common/exceptions"
)

const (
	connectionsWatchMethod    Method = "connectionsWatch"
	connectionsCloseMethod    Method = "connectionsClose"
	connectionsCloseAllMethod Method = "connectionsCloseAll"
)

const (
	// connectionsFeedFailedPostLimit is how many consecutive event posts to the
	// Dart port may fail before the feed declares its consumer gone. Three ticks
	// at the fastest feed interval is long enough to ride out a transient
	// restart handshake and short enough that an abandoned feed stops within a
	// few seconds once it has something to send.
	connectionsFeedFailedPostLimit = 3

	// An opted-in watch lease bounds how long a demand survives without a
	// renewal. The bounds keep a caller from leasing for milliseconds (a busy
	// loop) or forever (defeating the point).
	connectionsLeaseMin = 5 * time.Second
	connectionsLeaseMax = 30 * time.Minute
)

type connectionsWatchRequest struct {
	Feed       string `json:"feed"`
	Enabled    bool   `json:"enabled"`
	IntervalMs int64  `json:"intervalMs"`
	Details    bool   `json:"details"`
	// LeaseMs is optional. A consumer that can renew its demand can bound it:
	// the loop stops when the leased watch is not renewed before the deadline.
	// Zero means "no lease", which is what the current Dart client sends — it
	// has no renewal tick, and an unconditional timer would silently freeze a
	// healthy page. Consumer loss is still detected without a lease: every event
	// post reports delivery, and repeated failures stop the feed.
	LeaseMs int64 `json:"leaseMs,omitempty"`
}

// feedPostResult is one tick's delivery outcome. Skipped means the tick had
// nothing to send (an idle tunnel's rows are unchanged), which must not be read
// as either liveness or consumer loss.
type feedPostResult int

const (
	feedPostSkipped feedPostResult = iota
	feedPostDelivered
	feedPostFailed
)

func init() {
	register(connectionsWatchMethod, handleConnectionsWatch)
	register(connectionsCloseMethod, handleConnectionsClose)
	register(connectionsCloseAllMethod, handleConnectionsCloseAll)
}

type connectionsFeed struct {
	mu sync.Mutex

	rowsEnabled  bool
	rowsInterval time.Duration
	rowsRates    rateTracker
	lastRows     []map[string]any

	attrEnabled   bool
	attrInterval  time.Duration
	attrDetails   bool
	attrPrevious  map[string][2]int64
	attrEnabledAt time.Time
	attrSampledAt time.Time

	running bool
	stop    chan struct{}
	wake    chan struct{}
	current *Instance

	// failedPosts counts consecutive ticks whose event post failed; see
	// notePostResult. leaseUntil is the opted-in watch deadline; zero = none.
	failedPosts int
	leaseUntil  time.Time
}

var connectionFeed = &connectionsFeed{
	rowsInterval: connectionsRowsDefaultInterval,
	attrInterval: connectionsAttrDefaultInterval,
	wake:         make(chan struct{}, 1),
}

func handleConnectionsWatch(raw json.RawMessage) (any, error) {
	var request connectionsWatchRequest
	if len(raw) > 0 {
		if err := json.Unmarshal(raw, &request); err != nil {
			return nil, err
		}
	}
	return connectionFeed.update(request)
}

func (f *connectionsFeed) update(request connectionsWatchRequest) (any, error) {
	now := time.Now()
	f.mu.Lock()
	switch request.Feed {
	case "rows":
		if request.Enabled {
			// A (re)subscribe always gets a fresh snapshot: the new consumer has
			// no rows yet, and a UI engine restart must not inherit the previous
			// link's "unchanged, so not sent" state.
			f.rowsInterval = connectionInterval(request.IntervalMs, connectionsRowsDefaultInterval)
			f.rowsRates.reset()
			f.lastRows = nil
		} else {
			f.rowsRates.reset()
			f.lastRows = nil
		}
		f.rowsEnabled = request.Enabled
	case "attribution":
		if request.Enabled && !f.attrEnabled {
			f.attrPrevious = make(map[string][2]int64)
			f.attrEnabledAt = now
			f.attrSampledAt = time.Time{}
			f.attrInterval = connectionInterval(request.IntervalMs, connectionsAttrDefaultInterval)
			f.attrDetails = request.Details
		} else if request.Enabled {
			if request.IntervalMs > 0 {
				f.attrInterval = connectionInterval(request.IntervalMs, connectionsAttrDefaultInterval)
			}
			f.attrDetails = request.Details
		}
		f.attrEnabled = request.Enabled
		if !request.Enabled {
			f.attrPrevious = nil
			f.attrSampledAt = time.Time{}
		}
	default:
		f.mu.Unlock()
		return nil, E.New("connectionsWatch: unknown feed ", request.Feed)
	}
	// A lease is renewed by any enabled watch that carries one. It bounds an
	// abandoned consumer only when that consumer opted in: the current Dart
	// client has no renewal tick and sends no leaseMs, so consumer loss is
	// detected from failed event posts instead (see notePostResult).
	if request.LeaseMs > 0 {
		f.leaseUntil = now.Add(connectionLease(request.LeaseMs))
	}
	running := f.rowsEnabled || f.attrEnabled
	if running && !f.running {
		f.running = true
		f.failedPosts = 0
		f.stop = make(chan struct{})
		go f.loop(f.stop)
	} else if !running && f.running {
		f.stopLocked()
	}
	state := f.stateLocked()
	f.mu.Unlock()
	f.signal()
	return state, nil
}

// stopLocked tears the running loop down and clears both demands, the lease and
// the sampling baselines. It is called with f.mu held by the last watch going
// off, by an expired lease, and by the failed-post watchdog. Closing f.stop from
// the loop goroutine itself is safe: the caller returns from the loop right
// after this call.
func (f *connectionsFeed) stopLocked() {
	if !f.running {
		return
	}
	f.running = false
	f.rowsEnabled = false
	f.attrEnabled = false
	f.rowsRates.reset()
	f.lastRows = nil
	f.attrPrevious = nil
	f.attrSampledAt = time.Time{}
	f.failedPosts = 0
	f.leaseUntil = time.Time{}
	f.current = nil
	if f.stop != nil {
		close(f.stop)
		f.stop = nil
	}
}

// connectionLease is the clamped lease duration for one watch. The bounds keep
// a caller from spinning the loop with a sub-second lease or defeating the
// mechanism with an effectively permanent one.
func connectionLease(requestedMs int64) time.Duration {
	lease := time.Duration(requestedMs) * time.Millisecond
	if lease < connectionsLeaseMin {
		return connectionsLeaseMin
	}
	if lease > connectionsLeaseMax {
		return connectionsLeaseMax
	}
	return lease
}

// expireLease stops the feed when an opted-in lease deadline has passed. It
// returns true when the stop happened, so the loop can exit.
func (f *connectionsFeed) expireLease(now time.Time) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.leaseUntil.IsZero() || now.Before(f.leaseUntil) {
		return false
	}
	f.stopLocked()
	return true
}

// leaseWait reports how long the loop may sleep before the next lease check.
// A leased deadline in the past yields 0, true so the loop re-checks expiry
// immediately instead of sleeping through it.
func (f *connectionsFeed) leaseWait(now time.Time) (time.Duration, bool) {
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.leaseUntil.IsZero() {
		return 0, false
	}
	remaining := f.leaseUntil.Sub(now)
	if remaining < 0 {
		remaining = 0
	}
	return remaining, true
}

// notePostResult advances the failed-post watchdog. A delivered event resets it;
// a failure increments it, and a run of failures means the Dart receive port is
// gone (the engine restarted or died without sending enabled=false). The feed
// then stops instead of sampling forever for nobody. A skipped tick leaves the
// count alone: an idle tunnel legitimately sends nothing.
func (f *connectionsFeed) notePostResult(result feedPostResult) bool {
	f.mu.Lock()
	defer f.mu.Unlock()
	if !f.running {
		return false
	}
	switch result {
	case feedPostDelivered:
		f.failedPosts = 0
	case feedPostFailed:
		f.failedPosts++
		if f.failedPosts >= connectionsFeedFailedPostLimit {
			f.stopLocked()
			return true
		}
	}
	return false
}

func (f *connectionsFeed) stateLocked() map[string]any {
	return map[string]any{
		"rows":                  f.rowsEnabled,
		"rowsIntervalMs":        durationMillis(f.rowsInterval),
		"attribution":           f.attrEnabled,
		"attributionIntervalMs": durationMillis(f.attrInterval),
		"details":               f.attrDetails,
	}
}

func (f *connectionsFeed) signal() {
	select {
	case f.wake <- struct{}{}:
	default:
	}
}

func (f *connectionsFeed) nextInterval() time.Duration {
	f.mu.Lock()
	defer f.mu.Unlock()
	var interval time.Duration
	if f.rowsEnabled {
		interval = f.rowsInterval
	}
	if f.attrEnabled && (interval == 0 || f.attrInterval < interval) {
		interval = f.attrInterval
	}
	return interval
}

func (f *connectionsFeed) loop(stop <-chan struct{}) {
	immediate := true
	for {
		if f.expireLease(time.Now()) {
			stdlog.Printf("[connections] watch lease expired; stopped sampling")
			return
		}
		interval := f.nextInterval()
		// An opted-in lease may expire before the next feed tick; wake for it so
		// the loop can stop on time instead of sampling through the deadline.
		if wait, leased := f.leaseWait(time.Now()); leased {
			if wait == 0 {
				// The deadline passed between the two reads above; the top of
				// the loop re-checks it and stops the feed.
				continue
			}
			if interval <= 0 || wait < interval {
				interval = wait
			}
		}
		fireNow := immediate
		immediate = false
		if interval <= 0 && !fireNow {
			// Both feeds were turned off between the wake and this read; the
			// update that did it closes stop, so this branch is only the
			// narrow race window. Wait for either signal instead of spinning.
			select {
			case <-stop:
				return
			case <-f.wake:
				immediate = true
			}
			continue
		}
		if fireNow {
			interval = 0
		}
		timer := time.NewTimer(interval)
		select {
		case <-stop:
			timer.Stop()
			return
		case <-f.wake:
			timer.Stop()
			immediate = true
		case <-timer.C:
			if f.expireLease(time.Now()) {
				stdlog.Printf("[connections] watch lease expired; stopped sampling")
				return
			}
			if result := f.tick(time.Now()); result != feedPostSkipped && f.notePostResult(result) {
				stdlog.Printf("[connections] feed stopped: %d consecutive event posts failed; the Dart consumer is gone", connectionsFeedFailedPostLimit)
				return
			}
		}
	}
}

func (f *connectionsFeed) tick(now time.Time) feedPostResult {
	defer func() { _ = recover() }()
	instance, err := currentInstance()
	if err != nil || instance == nil || instance.traffic == nil {
		f.mu.Lock()
		if f.current != nil {
			f.current = nil
			f.rowsRates.reset()
			f.attrPrevious = nil
			f.attrSampledAt = time.Time{}
		}
		f.mu.Unlock()
		return feedPostSkipped
	}

	f.mu.Lock()
	if instance != f.current {
		f.current = instance
		f.rowsRates.reset()
		f.lastRows = nil
		f.attrPrevious = make(map[string][2]int64)
		f.attrSampledAt = time.Time{}
		f.attrEnabledAt = now
	}
	rowsDue := f.rowsEnabled && (f.rowsRates.at.IsZero() || now.Sub(f.rowsRates.at)+50*time.Millisecond >= f.rowsInterval)
	attrDue := f.attrEnabled && (f.attrSampledAt.IsZero() || now.Sub(f.attrSampledAt)+50*time.Millisecond >= f.attrInterval)
	details := f.attrDetails
	attrEnabledAt := f.attrEnabledAt
	f.mu.Unlock()

	if !rowsDue && !attrDue {
		return feedPostSkipped
	}
	live := sampleConnections(instance.traffic.Connections())
	closed := sampleConnections(instance.traffic.ClosedConnections())

	result := feedPostSkipped
	if rowsDue {
		if got := f.publishRows(live, closed, now); got != feedPostSkipped {
			result = got
		}
	}
	if attrDue {
		switch got := f.publishAttribution(live, closed, now, attrEnabledAt, details); got {
		case feedPostFailed:
			result = feedPostFailed
		case feedPostDelivered:
			if result == feedPostSkipped {
				result = feedPostDelivered
			}
		}
	}
	return result
}

// sendFeedEvent posts one feed event and reports whether Dart accepted it. The
// generic sendEvent lives in the bindgen-generated bridge_runtime.go and drops
// the post result; the feed needs that result to notice a dead consumer. The
// envelope is the same {"method","data"} shape sendEvent emits. A -1 port means
// no Dart consumer is attached at all; the feed's only consumers live on the
// Dart side, so that is a delivery failure too (the watchdog stops the feed).
func sendFeedEvent(method string, data any) bool {
	bridgeMu.Lock()
	port := messagePort
	bridgeMu.Unlock()
	if port < 0 {
		return false
	}
	msg, err := json.Marshal(map[string]any{"method": method, "data": data})
	if err != nil {
		stdlog.Printf("[event] encode %s: %v", method, err)
		return false
	}
	return sendToPort(port, string(msg))
}

// emitConnectionsRows is the seam a test swaps to observe the unchanged-row
// suppression without a message port. The bool reports whether Dart accepted the
// event (see feedPostResult).
var emitConnectionsRows = func(rows []map[string]any) bool {
	return sendFeedEvent("connections", rows)
}

// emitTrafficDeltas is the attribution counterpart of emitConnectionsRows; the
// two feeds share the failed-post watchdog but not their payload shapes.
var emitTrafficDeltas = func(payload map[string]any) bool {
	return sendFeedEvent("trafficDeltas", payload)
}

func (f *connectionsFeed) publishRows(live, closed []connectionSample, now time.Time) feedPostResult {
	f.mu.Lock()
	if !f.rowsEnabled {
		f.mu.Unlock()
		return feedPostSkipped
	}
	rates := f.rowsRates.rates(live, now)
	rows := connectionRows(live, closed, rates)
	// An idle tunnel's rows are identical tick after tick; the page should not
	// be rebuilt (nor the IPC payload sent) until something moved.
	changed := !reflect.DeepEqual(rows, f.lastRows)
	f.mu.Unlock()
	if !changed {
		return feedPostSkipped
	}
	if !emitConnectionsRows(rows) {
		// Not recorded as sent: the next tick retries the same rows instead of
		// leaving a reconnected consumer behind until the page toggles again.
		return feedPostFailed
	}
	f.mu.Lock()
	if f.rowsEnabled {
		f.lastRows = rows
	}
	f.mu.Unlock()
	return feedPostDelivered
}

// publishAttribution emits one attribution delta. The baseline is committed only
// after Dart accepted the event: a failed post leaves the previous counters in
// place, so the next tick reports the same interval instead of dropping it.
func (f *connectionsFeed) publishAttribution(live, closed []connectionSample, now time.Time, enabledAt time.Time, details bool) feedPostResult {
	f.mu.Lock()
	if !f.attrEnabled {
		f.mu.Unlock()
		return feedPostSkipped
	}
	// connectionAttribution mutates its baseline map; work on a copy so the
	// committed baseline only moves with a delivered event.
	baseline := cloneAttribution(f.attrPrevious)
	f.mu.Unlock()

	payload, next := connectionAttribution(live, closed, baseline, enabledAt, details)
	if payload == nil {
		// Nothing moved, but first sightings/pruned ids are accumulator state:
		// commit them so the next real delta is computed from the right baseline.
		f.mu.Lock()
		if f.attrEnabled {
			f.attrPrevious = next
			f.attrSampledAt = now
		}
		f.mu.Unlock()
		return feedPostSkipped
	}
	if !emitTrafficDeltas(payload) {
		return feedPostFailed
	}
	f.mu.Lock()
	if f.attrEnabled {
		f.attrPrevious = next
		f.attrSampledAt = now
	}
	f.mu.Unlock()
	return feedPostDelivered
}

func handleConnectionsClose(raw json.RawMessage) (any, error) {
	var request struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(raw, &request); err != nil {
		return nil, err
	}
	if request.ID == "" {
		return nil, E.New("connectionsClose: missing id")
	}
	instance, err := currentInstance()
	if err != nil {
		return nil, err
	}
	if instance.traffic == nil {
		return nil, E.New("connectionsClose: connection tracking is not available")
	}
	id, err := uuid.FromString(request.ID)
	if err != nil {
		return nil, E.New("connectionsClose: invalid id: ", err)
	}
	if tracker := instance.traffic.Connection(id); tracker != nil {
		if err := tracker.Close(); err != nil {
			return nil, err
		}
	}
	return true, nil
}

func handleConnectionsCloseAll(_ json.RawMessage) (any, error) {
	instance, err := currentInstance()
	if err != nil {
		return nil, err
	}
	if instance.traffic == nil {
		return nil, E.New("connectionsCloseAll: connection tracking is not available")
	}
	instance.traffic.CloseAllConnections()
	// The Clash API's DELETE /connections also resets the network manager; the
	// page's "close all" has always meant both, so keep that behaviour.
	instance.ResetNetwork()
	return true, nil
}
