# Release flavors: `full` and `lite`

The APK is dominated by `libthrone.so` (the sing-box/Go kernel): 24.8 MiB of the
38.6 MiB arm64 preview APK (85% of the download). A **lite** edition builds the
kernel without four optional protocol families, so a smaller APK ships without any
Dart/Java change.

## What changes

Only the Go kernel build tags change (`buildScript/build-cshared.sh`):

| Edition | sing-box tags |
|---|---|
| `full` (default) | `with_quic,with_wireguard,with_utls,with_clash_api,with_openvpn,with_openconnect,with_naive_outbound,badlinkname,tfogo_checklinkname0` |
| `lite` | `with_quic,with_utls,with_clash_api,badlinkname,tfogo_checklinkname0` |

`lite` **keeps** all core proxy protocols (vless/vmess/trojan/shadowsocks/socks/http
+ selector/urltest), **QUIC** (hysteria/hysteria2/tuic), uTLS and the Clash API.
It **drops**:

* **WireGuard** (`with_wireguard`, `wireguard-go`)
* **OpenVPN** (`with_openvpn`, `sing-openvpn`)
* **OpenConnect** (`with_openconnect`, `sing-openconnect`)
* **naive** outbound (`with_naive_outbound`)

## Measured (arm64, Go 1.27.4, `-s -w`, same checkout)

| | `libthrone.so` (disk) | deflate (APK contribution) | funcs |
|---|---:|---:|---:|
| full | 69,350,672 B (66.1 MiB) | 24,778,947 B (23.6 MiB) | 62,713 |
| lite | 51,413,032 B (49.0 MiB) | ~17,316,000 B (16.5 MiB) | 56,490 |
| **delta** | **-17.9 MB** | **-7.1 MiB (-18%)** | -6,223 |

→ the arm64 preview APK goes from ~**38.6 MiB to ~31.5 MiB**. QUIC removal was tried
too and only added ~0.6 MiB, so keeping hysteria/hysteria2/tuic costs little.

## Building

```bash
source tools/local-build/local-env.sh
# kernel per edition (default dest is flavor-aware):
bash buildScript/build-cshared.sh "$THRONE_DIR"                 # full -> deployment/android-cshared
THRONE_FLAVOR=lite bash buildScript/build-cshared.sh "$THRONE_DIR"  # lite -> deployment/android-cshared-lite
# or through the normal input pipeline:
THRONE_FLAVOR=lite bash tools/local-build/local-inputs.sh --only=core

# APK:
./gradlew :app:assembleOssRelease -Pthrone.flavor=full   # default
./gradlew :app:assembleOssRelease -Pthrone.flavor=lite   # Flrone-<ver>-lite-<abi>.apk
```

`-Pthrone.flavor` / `THRONE_FLAVOR` selects which kernel directory `:core` stages
(and the local-inputs core stamp), and adds `-lite` to the APK filename. Default is
`full`, so existing builds are unchanged.

## Known follow-ups before a public lite release

* **Schema / UI**: `app/src/main/assets/schema/sing-box.json` is still the full
  tag set. A lite build should generate a lite schema, and the config UI should hide
  the four removed outbound types, so a user cannot pick an outbound the kernel
  rejects. This is a Dart/asset change, not done yet.
* **Release pipeline**: `local-release.sh` is not flavor-aware yet; it still builds
  and uploads the full kernel. Wire `THRONE_FLAVOR` through and decide whether lite
  is a separate release/update channel or an alternative artifact under the same tag.