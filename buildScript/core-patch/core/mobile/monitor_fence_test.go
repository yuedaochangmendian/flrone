package mobile

import (
	"testing"
	"time"

	"github.com/sagernet/sing-box/adapter"
)

type panicUpdateNetworkManager struct{ adapter.NetworkManager }

func (panicUpdateNetworkManager) UpdateInterfaces() error {
	panic("platform interface update panicked")
}

type countingUpdateNetworkManager struct {
	adapter.NetworkManager
	calls int
}

func (m *countingUpdateNetworkManager) UpdateInterfaces() error { m.calls++; return nil }

func newMonitorForTest(manager adapter.NetworkManager) *platformDefaultInterfaceMonitor {
	m := &platformDefaultInterfaceMonitor{platformInterfaceWrapper: &platformInterfaceWrapper{}}
	m.networkManager = manager
	return m
}

// A panic while the platform refreshes its interface list must not abort the
// process (an unrecovered goroutine panic) or leave the JNI caller waiting on
// the completion channel forever.
func TestUpdateDefaultInterfaceSurvivesPanic(t *testing.T) {
	m := newMonitorForTest(panicUpdateNetworkManager{})
	done := make(chan struct{})
	go func() {
		m.UpdateDefaultInterface("wlan0", 3, false, false)
		close(done)
	}()
	select {
	case <-done:
	case <-time.After(2 * time.Second):
		t.Fatal("UpdateDefaultInterface blocked after UpdateInterfaces panicked")
	}
}

func TestUpdateDefaultInterfaceAppliesExpensiveState(t *testing.T) {
	manager := &countingUpdateNetworkManager{}
	m := newMonitorForTest(manager)
	m.UpdateDefaultInterface("wlan0", -1, true, true)
	if manager.calls != 1 {
		t.Fatalf("UpdateInterfaces calls = %d, want 1", manager.calls)
	}
	if !m.isExpensive || !m.isConstrained {
		t.Fatalf("expensive/constrained = %v/%v, want true/true", m.isExpensive, m.isConstrained)
	}
}
