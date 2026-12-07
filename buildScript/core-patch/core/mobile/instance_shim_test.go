package mobile

import "testing"

// shimTestPlatform implements only what NewInstance touches before it fails on
// a malformed config: the embedded nil PlatformInterface satisfies the rest and
// no other member is reached on this path.
type shimTestPlatform struct {
	PlatformInterface
	autoDetect bool
}

func (p *shimTestPlatform) LocalDNSTransport() LocalDNSTransport { return nil }
func (p *shimTestPlatform) UsePlatformAutoDetectInterfaceControl() bool {
	return p.autoDetect
}
func (p *shimTestPlatform) UseProcFS() bool { return false }

// GO-13: a load that fails before Start never reaches Instance.Close, the only
// release site. NewInstance installs the protector only after box.New succeeds,
// so both failure paths must leave no pointer behind for scan/warp to use.
func TestFailedNewInstanceReleasesShimProtector(t *testing.T) {
	// Fake the deferred lifecycle release so the failed load neither arms a real
	// timer nor collects the Go heap during the test.
	installLifecycleSeams(t)
	oldGC := startBoundaryGC
	startBoundaryGC = func() {}
	t.Cleanup(func() { startBoundaryGC = oldGC })

	activePlatform.Store(nil)
	t.Cleanup(func() { activePlatform.Store(nil) })

	platform := &shimTestPlatform{autoDetect: true}
	if _, err := NewInstance(platform, &StartOptions{CoreConfig: `{"inbounds":[`}); err == nil {
		t.Fatal("NewInstance accepted a malformed config")
	}
	if state := activePlatform.Load(); state != nil {
		t.Fatalf("failed NewInstance kept the shim protector installed: %#v", state.platform)
	}
}

// The release is generation-scoped: a stale Close must not clear an install a
// newer load has already published. throne_Mobile_newInstance always passes the
// shared `bridgePlatform`, so the two installs below deliberately share ONE
// PlatformInterface value — an identity comparison (state.platform == platform)
// would treat them as the same install and let the stale Close clear the newer
// one. That stale-Close scenario is exactly what this guard pins.
func TestShimProtectorReleaseIsGenerationScoped(t *testing.T) {
	activePlatform.Store(nil)
	t.Cleanup(func() { activePlatform.Store(nil) })

	shared := &shimTestPlatform{autoDetect: true}
	oldGen := installShimProtector(shared)
	newGen := installShimProtector(shared) // a newer instance, same platform value
	if oldGen == newGen {
		t.Fatalf("two installs must get distinct generations, both %d", oldGen)
	}
	// A stale Close from the earlier instance must not clear the newer install.
	releaseShimProtector(oldGen)
	if activePlatform.Load() == nil {
		t.Fatal("a stale Close cleared the newer install (same platform value)")
	}
	// The owning instance's Close does clear it.
	releaseShimProtector(newGen)
	if activePlatform.Load() != nil {
		t.Fatal("the owning Close left the install behind")
	}
}

// A failed load must not clear the protector a running instance installed. With
// the install moved after box.New, the failure path touches no state; this pins
// the other half of GO-13 (a rebuild that fails must not break scan/warp on the
// box that is still running).
func TestFailedNewInstanceKeepsPriorShimProtector(t *testing.T) {
	installLifecycleSeams(t)
	oldGC := startBoundaryGC
	startBoundaryGC = func() {}
	t.Cleanup(func() { startBoundaryGC = oldGC })

	activePlatform.Store(nil)
	t.Cleanup(func() { activePlatform.Store(nil) })

	running := &shimTestPlatform{autoDetect: true}
	installShimProtector(running)
	if _, err := NewInstance(&shimTestPlatform{autoDetect: true}, &StartOptions{CoreConfig: `{"inbounds":[`}); err == nil {
		t.Fatal("NewInstance accepted a malformed config")
	}
	state := activePlatform.Load()
	if state == nil || state.platform != running {
		t.Fatalf("failed load disturbed the live install: %#v", state)
	}
}
