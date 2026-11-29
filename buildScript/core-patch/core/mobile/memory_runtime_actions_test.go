// Wire-shape and gate tests for the lifecycle memory actions (memoryMetrics /
// forceGc). They run without a box or a platform: ReadMemStats is runtime-wide
// and the purge request no-ops when the platform seam is absent, which is
// exactly the "missing platform must not fail the action" contract. The
// traffic-idle path needs a live traffic manager; the started-instance test
// covers the fail-closed branch (nil traffic = busy).
package mobile

import (
	"encoding/json"
	"testing"
)

func TestMemoryRuntimeActionsAreRegistered(t *testing.T) {
	for _, method := range []Method{memoryMetricsMethod, forceGcMethod} {
		if _, ok := actionHandlers[method]; !ok {
			t.Errorf("method %q is not registered", method)
		}
	}
}

func TestMemoryMetricsKeysAndTypes(t *testing.T) {
	result, err := handleMemoryMetrics(nil)
	if err != nil {
		t.Fatalf("handleMemoryMetrics: %v", err)
	}
	values, ok := result.(map[string]any)
	if !ok {
		t.Fatalf("result type = %T, want map[string]any", result)
	}
	for _, key := range []string{
		"heapAlloc", "heapInuse", "heapIdle", "heapReleased", "sys",
		"numGC", "goroutines", "activeConnections",
	} {
		value, ok := values[key]
		if !ok {
			t.Errorf("memoryMetrics is missing %q", key)
			continue
		}
		// numGC is a uint64; goroutines comes from runtime.NumGoroutine as an
		// int. Both must stay integral — the wire is "small JSON numbers".
		switch value.(type) {
		case uint64, int:
		default:
			t.Errorf("memoryMetrics[%q] type = %T, want an integer", key, value)
		}
	}
	if _, ok := values["instanceStarted"].(bool); !ok {
		t.Errorf("memoryMetrics[\"instanceStarted\"] type = %T, want bool",
			values["instanceStarted"])
	}
	if _, ok := values["instanceIdle"].(bool); !ok {
		t.Errorf("memoryMetrics[\"instanceIdle\"] type = %T, want bool",
			values["instanceIdle"])
	}
}

func TestMemoryMetricsIdleWithoutInstance(t *testing.T) {
	// No instance is registered in the test process, so the flag must read
	// false; that is the same fact forceGc's idleOnly gate decides from.
	result, err := handleMemoryMetrics(nil)
	if err != nil {
		t.Fatalf("handleMemoryMetrics: %v", err)
	}
	values := result.(map[string]any)
	if started, _ := values["instanceStarted"].(bool); started {
		t.Fatalf("instanceStarted = %v, want false with no registered instance", started)
	}
	// No instance is trivially idle; this is the fact idleOnly acts on.
	if idle, _ := values["instanceIdle"].(bool); !idle {
		t.Fatalf("instanceIdle = %v, want true with no registered instance", idle)
	}
}

func decodeIdleGc(t *testing.T, raw json.RawMessage) (map[string]any, error) {
	t.Helper()
	result, err := handleForceGc(raw)
	if err != nil {
		return nil, err
	}
	values, ok := result.(map[string]any)
	if !ok {
		t.Fatalf("result type = %T, want map[string]any", result)
	}
	return values, nil
}

func TestForceGcRunsWhenIdle(t *testing.T) {
	// No instance: idleOnly must still collect, and a missing payload defaults
	// to the light collection (the deliberate asymmetry with forceGC's
	// mandatory `full`).
	for _, raw := range []json.RawMessage{nil, []byte(``), []byte(`null`),
		[]byte(`{}`), []byte(`{"idleOnly":false}`), []byte(`{"idleOnly":true}`)} {
		values, err := decodeIdleGc(t, raw)
		if err != nil {
			t.Fatalf("payload %q: %v", raw, err)
		}
		if values["collected"] != true || values["idle"] != true {
			t.Errorf("payload %q: got collected=%v idle=%v, want true/true",
				raw, values["collected"], values["idle"])
		}
	}
}

func TestForceGcRefusesWhileInstanceStarted(t *testing.T) {
	withLastInstance(t, testInstance(nil))
	values, err := decodeIdleGc(t, []byte(`{"idleOnly":true}`))
	if err != nil {
		t.Fatalf("handleForceGc: %v", err)
	}
	if values["collected"] != false || values["idle"] != false {
		t.Errorf("idleOnly against a started box: got collected=%v idle=%v, want false/false",
			values["collected"], values["idle"])
	}
	// Without the flag the caller explicitly asked for a collection, so it
	// still runs even though the kernel is not idle.
	values, err = decodeIdleGc(t, []byte(`{}`))
	if err != nil {
		t.Fatalf("handleForceGc: %v", err)
	}
	if values["collected"] != true || values["idle"] != false {
		t.Errorf("no flag against a started box: got collected=%v idle=%v, want true/false",
			values["collected"], values["idle"])
	}
}

func TestForceGcRejectsMistypedIdleOnly(t *testing.T) {
	for _, raw := range []string{`{`, `{"idleOnly":"yes"}`, `{"idleOnly":1}`} {
		if _, err := handleForceGc([]byte(raw)); err == nil {
			t.Errorf("expected an error for %q", raw)
		}
	}
}

func TestForceGcWireRoundTrip(t *testing.T) {
	encoded := RunAction(`{"id":"gc-1","method":"forceGc","data":{"idleOnly":true}}`)
	var answer struct {
		ID   string          `json:"id"`
		Code int             `json:"code"`
		Data json.RawMessage `json:"data"`
	}
	if err := json.Unmarshal([]byte(encoded), &answer); err != nil {
		t.Fatalf("decode action result: %v (%s)", err, encoded)
	}
	if answer.ID != "gc-1" || answer.Code != actionCodeSuccess {
		t.Fatalf("result = %+v (%s), want id gc-1 code 0", answer, encoded)
	}
	var reply map[string]any
	if err := json.Unmarshal(answer.Data, &reply); err != nil {
		t.Fatalf("decode forceGc reply: %v (%s)", err, answer.Data)
	}
	if _, ok := reply["collected"]; !ok {
		t.Errorf("forceGc reply has no collected field (%s)", encoded)
	}
}
