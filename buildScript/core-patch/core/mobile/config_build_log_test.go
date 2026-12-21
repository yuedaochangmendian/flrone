// Focused tests for the one-line build log.
package mobile

import (
	"fmt"
	"reflect"
	"regexp"
	"strings"
	"testing"
	"time"
)

func TestConfigBuildLogsOneLineOnSuccess(t *testing.T) {
	writeConfigBuildFixture(t, configBuildRouteChainProfiles,
		baseSettingsJSON(t, "1", nil), configBuildRouteChainRules)

	// Install a sink directly on the pump: push is synchronous, so the line is
	// visible as soon as the handler returns (no goroutine to race with).
	pump.access.Lock()
	previousSink := pump.sink
	pump.sink = configCollectSink{}
	pump.access.Unlock()
	t.Cleanup(func() {
		pump.access.Lock()
		pump.sink = previousSink
		pump.access.Unlock()
	})

	data, code := configBuildActionWire(t, `{}`)
	if code != actionCodeSuccess {
		t.Fatalf("action code = %d", code)
	}
	coreConfig, _, involved := configBuildReplyDecode(t, data)
	pump.access.Lock()
	entries := append([]logEntry(nil), pump.pending...)
	pump.pending = nil
	pump.access.Unlock()
	if len(entries) != 1 {
		t.Fatalf("pump entries = %d, want 1: %v", len(entries), entries)
	}
	entry := entries[0]
	if entry.level != LogLevelInfo {
		t.Fatalf("log level = %d, want info (%d)", entry.level, LogLevelInfo)
	}
	prefix := fmt.Sprintf("config.build: profile=1 bytes=%d involved=%d defer=false took=",
		len(coreConfig), len(involved))
	if !strings.HasPrefix(entry.message, prefix) {
		t.Fatalf("log message = %q, want prefix %q", entry.message, prefix)
	}
	if strings.ContainsAny(entry.message[len(prefix):], "\n\r") || strings.Contains(entry.message[len(prefix):], " ") {
		t.Fatalf("took field is not a single scalar: %q", entry.message[len(prefix):])
	}
	if strings.Contains(entry.message, coreConfig) {
		t.Fatal("log message leaked the config body")
	}
}

type configCollectSink struct{}

func (configCollectSink) Write(int32, string) {}

func TestConfigBuildLogLineShape(t *testing.T) {
	line := configBuildLogLine(42, configBuildOutcome{coreConfig: strings.Repeat("x", 123)},
		[]int64{42, 7}, true, 1500*time.Microsecond)
	pattern := `^config\.build: profile=42 bytes=123 involved=2 defer=true took=1\.5ms$`
	if !regexp.MustCompile(pattern).MatchString(line) {
		t.Fatalf("log line = %q, want pattern %s", line, pattern)
	}
	if strings.ContainsAny(line, "\n\r") {
		t.Fatal("log line must be one line")
	}

	falseLine := configBuildLogLine(1, configBuildOutcome{}, nil, false, 250*time.Nanosecond)
	if want := "config.build: profile=1 bytes=0 involved=0 defer=false took=1µs"; falseLine != want {
		t.Fatalf("log line = %q, want %q", falseLine, want)
	}
	// Every field is a scalar: the config body and any credential must never
	// appear in the line, even with an "x" body that would be easy to leak.
	if strings.Contains(line, strings.Repeat("x", 123)) {
		t.Fatal("log line leaked the config body")
	}
	if !reflect.DeepEqual(strings.Fields(line)[:1], []string{"config.build:"}) {
		t.Fatalf("log line prefix = %q", strings.Fields(line)[:1])
	}
}
