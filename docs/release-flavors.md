# Release flavors: `full` and `lite`

The APK is dominated by `libthrone.so` (the sing-box/Go kernel). A **lite** edition
builds the kernel without four optional protocol families and hides them in the UI,
so a smaller APK ships without touching the core proxy feature set.

## Kernel tags (`buildScript/build-cshared.sh`)

| Edition | tags |
|---|---|
| `full` (default) | `with_quic,with_wireguard,with_utls,with_clash_api,with_openvpn,with_openconnect,with_naive_outbound,badlinkname,tfogo_checklinkname0` |
| `lite` | `with_quic,with_utls,with_clash_api,badlinkname,tfogo_checklinkname0` |

`lite` keeps the core proxy protocols (vless/vmess/trojan/shadowsocks/socks/http +
selector/urltest), QUIC (hysteria/hysteria2/tuic), uTLS and the Clash API. It drops:
**WireGuard, OpenVPN, OpenConnect, naive**.

## Historical measurement (arm64, Go 1.27.4, `-s -w`, pre.22 / pre.23-lite; not current)

| | `libthrone.so` | deflate | APK (arm64 preview) |
|---|---:|---:|---:|
| full (pre.22) | 69,350,672 B | 24,778,947 B | 40,479,167 B (38.6 MiB) |
| lite (pre.23-lite) | 51,413,032 B | 17,316,073 B | **33,016,711 B (31.5 MiB)** |
| delta | -17.9 MB | -7.5 MB | **-7.1 MiB (-18.4%)** |

_Current local snapshot: `dist/Flrone-4.19.0-pre.7-lite-arm64-v8a.apk` = 33,109,652 B (31.58 MiB), built 2026-12-05 on the local Go 1.25.5 toolchain. Re-measure on the build host before quoting a release figure — the table above stays historical._

## What selects the edition

* `-Pthrone.flavor=full|lite` / `THRONE_FLAVOR` (`Project.throneFlavor()`, default full).
* `:core` stages `deployment/android-cshared` (full) or `deployment/android-cshared-lite` (lite).
* APK filename carries `-lite`; the host exposes `BuildConfig.THRONE_FLAVOR` to Dart in the
  `ready` payload as `flavor`.
* The Flutter "New node" type picker (`manualProtocols` -> `visibleManualProtocols`, via
  `common/build_flavor.dart`) hides WireGuard/OpenVPN/OpenConnect/naive when `flavor == lite`,
  so the UI never offers an outbound the lite kernel cannot run.

## Building

```bash
source tools/local-build/local-env.sh
# kernel
bash buildScript/build-cshared.sh "$THRONE_DIR"                       # full
THRONE_FLAVOR=lite bash buildScript/build-cshared.sh "$THRONE_DIR"    # lite
# APK
./gradlew :app:assembleOssRelease -Pthrone.flavor=full
./gradlew :app:assembleOssRelease -Pthrone.flavor=lite
# full flow (build + package; add publish when ready):
THRONE_FLAVOR=lite bash tools/local-build/local-release.sh --allow-dirty --build 23
```

The replaced uTLS fork is shipped as source, not vendored: the kernel fork has
`third_party/utls` with `replace github.com/metacubex/utls => ./third_party/utls`,
and `apply-core-patch.sh` copies the same tree from `buildScript/core-patch/utls/`
to the Throne checkout's `core/utls/` and rewrites `core/go.mod` to `./utls` for
`THRONE_KERNEL=michongs`. No build path fetches the uTLS mirror; only uTLS' own
dependencies come from the module cache. See `buildScript/README.md`.

`local-inputs.sh` scopes the kernel directory + core stamp by flavor; `local-release.sh`
passes `THRONE_FLAVOR` through, appends `-lite` to the tag, and names the APK
`Flrone-<version>-lite-<abi>.apk`.

## Notes

* **Schema is tag-independent**: `cmd/schemagen` produces a byte-identical
  `sing-box.json` for the full and lite tag sets (verified). There is no separate lite
  schema to ship; the UI gate above is what hides the removed types.
* **Publishing**: `--build-only` was verified end to end. `local-release.sh`
  already scopes the preview prune with `PRUNE_SUFFIX=-lite` (and
  `PRUNE_EXCLUDE_SUFFIX=-lite` for full), so a lite prerelease prunes only the
  `-lite` line and leaves full previews intact.