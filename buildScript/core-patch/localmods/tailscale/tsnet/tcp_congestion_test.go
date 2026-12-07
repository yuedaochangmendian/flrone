package tsnet

import (
	"strings"
	"testing"
	"time"
)

func TestStartInvalidTCPCongestionControlClosesEngine(t *testing.T) {
	s := &Server{
		Dir:                          t.TempDir(),
		Hostname:                     "test-invalid-cc",
		Ephemeral:                    true,
		NetstackTCPCongestionControl: "invalid",
		Logf:                         func(string, ...any) {},
	}
	err := s.Start()
	if err == nil || !strings.Contains(err.Error(), "unknown congestion control") {
		t.Fatalf("Start() error = %v, want unknown congestion control", err)
	}
	eng := s.Sys().Engine.Get()
	if eng == nil {
		t.Fatal("expected userspace engine to be registered before netstack.Create failure")
	}
	select {
	case <-eng.Done():
	case <-time.After(5 * time.Second):
		t.Fatal("userspace engine was not closed after netstack.Create failure")
	}
}
