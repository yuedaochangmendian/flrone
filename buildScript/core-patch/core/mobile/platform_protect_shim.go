package mobile

// The socket protector upstream Throne's mobile/scan.go and mobile/warp.go reach
// for. Upstream defined it in mobile/xray.go; this fork has no Xray runtime, so
// the surface those files use is implemented directly on PlatformInterface
// (VpnService.protect). It is load-bearing for every start, not a compat layer.

import (
	"sync/atomic"
	"syscall"
)

// The last running Instance; upstream scan/warp use it to reach the live box.
var activeInstance atomic.Pointer[Instance]

var activePlatform atomic.Pointer[shimPlatform]

// shimInstallSeq hands every install a fresh generation. releaseShimProtector
// compares generations, not the platform value: throne_Mobile_newInstance always
// passes the singleton `bridgePlatform`, so two installs share one
// PlatformInterface and an identity comparison cannot tell a stale Close apart
// from the install it must not clear.
var shimInstallSeq atomic.Uint64

type shimPlatform struct {
	platform   PlatformInterface
	enabled    bool
	generation uint64
}

// installShimProtector publishes the platform scan/warp dials protect through.
// NewInstance installs it only after a successful box.New — a failed load has
// nothing to protect and must not leave a stale pointer — and Instance.Close
// releases it at stop. The returned generation is the install's ownership token.
func installShimProtector(platform PlatformInterface) uint64 {
	if platform == nil {
		return 0
	}
	generation := shimInstallSeq.Add(1)
	activePlatform.Store(&shimPlatform{
		platform:   platform,
		enabled:    platform.UsePlatformAutoDetectInterfaceControl(),
		generation: generation,
	})
	return generation
}

// releaseShimProtector clears the published platform only when [generation] is
// still the live install. A stale Close (a previous instance) therefore cannot
// clear the install a newer load has already published, even though both pass
// the same shared `bridgePlatform` value. It is idempotent; no state means no-op.
func releaseShimProtector(generation uint64) {
	if state := activePlatform.Load(); state != nil && state.generation == generation {
		activePlatform.CompareAndSwap(state, nil)
	}
}

// protectDial is control.Func (net.Dialer.Control) used by scan/warp dials.
func protectDial(_, _ string, conn syscall.RawConn) error {
	state := activePlatform.Load()
	if state == nil || !state.enabled {
		return nil
	}
	var protectErr error
	if err := conn.Control(func(fd uintptr) {
		protectErr = state.platform.AutoDetectInterfaceControl(int32(fd))
	}); err != nil {
		return err
	}
	return protectErr
}
