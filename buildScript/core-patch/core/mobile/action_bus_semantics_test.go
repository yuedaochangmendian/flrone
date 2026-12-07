package mobile

import (
	"context"
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestConfigBuildReplyUsesRequestDeferOverride(t *testing.T) {
	// The document says false; config.prepare consumed the consent and passes
	// true for this build. The reply must echo what the builder used.
	writeConfigBuildFixture(t, configBuildRouteChainProfiles,
		baseSettingsJSON(t, "1", nil), configBuildRouteChainRules)
	data, code := configBuildActionWire(t, `{"deferRuleSets":true}`)
	if code != actionCodeSuccess {
		t.Fatalf("configBuild code = %d", code)
	}
	_, deferRuleSets, _ := configBuildReplyDecode(t, data)
	if !deferRuleSets {
		t.Fatal("reply.deferRuleSets = false, want the request override true")
	}

	// Reverse drift: the document still says true, but the caller built with false.
	writeConfigBuildFixture(t, configBuildRouteChainProfiles,
		baseSettingsJSON(t, "1", map[string]string{"startWithoutRuleSets": "1"}),
		configBuildRouteChainRules)
	data, code = configBuildActionWire(t, `{"deferRuleSets":false}`)
	if code != actionCodeSuccess {
		t.Fatalf("configBuild code = %d", code)
	}
	_, deferRuleSets, _ = configBuildReplyDecode(t, data)
	if deferRuleSets {
		t.Fatal("reply.deferRuleSets = true, want the request override false")
	}
}

func TestRestoreRouteObjectDispatchesThroughTheBus(t *testing.T) {
	withRouteStore(t)
	payload := `{"route":{"rules":[{"action":"reject","network":"udp","port":[443]}],"final":"proxy"}}`
	answer := RunAction(`{"id":"restore-route","method":"restoreRouteObject","data":` + payload + `}`)
	var decoded ActionResult
	if err := json.Unmarshal([]byte(answer), &decoded); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, answer)
	}
	if decoded.Id != "restore-route" || decoded.Code != actionCodeSuccess {
		t.Fatalf("restore result = %#v", decoded)
	}
	reply, ok := decoded.Data.(map[string]any)
	if !ok || reply["version"] != float64(1) {
		t.Fatalf("restore reply = %#v", decoded.Data)
	}
	stored, revision, err := readRouteObject()
	if err != nil {
		t.Fatalf("read back: %v", err)
	}
	if revision != 1 || len(nativeRuleObjects(stored)) != 1 {
		t.Fatalf("stored route = %#v at revision %d", stored, revision)
	}
}

func TestActionDeadlineIsCapped(t *testing.T) {
	if got := actionDeadline(Action{}); got != actionDefaultDeadline {
		t.Fatalf("default deadline = %v, want %v", got, actionDefaultDeadline)
	}
	if got := actionDeadline(Action{DeadlineMs: 5}); got != 5*time.Millisecond {
		t.Fatalf("short deadline = %v, want 5ms", got)
	}
	if got := actionDeadline(Action{DeadlineMs: int64(actionDefaultDeadline / time.Millisecond * 2)}); got != actionDefaultDeadline {
		t.Fatalf("oversized deadline = %v, want cap %v", got, actionDefaultDeadline)
	}
}

func TestActionBusDeadlineReturnsErrorFrame(t *testing.T) {
	previous := actionHandlers[actionVersionMethod]
	release := make(chan struct{})
	finished := make(chan struct{})
	actionHandlers[actionVersionMethod] = func(json.RawMessage) (any, error) {
		defer close(finished)
		<-release
		return map[string]any{"late": true}, nil
	}
	defer func() { actionHandlers[actionVersionMethod] = previous }()

	action := Action{Id: "deadline", Method: actionVersionMethod, DeadlineMs: 5}
	result := executeActionWithContext(context.Background(), action,
		ActionResult{Id: action.Id, Method: action.Method, Port: -1})
	// The timed-out handler is still running; let it finish before the map is
	// restored so -race does not see a concurrent registry write.
	close(release)
	<-finished
	if result.Code != actionCodeError || !strings.Contains(anyString(result.Data), "deadline exceeded") {
		t.Fatalf("deadline result = %d / %v, want an error frame", result.Code, result.Data)
	}
}

func TestActionBusRecoversHandlerPanic(t *testing.T) {
	previous := actionHandlers[actionVersionMethod]
	actionHandlers[actionVersionMethod] = func(json.RawMessage) (any, error) {
		panic("boom")
	}
	defer func() { actionHandlers[actionVersionMethod] = previous }()

	result := executeActionWithContext(context.Background(),
		Action{Id: "panic", Method: actionVersionMethod},
		ActionResult{Id: "panic", Method: actionVersionMethod})
	if result.Code != actionCodeError || !strings.Contains(anyString(result.Data), "panic: boom") {
		t.Fatalf("panic result = %d / %v, want a recovered error frame", result.Code, result.Data)
	}
}

func TestActionBusConcurrencySlots(t *testing.T) {
	held := 0
	defer func() {
		for ; held > 0; held-- {
			releaseActionSlot()
		}
	}()
	for held < cap(actionSlots) {
		if !acquireActionSlot() {
			t.Fatalf("acquire failed after %d slots", held)
		}
		held++
	}
	if acquireActionSlot() {
		t.Fatal("the semaphore accepted one action beyond its limit")
	}
	releaseActionSlot()
	held--
	if !acquireActionSlot() {
		t.Fatal("a released slot was not reusable")
	}
	held++
}

func TestEncodeActionResultFallsBackOnMarshalError(t *testing.T) {
	encoded := encodeActionResult(ActionResult{
		Id: "bad", Method: actionVersionMethod, Code: actionCodeSuccess,
		Data: make(chan int),
	})
	var decoded struct {
		Id   string `json:"id"`
		Code int    `json:"code"`
		Data string `json:"data"`
	}
	if err := json.Unmarshal(encoded, &decoded); err != nil {
		t.Fatalf("fallback frame is not JSON: %s (%v)", encoded, err)
	}
	if decoded.Id != "bad" || decoded.Code != actionCodeError || !strings.Contains(decoded.Data, "encode action result") {
		t.Fatalf("fallback frame = %#v", decoded)
	}
}

func TestGuardProbeAsyncRecoversPanic(t *testing.T) {
	done := make(chan struct{})
	go func() {
		defer close(done)
		defer guardProbeAsync("unit test")
		panic("probe panic")
	}()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("the probe panic fence did not let the goroutine finish")
	}
}

func TestConfigBuildBudgetError(t *testing.T) {
	if err := configBuildBudgetError(nil); err != nil {
		t.Fatalf("nil context must not expire: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if err := configBuildBudgetError(ctx); err == nil || !strings.Contains(err.Error(), "budget exceeded") {
		t.Fatalf("cancelled context error = %v", err)
	}
}

func anyString(value any) string {
	if text, ok := value.(string); ok {
		return text
	}
	return ""
}
