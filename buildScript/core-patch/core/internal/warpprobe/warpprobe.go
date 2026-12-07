// Package warpprobe used to handshake with WARP endpoints the way one profile's
// endpoint does, through probe handshakes the Throne fork added to the kernel's
// protocol/wireguard and protocol/warpmasque packages.
//
// The MiChongs xiaoba kernel has neither: WARP MASQUE does not exist there at all
// and its WireGuard outbound exposes no probe handshake. WARP target scanning is
// therefore disabled — the prober fails once, up front, with a message that says
// so, instead of silently reporting every reachable endpoint as dead.
package warpprobe

import (
	"context"
	"net/netip"
	"time"

	"github.com/sagernet/sing/common/control"
	E "github.com/sagernet/sing/common/exceptions"
)

// ErrUnsupported is what New and Probe answer with; the scan surfaces it as the
// WARP phase's error.
var ErrUnsupported = E.New("WARP endpoint scanning is unavailable: the MiChongs xiaoba kernel ships no WARP probe handshake (WARP MASQUE is not in this kernel and its WireGuard outbound exposes no probe)")

// Prober is kept only so the scan's WARP plan type still compiles; New never
// returns one.
type Prober struct{}

type Result struct {
	Sent     int
	Answered int
	// Of the answered handshakes.
	Median time.Duration
	// The first error other than a timeout, else the last timeout.
	Err error
}

// New always fails: this kernel cannot probe a WARP endpoint.
func New(ctx context.Context, configJSON string) (*Prober, error) {
	return nil, ErrUnsupported
}

// DefaultPort is the port a target without one is probed on (WARP's WireGuard port).
func (p *Prober) DefaultPort() uint16 {
	return 2408
}

// Probe reports the same error New does.
func (p *Prober) Probe(ctx context.Context, target netip.AddrPort, listenerControl control.Func, attempts int, timeout time.Duration) Result {
	return Result{Err: ErrUnsupported}
}

// WithServices is a no-op now that nothing decodes an endpoint, and is kept
// because the scan call sites pass a box context through it.
func WithServices(ctx, box context.Context) context.Context {
	return ctx
}
