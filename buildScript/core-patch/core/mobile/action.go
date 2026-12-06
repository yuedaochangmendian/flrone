// The Bettbox-style JSON action bus (ADR 0002, phase 1).
//
// The transport was already Bettbox-shaped — Dart_PostCObject_DL, a message
// port, one long-lived isolate — but every call had its own typed throne_*
// export. This file adds the missing protocol layer: one C entry point
// (`throne_invoke_action`, emitted in bridge_runtime.go) that unmarshals an
// Action, dispatches it through a registry, and answers with an ActionResult
// whose id echoes the request so Dart can correlate it with a Completer.
//
// The 424 typed exports are NOT removed. They are the handlers' implementation:
// a method below calls the same Go functions the typed ABI exposes. That keeps
// symbol_audit.py's three-way equality intact and avoids rewriting generated
// bindings.
//
// Method constants and the registry are checked against Dart's ActionMethod
// enum by tools/diagnostics/action_contract.py. Bettbox keeps those lists in
// sync only by convention and has a real drift on resetConnections; the audit
// is what stops us from copying that bug.

package mobile

import (
	"context"
	"encoding/json"
	"fmt"
	stdlog "log"
	"sort"
	"time"
)

// Method is the wire name of one action. It is a string so the JSON shape is
// self-describing and so the same name can be used on both sides of the C ABI.
type Method string

const (
	// actionVersionMethod is the phase-1 smoke test: it proves the bus can
	// round-trip an id, a handler and a result without touching a real config.
	actionVersionMethod Method = "actionVersion"
)

const (
	actionCodeSuccess = 0
	actionCodeError   = -1

	// actionDefaultDeadline matches the Dart action timeout. Go stops waiting at
	// the same instant the caller's Completer is cancelled, instead of finishing
	// a long build and posting to a dead port.
	actionDefaultDeadline = 30 * time.Second
)

// Action is one request. Id is echoed back verbatim; Method names the handler;
// Data is left as raw JSON so each handler decides its own payload shape.
type Action struct {
	Id     string          `json:"id"`
	Method Method          `json:"method"`
	Data   json.RawMessage `json:"data"`
	// DeadlineMs is optional. The Dart caller currently relies on the implicit
	// 30s budget; tests and future callers can shorten it. Values above the
	// default are capped so one caller cannot keep a worker indefinitely.
	DeadlineMs int64 `json:"deadlineMs,omitempty"`
}

func actionDeadline(action Action) time.Duration {
	if action.DeadlineMs <= 0 {
		return actionDefaultDeadline
	}
	deadline := time.Duration(action.DeadlineMs) * time.Millisecond
	if deadline > actionDefaultDeadline {
		return actionDefaultDeadline
	}
	return deadline
}

// ActionResult is the reply. Port is Go-only: it is the Dart reply port the
// result must be posted to, and is deliberately not serialized.
type ActionResult struct {
	Id     string `json:"id"`
	Method Method `json:"method"`
	Data   any    `json:"data"`
	Code   int    `json:"code"`
	Port   int64  `json:"-"`
}

// JSON marshals the reply. Kept as a method so the emitter and any future
// socket transport share one encoding (Bettbox's server.go does the same).
func (result ActionResult) JSON() ([]byte, error) {
	return json.Marshal(result)
}

type actionHandler func(json.RawMessage) (any, error)

// contextActionHandler is for the few long-running actions that can check a
// deadline while they work. The normal registry stays intact so the static
// action_contract scan keeps seeing every wire method exactly once.
type contextActionHandler func(context.Context, json.RawMessage) (any, error)

// actionHandlers is the dispatcher registry. Every Method constant that is a
// real request must appear here; action_contract.py enforces that.
var actionHandlers = map[Method]actionHandler{}

// contextActionHandlers overrides only the invocation path of a registered
// method; it never adds a new wire name.
var contextActionHandlers = map[Method]contextActionHandler{}

func registerContextHandler(method Method, handler contextActionHandler) {
	if _, ok := actionHandlers[method]; !ok {
		return
	}
	contextActionHandlers[method] = handler
}

// duplicateActionRegistrations records every wire method that was registered a
// second time. init order would decide which handler won; keeping the first is
// the safe choice (a later file must not silently steal a live method), but a
// duplicate is a programming error, so it is recorded instead of swallowed.
// The read-only `action_registry` host call reports the record, and
// TestNoDuplicateActionRegistrations fails the moment a real duplicate lands.
// Registration happens during package init, before any export or action can run,
// so the map needs no lock.
var duplicateActionRegistrations = map[Method]int{}

// registerHandler is register's testable core: it takes the registries so a
// unit test can prove duplicate handling without mutating the package globals
// (a probe Method constant in a _test.go file would fail action_contract's
// static scan).
func registerHandler(registry map[Method]actionHandler, duplicates map[Method]int, method Method, handler actionHandler) bool {
	if _, exists := registry[method]; exists {
		duplicates[method]++
		stdlog.Printf("[action] duplicate registration for %q ignored; keeping the first handler", method)
		return false
	}
	registry[method] = handler
	return true
}

// duplicateActionNames is the sorted wire-name list behind the read-only
// `action_registry` host-call diagnostics. It is empty in a healthy build;
// TestNoDuplicateActionRegistrations enforces that.
func duplicateActionNames() []string {
	names := make([]string, 0, len(duplicateActionRegistrations))
	for method := range duplicateActionRegistrations {
		names = append(names, string(method))
	}
	sort.Strings(names)
	return names
}

// register adds one handler. A duplicate is a programming error: keep the
// first registration and dispatchAction's unknown-method path stay unreachable,
// rather than panicking in init (a cgo boundary must never see a Go panic, even
// during package initialization). The duplicate is still recorded — see
// duplicateActionRegistrations — so the diagnostics and the regression test can
// see it.
func register(method Method, handler actionHandler) {
	registerHandler(actionHandlers, duplicateActionRegistrations, method, handler)
}

func init() {
	register(actionVersionMethod, handleActionVersion)
	// Phase 0/2: the debug-gated pprof capture. Inert unless the on-device
	// profile.enable marker exists — see profile_actions.go.
	register(diagnosticsProfileMethod, handleDiagnosticsProfile)
	// The same handler with the action deadline: a CPU capture stops sampling at
	// the deadline and removes its partial file instead of outliving the caller.
	registerContextHandler(diagnosticsProfileMethod, handleDiagnosticsProfileContext)
	// The proxies screen's in-place selector switch (groups_actions.go). It answers
	// a typed status instead of a bool: switched / not-found / not-a-selector /
	// not-running.
	register(groupsSelectMethod, handleGroupsSelect)
}

// handleActionVersion answers the protocol version and the kernel's own
// version string. It is the end-to-end proof in phase 1: a Dart invoke<T>
// sends an id, this handler runs, and the reply closes the matching Completer.
func handleActionVersion(_ json.RawMessage) (any, error) {
	return map[string]any{
		"protocol": 1,
		"core":     Version(),
	}, nil
}

// RunAction dispatches one action synchronously and answers its encoded
// ActionResult. It is the gobind face of the same registry `throne_invoke_action`
// feeds: the Dart path correlates by id and waits on a port, while a Kotlin
// caller has nowhere to post to and needs the answer back on its own thread.
//
// The Android side uses it for the one write it cannot do itself any more: the
// global route rules belong to the kernel, so callers save through
// `saveGlobalRules` instead of touching the documents directly.
//
// Encoded rather than a struct so the gobind surface stays one string in, one
// string out — adding a second method later does not change the AAR's Java shape.
func RunAction(actionJSON string) string {
	result := runActionWithContext(context.Background(), actionJSON)
	// One encoder for both faces (the message port and this gobind entry): an
	// unencodable handler value still answers a valid frame that echoes the
	// request id and method, so the caller can correlate it. The old hand-built
	// string dropped both and was not valid JSON whenever err.Error() carried a
	// quote or a backslash.
	return string(encodeActionResult(result))
}

// runActionSynchronously is RunAction without a caller-supplied context. It
// keeps the same panic fence the exported handlers use: a panic here crosses a
// gobind (JNI) boundary, which must not abort the process.
func runActionSynchronously(actionJSON string) ActionResult {
	return runActionWithContext(context.Background(), actionJSON)
}

// runActionWithContext is the one dispatch implementation shared by the gobind
// and message-port faces. Context-aware handlers receive the deadline; classic
// handlers keep their original signature and are called unchanged.
func runActionWithContext(parent context.Context, actionJSON string) (result ActionResult) {
	defer func() {
		if r := recover(); r != nil {
			result = ActionResult{Code: actionCodeError, Data: "panic: " + fmt.Sprint(r)}
		}
	}()
	if parent == nil {
		parent = context.Background()
	}
	var action Action
	if err := json.Unmarshal([]byte(actionJSON), &action); err != nil {
		return ActionResult{Code: actionCodeError, Data: err.Error()}
	}
	ctx, cancel := context.WithTimeout(parent, actionDeadline(action))
	defer cancel()
	result = ActionResult{Id: action.Id, Method: action.Method}
	handler, ok := actionHandlers[action.Method]
	if !ok {
		result.Code = actionCodeError
		result.Data = "unknown action method: " + string(action.Method)
		return result
	}
	if err := ctx.Err(); err != nil {
		result.Code = actionCodeError
		result.Data = "action deadline exceeded: " + err.Error()
		return result
	}
	var data any
	var err error
	if contextHandler, contextual := contextActionHandlers[action.Method]; contextual {
		data, err = contextHandler(ctx, action.Data)
	} else {
		data, err = handler(action.Data)
	}
	if err != nil {
		result.Code = actionCodeError
		result.Data = actionErrorData(err)
	} else {
		result.Code = actionCodeSuccess
		result.Data = data
	}
	return result
}

// --- phase 3a: the speed test ------------------------------------------------

// currentInstance is the box the actions measure through. The FFI driver builds
// it in Go, so the handle registry is the authority; the gobind path registers
// the same object from its constructor.
func currentInstance() (*Instance, error) {
	lastInstance.mu.Lock()
	inst := lastInstance.inst
	lastInstance.mu.Unlock()
	if inst == nil || !inst.running() {
		return nil, errInstanceNotRunning
	}
	return inst, nil
}

// speedTestInstance resolves the instance StartSpeedTest measures through.
//
// `current` is a bridge handle: the export reads it from the caller, and in ffiMode Kotlin
// has no handle to pass (the box lives on Dart's side of the process), so it sends 0. A
// direct type assertion on handleGet(0) was the defect: handleGet answers nil for an unknown
// handle, the assertion panics, guardExport turns the panic into an error message and the
// test never starts. The URL and IP entries already resolved their instance this way
// (startURLTestLive, startIPTestLive); this is the speed test's copy of it.
//
// A handle that resolves decides on its own, so `current != 0` keeps the old behaviour
// (prepareTestEnv refuses a dead instance for a TestCurrent request). Only when nothing
// resolved does TestCurrent fall back to the box this process runs — in ffiMode that is the
// only place the instance can come from. A probe request (TestCurrent false) still answers
// nil: StartSpeedTest builds a separate box from request.CoreConfig for it.
func speedTestInstance(current int64, request *TestRequest) (*Instance, error) {
	var inst *Instance
	if current != 0 {
		if value, ok := handleGet(current).(*Instance); ok {
			inst = value
		}
	}
	if inst != nil {
		return inst, nil
	}
	if request == nil || !request.TestCurrent {
		return nil, nil
	}
	return currentInstance()
}
