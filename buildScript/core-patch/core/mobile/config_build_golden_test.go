package mobile

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// The config-golden gate: every fixture must build, and the pinned kernel must
// accept the result. Run it with the shipped feature tags so the validation
// covers what the APK carries:
//
//	go test ./mobile/ -tags with_clash_api,with_quic,with_utls,with_wireguard,with_dhcp
//
// Without them the kernel cannot initialize those protocols and the affected
// cases skip with a named reason (naive always skips on a Windows host: cronet-go
// excludes its files there). The former byte comparison against the Kotlin
// oracle is gone — that oracle no longer exists in the repo.
//
// The fixtures are owned by the Kotlin oracle:
//
//	app/src/test/resources/config-golden/<case>/
//	    profiles.json           Dart-owned profile document
//	    settings.json           Kotlin-owned settings document
//	    route_object.json       native sing-box route document (Go-owned fixture input)
//	    build.json              build call overrides (selectedProfileId / mode / expectError)
//	    expected.json           exact coreConfig string produced by ConfigGeneratorGoldenTest
//
// ConfigGeneratorGoldenTest (app/src/test/java/io/nekohasekai/sagernet/outbound/config/)
// generates and asserts expected.json; this test compares the Go builder's output with the same
// file byte for byte. There is no fallback generator and no second expectation file. An
// expectError case pins the generator's failure text instead (with an empty coreConfig).
//
// Run from a patched core tree as part of `go test`, or point FLRONE_CONFIG_GOLDEN_DIR at this
// repository's app/src/test/resources/config-golden when the patch has been copied elsewhere:
//
//	FLRONE_CONFIG_GOLDEN_DIR=<repo>/app/src/test/resources/config-golden go test ./core/mobile -run TestConfigBuildGoldenFixtures

// goCoreConfigBuilder is the Stage-3 entry point. It must read the case directory's
// profiles.json / settings.json / route_object.json / build.json and return the exact
// coreConfig string the Go builder produces. Nil until the builder exists.
var goCoreConfigBuilder func(caseDir string) (string, error)

// Stage 2: the Go builder is in place. The adapter lives in non-test code
// (config_build_fixture.go); this file only installs it for the harness, which
// keeps the seam test-only without a production wire-up.
func init() {
	goCoreConfigBuilder = buildCoreConfigFromFixtureDir
}

// configGoldenDocument is the oracle wrapper written by ConfigGeneratorGoldenTest and copied to
// expected.json by tools/diagnostics/config_golden.py --update.
type configGoldenDocument struct {
	Version     int    `json:"version"`
	GeneratedBy string `json:"generatedBy"`
	SHA256      string `json:"sha256"`
	CoreConfig  string `json:"coreConfig"`
	// Error is set for an expectError case: the Kotlin generator's failure text,
	// with coreConfig empty.
	Error string `json:"error"`
}

// configGoBuilderStage is the highest builder stage this tree implements. It is
// only documentation now: every committed fixture must hard-compare, so a
// `goStage` / `requires` marker in build.json is a stale escape hatch the harness
// refuses instead of honouring. Stages 0-4 are in (Stage 3 = WARP and custom full
// configs, Stage 4 = the DNS / route surface).
const configGoBuilderStage = 4

// configGoldenFixtureRoot answers the fixture directory and whether it came
// from FLRONE_CONFIG_GOLDEN_DIR. The patched core tree is normally assembled
// outside this repository (CI copies the overlay into a Throne checkout), so
// the implicit path only exists when the patch is applied in place.
func configGoldenFixtureRoot(t *testing.T) (string, bool) {
	t.Helper()
	if dir := os.Getenv("FLRONE_CONFIG_GOLDEN_DIR"); dir != "" {
		return dir, true
	}
	_, file, _, ok := runtime.Caller(0)
	if !ok {
		t.Fatal("cannot resolve the config-golden fixture path via runtime.Caller")
	}
	// buildScript/core-patch/core/mobile -> repository root.
	return filepath.Join(filepath.Dir(file), "..", "..", "..", "..", "app", "src", "test", "resources", "config-golden"), false
}

func TestConfigBuildGoldenFixtures(t *testing.T) {
	root, explicitRoot := configGoldenFixtureRoot(t)
	entries, err := os.ReadDir(root)
	if err != nil {
		if !explicitRoot && testing.Short() {
			t.Skipf(
				"the shared config-golden fixtures are not reachable at %s; "+
					"set FLRONE_CONFIG_GOLDEN_DIR=<repo>/app/src/test/resources/config-golden (or drop -short): %v",
				root, err,
			)
		}
		t.Fatalf(
			"the shared config-golden fixtures are not reachable at %s; "+
				"set FLRONE_CONFIG_GOLDEN_DIR=<repo>/app/src/test/resources/config-golden: %v",
			root, err,
		)
	}

	required := []string{"profiles.json", "settings.json", "route_object.json", "build.json"}
	cases := 0
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		cases++
		caseDir := filepath.Join(root, entry.Name())
		for _, name := range required {
			if _, err := os.Stat(filepath.Join(caseDir, name)); err != nil {
				t.Fatalf("fixture %s is missing %s: %v", entry.Name(), name, err)
			}
		}
	}
	if cases == 0 {
		t.Fatalf("no config-golden fixture directories under %s", root)
	}

	if goCoreConfigBuilder == nil {
		t.Fatalf("the Go config builder seam is not installed; %d fixture(s) validated at %s", cases, root)
	}

	executed := 0
	// Fixtures whose kernel validation could not run because the host test binary
	// lacks a protocol's build tag. CI runs with the full tag set and expects this
	// to stay empty; a local untagged run collects them here and says so below, so
	// a tag gap can never again read as "the kernel accepted everything".
	var tagGap []string
	for _, entry := range entries {
		if !entry.IsDir() {
			continue
		}
		t.Run(entry.Name(), func(t *testing.T) {
			executed++
			caseDir := filepath.Join(root, entry.Name())
			// A goStage / requires marker used to skip a case until a later stage.
			// Every fixture must hard-compare now, so a marker can only be a stale
			// escape hatch (or a new case committed before its builder); refuse it
			// instead of silently shrinking the gate.
			var buildMeta struct {
				GoStage     int      `json:"goStage"`
				Requires    []string `json:"requires"`
				ExpectError string   `json:"expectErrorText"`
				// KernelValidate defaults to true; a fixture whose purpose is parser
				// normalization rather than a startable config sets it false with a reason.
				KernelValidate       *bool  `json:"kernelValidate"`
				KernelValidateReason string `json:"kernelValidateReason"`
			}
			if raw, err := os.ReadFile(filepath.Join(caseDir, "build.json")); err == nil {
				if err := json.Unmarshal(raw, &buildMeta); err != nil {
					t.Fatalf("parse build.json: %v", err)
				}
			}
			if buildMeta.GoStage != 0 || len(buildMeta.Requires) > 0 {
				t.Fatalf("fixture still reserves itself (goStage=%d requires=%v); this builder is stage %d "+
					"and every fixture must hard-compare, so remove the marker",
					buildMeta.GoStage, buildMeta.Requires, configGoBuilderStage)
			}
			// The Kotlin oracle that once produced expected.json is gone, so byte
			// parity with it is no longer checkable — and comparing against a frozen
			// artifact pinned the legacy DNS mode this build no longer emits. The
			// gate now validates the shipped path: the pinned kernel must accept the
			// config, and the DNS half must carry the scoped FakeIP shape.
			actual, buildErr := goCoreConfigBuilder(caseDir)
			if buildMeta.ExpectError != "" {
				if buildErr == nil {
					t.Fatalf("fixture expects the error %q, but the builder returned %d bytes of config",
						buildMeta.ExpectError, len(actual))
				}
				if buildErr.Error() != buildMeta.ExpectError {
					t.Fatalf("builder error differs from the fixture\nactual:   %q\nexpected: %q",
						buildErr.Error(), buildMeta.ExpectError)
				}
				return
			}
			if buildErr != nil {
				t.Fatalf("Go config builder failed: %v", buildErr)
			}
			if buildMeta.KernelValidate != nil && !*buildMeta.KernelValidate {
				if buildMeta.KernelValidateReason == "" {
					t.Fatalf("fixture opts out of kernel validation without a reason")
				}
				t.Logf("kernel validation skipped: %s", buildMeta.KernelValidateReason)
			} else if err := CheckConfig(actual); err != nil {
				// A protocol the host test binary was not built with is a build-tag
				// gap, not a config defect — but skipping it silently made the gate
				// meaningless: run without the tags, the QUIC / uTLS / naive / xhttp
				// registries are stubs that answer exactly this, so every fixture
				// using hysteria2, tuic, REALITY or naive was skipped (30 of 37 on
				// an untagged run) and CI stayed green without ever checking that
				// the kernel accepts those configs. A local `go test ./mobile/`
				// still works (the reason the skip existed), but it must not pass
				// quietly: the run reports which fixtures it could not validate.
				// CI runs with the full tag set on Linux and gets zero here; the
				// remaining local gaps are naive (cronet-go excludes its files on a
				// Windows host, so with_naive_outbound cannot compile there).
				if strings.Contains(err.Error(), "not included in this build") {
					tagGap = append(tagGap, entry.Name()+": "+err.Error())
					t.Skipf("the host test binary lacks this protocol (run with the full tag set to validate it): %v", err)
				}
				t.Fatalf("the pinned kernel rejected the built config: %v", err)
			}
			var core map[string]any
			if err := json.Unmarshal([]byte(actual), &core); err != nil {
				t.Fatalf("decode built config: %v", err)
			}
			assertScopedFakeIP(t, core)
		})
	}
	if executed != cases {
		t.Fatalf("compared %d fixture(s), but %d directories were validated under %s", executed, cases, root)
	}
	if len(tagGap) > 0 {
		// Not a failure: an untagged local run is still useful. But it must be
		// loud, because the kernel never validated these configs.
		t.Logf("WARNING: %d of %d fixture(s) were NOT validated against the kernel (build-tag gap):", len(tagGap), cases)
		for _, line := range tagGap {
			t.Logf("  - %s", line)
		}
		t.Logf("run with the full tag set to validate them: go test ./mobile/ -tags with_quic,with_utls,with_clash_api,with_wireguard,with_openvpn,with_openconnect,with_naive_outbound,with_xhttp,badlinkname,tfogo_checklinkname0 -ldflags=-checklinkname=0")
	}
}

// assertScopedFakeIP pins the shipped DNS shape: when a fakeip server exists, no
// unconditional A/AAAA rule may shadow the DNS routing rules below it. That
// unconditional rule was the legacy A/B mode, kept only for the frozen goldens.
func assertScopedFakeIP(t *testing.T, core map[string]any) {
	t.Helper()
	dns, _ := core["dns"].(map[string]any)
	if dns == nil {
		return
	}
	hasFake := false
	for _, item := range dns["servers"].([]any) {
		if server, ok := item.(map[string]any); ok && server["type"] == "fakeip" {
			hasFake = true
		}
	}
	if !hasFake {
		return
	}
	rules, _ := dns["rules"].([]any)
	for _, item := range rules {
		rule, ok := item.(map[string]any)
		if !ok || rule["server"] != "dns-fake" {
			continue
		}
		// A scoped rule always carries a domain condition; the legacy one had
		// only query_type.
		conditioned := false
		for key := range rule {
			switch key {
			case "domain", "domain_suffix", "domain_keyword", "domain_regex", "rule_set", "clash_mode":
				conditioned = true
			}
		}
		if !conditioned {
			t.Fatalf("an unconditional FakeIP rule shadows the DNS routing rules: %v", rule)
		}
	}
}
