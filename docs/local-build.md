# Local full build

How to build this repository on a workstation, end to end, without GitHub Actions.
`tools/local-build/local-env.sh` pins the toolchain,
`tools/local-build/local-inputs.sh` prepares the same inputs the CI actions
prepare, `tools/local-build/local-release.sh` builds and uploads a prerelease,
and Gradle then runs the same tasks CI runs.

> **Prereleases are built here, not in CI.** The automatic prerelease workflow was
> removed: `local-release.sh` produces the signed APK set and uploads it to GitHub.
> GitHub Actions now builds only a **stable** release (`stable-release.yml`, which
> calls `ci.yml` as its gate).

## Prerequisites

| Component | Version used | Where this machine keeps it |
|---|---|---|
| JDK | 21 (Temurin) locally (see `local-env.sh`); CI pins JDK 17 in `.github/actions/android-build/action.yml`. The build compiles to JVM 17 (`buildSrc/…/Helpers.kt`) | `/e/hu/toolchain/jdk21` |
| Gradle | **8.14.7** — the version `gradle/wrapper/gradle-wrapper.properties` pins (AGP 8.13.2 needs ≥ 8.13; Gradle 9 is not supported). Use `./gradlew`, which downloads that exact distribution; do not substitute the older `gradle-8.14.5` alias | `./gradlew` (wrapper distribution) |
| Android SDK | platform 37, build-tools 37.0.0, NDK 28.2.13676358, CMake 3.22.1 | `/e/hu/toolchain/android-sdk` |
| Go | CI pins **1.27.4** in `.github/actions/throne-core/action.yml`; `build-cshared.sh` runs `GOTOOLCHAIN=local` and needs 1.26+ | `/e/hu/toolchain/go1.27.5` (the zip layout); `local-env.sh` finds any `go*/bin/go` or `go-*/bin/go` 1.26+ under the root, prefers the exact CI pin, and warns when the chosen version is not it |
| Flutter | `3.50.0` — the version CI pins in `.github/actions/android-build/action.yml` | `/e/hu/toolchain/flutter-3.50.0` (versioned); `/e/hu/toolchain/flutter` is the shared alias and may be older |

`local-env.sh` reads both version pins from those CI actions (and the NDK version
from `buildSrc/…/Helpers.kt`), prints every resolved path, and warns when the Go
or Flutter in use is not the CI pin. Everything defaults under one override,
`LOCAL_TOOLCHAIN_ROOT` (`E:/hu/toolchain`); existing `go-home`/`go-cache`/
`pub-cache`/`android-home` directories under it supply `GOPATH`/`GOCACHE`/
`PUB_CACHE`/`ANDROID_USER_HOME` defaults so a clean shell reuses the shared
caches. Run
`bash tools/local-build/local-env.sh --check` to validate the resolved toolchain
without building; it exits non-zero when a required component is missing and
warns when no host C compiler is present (`go vet/test ./mobile/` needs cgo; the
kernel cross-build itself uses the NDK clang).

Installing the two versioned SDKs (one-off):

```bash
# Go 1.27.4 — https://go.dev/dl/go1.27.4.windows-amd64.zip (extract anywhere under the root)
# Flutter 3.50.0 — https://storage.googleapis.com/flutter_infra_release/releases/stable/windows/flutter_windows_3.50.0-stable.zip
# both live under the shared toolchain (2026-11-26, real directories, no junctions):
#   E:/hu/toolchain/go1.27.5 (the zip's own directory name; go-* also works)
#   E:/hu/toolchain/flutter-3.50.0
```

## Quick start

```bash
source tools/local-build/local-env.sh          # pins JAVA_HOME, SDK, NDK, Gradle home, Flutter, Go
bash tools/local-build/local-env.sh --check    # (optional) verify the resolved toolchain and exit
bash tools/local-build/local-inputs.sh         # Flutter AAR + kernel + schema + rule sets + dashboard
./gradlew app:testOssDebugUnitTest app:assembleOssDebug
```

`local-inputs.sh --check` verifies that the inputs are present **and current**
(content stamps for the kernel, Flutter AAR, schema, routeprofiles and
dashboard); `--only=flutter,routeprofiles` runs a subset. The `core` and
`flutter` steps are content-keyed: an unchanged overlay/ABI/PGO/NDK set or
Dart/assets/shaders/pubspec set is reused instead of rebuilt, while a changed
one is rebuilt automatically. `--force-core`, `--force-flutter`,
`--force-schema`, `--force-route`, `--force-dashboard` (or `--force` for all)
rebuild anyway.
`CORE_JOBS=3 bash tools/local-build/local-inputs.sh --only=core` builds the
three ABIs in parallel (default 1 for memory-constrained runners).

Every Gradle invocation uses the configuration cache, signed releases included.
The release keystore is written by the `writeReleaseKeystore` task
(`buildSrc/src/main/kotlin/Helpers.kt`), not as a configuration side effect, and
the release packaging/validation tasks depend on it, so a cached configuration
cannot skip it after `rm -rf app/build/signing`. `--no-configuration-cache` is no
longer needed anywhere (the signed path in `tools/local-build/local-release.sh`
and `.github/actions/android-build` dropped it).

The Go kernel is staged, not copied into the source tree: `:core:copyNativeLibs`
(the cacheable `CachedCopyTask` in buildSrc) writes
`core/build/generated/throneJniLibs/<abi>/libthrone.so`, `core`'s `jniLibs`
source dir and CMake's `LIB_GOJNI_DIR` argument both point there, and the
`configureCMake*` / `externalNativeBuild*` tasks depend on the copy. Delete that
directory and rebuild to re-stage; nothing under `core/src/main/jniLibs` is read
any more.

## Publish a prerelease

```bash
source tools/local-build/local-env.sh
bash tools/local-build/local-release.sh              # build + publish the prerelease
bash tools/local-build/local-release.sh --build-only # build + package into dist/ only
```

`local-release.sh` mirrors what the removed release workflow did:

1. preflight before any expensive work: requires `gh` auth, an account token,
   a clean tree (`--allow-dirty` builds a dirty tree but implies `--build-only`:
   an uncommitted APK must never be published), `VERSION_NAME` / `VERSION_CODE`
   from `nb4a.properties`, `N = highest existing vX.Y.Z-pre.N tag + 1` from
   GitHub (`--build N` overrides; a failed lookup aborts rather than reusing a
   tag) and the release signing key;
2. refreshes every build input with one `local-inputs.sh` run, in dependency
   order `core -> schema -> flutter AAR -> routeprofiles -> dashboard`, ending
   with its own `--check`; unchanged inputs are content-stamped no-ops, so there
   is no separate pre-step. `--help` and invalid arguments exit before this
   block, so they have no side effects;
3. signs with the release key and passes `THRONE_CHANNEL=preview THRONE_BUILD=N`
   to `app:assembleOssRelease`, so `versionName` is `X.Y.Z-pre.N` and `versionCode`
   is `VERSION_CODE*1000+N` — identical metadata to the old CI previews;
4. runs `buildScript/release_assets.py ... preview` (arm64-v8a APK + `SHA256SUMS`,
   no `throne-update.json`; `THRONE_ABIS` overrides the ABI list);
5. verifies the commit is on `main` and calls `buildScript/publish_release.sh`
   (`--prerelease`, never `--latest`); `--build-only` stops before this step.

`local-release.sh` and `local-stable.sh` share those helpers through
`tools/local-build/release-lib.sh` (version read, `gh` auth/proxy, clean-tree
check, one-call input refresh, signing setup).

Signing material (not in the repository):

| Variable | Default | Meaning |
|---|---|---|
| `LOCAL_SIGNING_KEYSTORE` | `E:/tmp/2026-11-01-18-33-32/throne-release.keystore` | the release keystore (alias `throne-release`) |
| `LOCAL_SIGNING_PASS_FILE` | `E:/tmp/2026-11-01-18-33-32/dist/throne-release-signing-backup-2026-11-02.txt` | file with `STORE_PASS=...` |
| `LOCAL_SIGNING_STORE_PASS` | — | store password, overrides the file |
| `LOCAL_SIGNING_KEY_ALIAS` | `throne-release` | alias |

The key must be the one the published APKs used: a different key cannot install
over an existing release. `dist/` is gitignored and rewritten on every run.

## What `local-inputs.sh` does

| Step | Output | Mirrors |
|---|---|---|
| `flutter` | `flutter/build/host/outputs/repo/io/flrone/ui/flutter_release/1.0` | `android-build` → “Flutter AAR” |
| `core` | `deployment/android-cshared/<abi>/libthrone.so` (arm64-v8a, armeabi-v7a, x86_64) | `throne-core` → c-shared build |
| `core` (staging) | `core/build/generated/throneJniLibs/<abi>/libthrone.so` (`:core:copyNativeLibs`, cacheable) | Gradle-side staging of the row above |
| `schema` | `flutter/assets/schema/sing-box.json` (the only schema asset the app carries; `--only=schema` installs the committed MiChongs schema there; `--check` also verifies `SCHEMA_SOURCE_STAMP`) | `throne-core` → “Generate sing-box schema” |
| `routeprofiles` | `app/src/main/assets/routeprofiles/srslist.h` (generated from bett-rules) + `profile/` | `routeprofiles` action |
| `dashboard` | `app/src/main/assets/sb-dashboard/` | `sing-box-dashboard` action |

Every remote pull uses the pin the workflow uses — `THRONE_CORE_REF` in
`nb4a.properties`, `BETT_RULES_REF` in the routeprofiles action, `DASHBOARD_REF`
in the dashboard action — so a local build is the same snapshot CI builds.
`srslist.h` is not downloaded: `gen_srslist.py` reads the pinned bett-rules
`geo/geosite` and `geo/geoip` trees through a blob-less partial clone (no GitHub
API or token). The profile templates are checked in under
`buildScript/routeprofiles/templates/` and only use tags the catalog publishes;
`check_routeprofiles.py` then proves every template tag resolves and the exact
entry count matches the pin. The kernel checkout is fetched as a codeload
tarball (no git history, no `.git` needed) and cached under `LOCAL_BUILD_CACHE`
(`E:/hu/Temp/local-build-cache` by default); delete that directory to rebuild
from scratch.

`core` must run before `schema` (the schema generator runs inside the patched
checkout). The script enforces the order.

## What CI runs

`ci.yml` runs on pull requests, on `workflow_call` (the stable-release gate) and
nightly at 03:17 UTC; never on push, because a merge publishes nothing and the PR
run already validated the difference. The nightly revalidates the unchanged tree:
an upstream dependency, a runner image or a CDN can break it without a diff.

The Flutter AAR and the ThroneCore c-shared are built **once per run** and reused
across jobs. A `build-inputs-<key>` artifact is keyed by `THRONE_CORE_REF` +
`PROD_HASH` + the pinned Flutter SDK + the Flutter module hash; the name and the
manifest inside come from `buildScript/ci/build-inputs-key.sh`, the consumer
recomputes the key from its own checkout and rejects an artifact whose manifest
disagrees — reuse degrades to a rebuild, never to a wrong input. Publishing happens
only on the release gate (`workflow_call` with `full: true`); PR and nightly runs do
not pay the upload. On that path `stable-release.yml`'s release job downloads the
gate's artifact instead of rebuilding the AAR and the kernel. The F-Droid job asks
for the same artifact but starts in parallel with the build job, so it normally
misses and falls back to its own build/restore; the attempt pays off on a rerun of
that job alone.

`buildScript/apply-core-patch.sh` skips `go mod tidy` when every selected
kernel's `replace` lines already name the pinned forks and `core/go.sum` exists
(the normal case for a re-apply over the cached tree); `FORCE_GO_MOD_TIDY=1`
forces it.
`buildScript/release_assets.py` runs `apksigner`/`aapt2`/SHA-256 for the three APKs
concurrently and keeps the cross-APK validation sequential.

## The kernel

There is one kernel: `MiChongs/sing-box`, pinned by `SINGBOX_FORK_REPO` /
`SINGBOX_FORK_VERSION` in `buildScript/apply-core-patch.sh` and used as published;
every module its `go.mod` replaces is a published Go module, so nothing is shipped
as source.
`buildScript/build-cshared.sh` appends `with_xhttp` to both tag presets (an
explicit `THRONE_TAGS` still overrides). The patch edits `core/go.mod` in place,
so keep one cached checkout per Throne ref. The core content stamp includes the
fork pin (and hashes a local fork path's tree), so a pin bump rebuilds
automatically; add `--force-core` only to force a rebuild:

```bash
source tools/local-build/local-env.sh
bash tools/local-build/local-inputs.sh --force-core

# local validation of an unpublished fork tree (path replace, no version):
SINGBOX_FORK_REPO=E:/hu/Temp/kernel-port/michongs-xiaoba \
  bash tools/local-build/local-inputs.sh --force-core
```

For CI the fork must be pushed to its remote and tagged; neither it nor
`MiChongs/utls` is in sum.golang.org, so tidy runs with
`GONOSUMDB`/`GOPRIVATE` covering `github.com/MiChongs/*` and
`github.com/reF1nd/*`. See [`core-upgrade.md`](core-upgrade.md) for the pinned
fork table.

Schema: `local-inputs.sh` installs the committed
`flutter/assets/schema/sing-box.michongs.json` over the tracked runtime copy
(`flutter/assets/schema/sing-box.json`, which is the only schema asset the app
carries) and never regenerates from the kernel. The two committed copies are
byte-identical (the CI gate asserts it), so refreshing the schema leaves a clean
tree; there is no backup/restore step in the release scripts. See
[`core-upgrade.md`](core-upgrade.md#schema).

## Verification

Match the floors CI enforces in `.github/workflows/ci.yml` (full/nightly runs):

```bash
source tools/local-build/local-env.sh
bash tools/local-build/local-inputs.sh --check

cd flutter && flutter analyze --fatal-infos && flutter test --coverage && cd ..
python tools/diagnostics/coverage_gate.py flutter/coverage/lcov.info \
  --min 65 --exclude 'lib/core/throne_ffi.dart' --exclude 'lib/ui/**' \
  --min-dir lib/box_api:60 --min-dir lib/pages:65 --min-dir lib/services:70 \
  --min-dir lib/core:65 --min-dir lib/components:70

python tools/diagnostics/channel_audit.py
python tools/diagnostics/symbol_audit.py
python tools/diagnostics/settings_contract.py

./gradlew app:testOssDebugUnitTest app:assembleOssDebug
```

Expected on a clean checkout: `analyze` clean, the full Flutter suite green
(roughly 1,600 `test`/`testWidgets` cases — 524 `testWidgets` + 1,097 `test` in
`flutter/test` at this tree), the JVM suite green (roughly 950 `@Test` cases in
`app/src/test`; ADR 0008 records 1,240 Flutter / 523 JVM at S8), a debug APK per ABI under
`app/build/outputs/apk/`.

## Pitfalls this environment handles

| Symptom | Cause | Handling |
|---|---|---|
| `Could not find io.flrone.ui:flutter_release:1.0` | The AAR is a build product and is gitignored | `local-inputs.sh --only=flutter` (or run the whole script) |
| `FileNotFoundException … srslist.h` / `cannot write` on Windows | `File.renameTo` cannot replace an existing file on Windows | `RuleSetCatalog.seedIfChanged` falls back to a direct write; keep that fallback |
| 35 backup/import tests fail locally | Windows has no `libsqlite3.so` | `local-env.sh` defaults `BACKUP_TEST_SQLITE` to `$LOCAL_TOOLCHAIN_ROOT/sqlite3/sqlite3.dll` when that file exists; otherwise set it explicitly |
| Gradle: `Connection refused` for an uncached artifact | A stale `systemProp.*.proxyPort` in `$GRADLE_USER_HOME/gradle.properties` | That file sets `127.0.0.1:7890`; keep it pointing at the active proxy |
| `go.mod requires go >= 1.26.0 (running go 1.25.5; GOTOOLCHAIN=local)` | `build-cshared.sh` pins the local toolchain for the cross build | Put a Go 1.27.x under `E:/hu/toolchain/go*/` (or `go-*/`); `local-env.sh` finds the newest 1.26+ automatically and prefers the exact CI pin |
| `invalid flag in #cgo LDFLAGS: -l:libcronet.a` | Go 1.26 rejects that link-flag form; CI builds with 1.27 | Use Go 1.27 (see above) |
| `schemagen` fails after a core cache hit | Missing `script/build_android.sh` in the checkout | Re-run `--only=core`, which re-applies the overlay |
| `go vet ./mobile/` fails looking for `gcc`/`cc` | Host cgo tests need a C compiler on PATH; the kernel cross-build uses the NDK clang | Install a host C compiler for `go vet/test`; `local-env.sh --check` warns when it is missing |

## Not reproduced locally

* **Stable release signing** — the stable artifacts are still built and signed
  by `stable-release.yml` with the repository `SIGNING_*` secrets; the script
  `local-stable.sh` builds the same full set locally plus the lite arm64 extra.
  A preview is built and signed locally (above); the two use the same key, so
  they are upgrade-compatible.
* **Dry runs** — publishing is the default. Use `--build-only`, inspect `dist/`,
  then rerun without it (or with `--build N`) when the artifacts look right.
