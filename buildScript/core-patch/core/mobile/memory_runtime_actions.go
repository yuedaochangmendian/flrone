// The lifecycle-side memory actions on the Bettbox-style JSON bus.
//
// memory_actions.go already serves the display panel (runtimeMemory/forceGC);
// this file adds the pair the *lifecycle* trim needs, with a different wire
// shape and contract:
//
//	memoryMetrics {}                    -> {"heapAlloc":N,"heapInuse":N,
//	                                       "heapIdle":N,"heapReleased":N,
//	                                       "sys":N,"numGC":N,"goroutines":N,
//	                                       "instanceStarted":true|false,
//	                                       "instanceIdle":true|false,
//	                                       "activeConnections":N}
//	forceGc      {"idleOnly":true|false} -> {"collected":true|false,"idle":true|false}
//
// Unlike forceGC (whose `full` flag is mandatory), forceGc's idleOnly is
// optional and defaults to false. The asymmetry is deliberate: a missing flag
// here degrades to the *light* runtime.GC, not the expensive FreeOSMemory, so
// the "default-full API trap" the sibling guards against cannot happen.
//
// After a collection that actually ran, the handler asks the platform to purge
// the C allocator's freed pages (platform_request "purge_memory" ->
// mallopt(M_PURGE) on Android). Best effort: a missing platform (desktop, the
// test hub, a no-ABI shim build) answers "" and must never fail the action.
package mobile

import (
	"encoding/json"
	"fmt"
	"runtime"
	"time"
)

const (
	memoryMetricsMethod Method = "memoryMetrics"
	forceGcMethod       Method = "forceGc"
)

func init() {
	register(memoryMetricsMethod, handleMemoryMetrics)
	register(forceGcMethod, handleForceGc)
}

// The idle gate follows Bettbox's semantics: a started box is still idle when
// it is not moving traffic. "No instance" is trivially idle; a box with no
// live connections is idle immediately; otherwise sample the cumulative
// counters for one second and treat >1 MB as busy. A nil traffic manager is
// treated as busy (fail closed) so a half-built instance is never collected.
const (
	memoryIdleSample = time.Second
	memoryIdleBytes  = int64(1024 * 1024)
)

// instanceIdleState answers {started, idle, activeConnections} from the same
// currentInstance authority as every other action.
func instanceIdleState() (started, idle bool, activeConnections int) {
	inst, err := currentInstance()
	if err != nil || inst == nil {
		return false, true, 0
	}
	started = true
	if inst.traffic == nil {
		return true, false, 0
	}
	activeConnections = inst.traffic.ConnectionsLen()
	if activeConnections == 0 {
		return true, true, 0
	}
	beforeUp, beforeDown := inst.traffic.Total()
	time.Sleep(memoryIdleSample)
	afterUp, afterDown := inst.traffic.Total()
	delta := (afterUp - beforeUp) + (afterDown - beforeDown)
	return true, delta <= memoryIdleBytes, activeConnections
}

// handleMemoryMetrics reports the raw MemStats fields the lifecycle trim
// records, plus the started/idle/connection facts forceGc's gate is decided
// from. Works with no running instance and no platform.
func handleMemoryMetrics(_ json.RawMessage) (any, error) {
	var stats runtime.MemStats
	runtime.ReadMemStats(&stats)
	started, idle, activeConnections := instanceIdleState()
	return map[string]any{
		"heapAlloc":         stats.HeapAlloc,
		"heapInuse":         stats.HeapInuse,
		"heapIdle":          stats.HeapIdle,
		"heapReleased":      stats.HeapReleased,
		"sys":               stats.Sys,
		"numGC":             uint64(stats.NumGC),
		"goroutines":        runtime.NumGoroutine(),
		"instanceStarted":   started,
		"instanceIdle":      idle,
		"activeConnections": activeConnections,
	}, nil
}

// handleForceGc runs one light collection. With idleOnly the collection (and
// the purge that follows it) is refused while the box is moving traffic: a
// busy box allocates continuously, so a mid-run GC would only add a
// stop-the-world pause without returning anything. A connected but quiet box
// is idle, which is the case this trim exists for. The reply says which of the
// two happened.
func handleForceGc(raw json.RawMessage) (any, error) {
	idleOnly := false
	if len(raw) != 0 && string(raw) != "null" {
		var request struct {
			IdleOnly *bool `json:"idleOnly"`
		}
		if err := json.Unmarshal(raw, &request); err != nil {
			return nil, fmt.Errorf("forceGc: parse payload: %w", err)
		}
		if request.IdleOnly != nil {
			idleOnly = *request.IdleOnly
		}
	}
	_, idle, _ := instanceIdleState()
	collected := false
	if !idleOnly || idle {
		// Same lock as memory_actions.go: a lifecycle trim must not interleave
		// with the deferred releases in instance.go.
		gcMu.Lock()
		runtime.GC()
		gcMu.Unlock()
		collected = true
		requestNativePurge()
	}
	return map[string]any{"collected": collected, "idle": idle}, nil
}

// requestNativePurge asks the host to trim the C allocator after a GC. It
// crosses the platform_request seam, which is absent on desktop and in the
// test hub — there the answer is "" and this is a plain no-op. The recover
// fence is the "best effort" promise: no platform misbehaviour may fail the
// action whose collection already succeeded.
func requestNativePurge() {
	defer func() { recover() }()
	platformRequest("purge_memory", nil)
}
