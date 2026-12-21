#!/usr/bin/env bash
# Build the kernel as a plain c-shared library, without gomobile/gobind.
#
#   bash buildScript/build-cshared.sh <throne-checkout> [dest]
#
# The checkout must already carry the bridge overlay (apply-core-patch.sh).
# The cgoentry wrapper is copied into <checkout>/core/cgoentry; Go requires
# exactly one main package for -buildmode=c-shared while the bridge lives in
# the library package ThroneCore/mobile.
#
# Output: <dest>/<abi>/libthrone.so (plus the generated header). ABIS / THRONE_ABIS
# selects the ABIs and defaults to arm64-v8a alone (the default release ABI);
# `ABIS=arm64-v8a,armeabi-v7a,x86_64` builds all three. This is the shipped kernel
# path: core/build.gradle.kts stages these files for the APK and the CMake shim
# links them; gomobile/gobind are not used.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
THRONE_DIR="${1:?usage: build-cshared.sh <throne-checkout> [dest]}"
# Edition: full (default, every protocol family) or lite (drops the optional
# families that dominate the APK). THRONE_TAGS overrides the tag list directly;
# THRONE_FLAVOR only selects the preset and the default destination directory.
THRONE_FLAVOR="${THRONE_FLAVOR:-full}"
case "$THRONE_FLAVOR" in full|lite) ;; *) echo "error: THRONE_FLAVOR must be full or lite, got $THRONE_FLAVOR" >&2; exit 2 ;; esac
case "$THRONE_FLAVOR" in
    full) DEFAULT_DEST="$ROOT/deployment/android-cshared" ;;
    lite) DEFAULT_DEST="$ROOT/deployment/android-cshared-lite" ;;
    *) echo "error: THRONE_FLAVOR must be full or lite (got $THRONE_FLAVOR)" >&2; exit 2 ;;
esac
# Prefer an explicit env DEST (local-inputs.sh sets it) over the positional form;
# warn when both are given and disagree so a swapped argument order is visible.
if [ -n "${DEST:-}" ] && [ -n "${2:-}" ] && [ "$DEST" != "$2" ]; then
    echo "warning: DEST=$DEST overrides the positional dest $2" >&2
fi
DEST="${DEST:-${2:-$DEFAULT_DEST}}"

# The kernel is the MiChongs xiaoba fork (see apply-core-patch.sh); its XHTTP
# transport needs with_xhttp on top of either preset. A caller-supplied THRONE_TAGS
# still wins outright.
KERNEL_EXTRA_TAGS="with_xhttp"

test -d "$THRONE_DIR/core/mobile" || {
    echo "error: $THRONE_DIR does not look like a Throne checkout (no core/mobile)" >&2
    exit 2
}
test -d "$THRONE_DIR/core/cgoentry" || mkdir -p "$THRONE_DIR/core/cgoentry"
cp "$HERE/cgoentry/main.go" "$THRONE_DIR/core/cgoentry/main.go"

# Read the NDK version from the single source of truth (buildSrc Helpers.kt
# ndkVersion, the same pin buildScript/ci/throne-inputs-hash.sh enforces), so an
# NDK bump cannot leave this script building with a stale toolchain. NDK_VERSION
# overrides it for a one-off toolchain.
NDK_VERSION="${NDK_VERSION:-$(sed -n 's/^[[:space:]]*ndkVersion = "\([^"]*\)"$/\1/p' "$ROOT/buildSrc/src/main/kotlin/Helpers.kt" | head -1)}"
NDK_VERSION="${NDK_VERSION:-28.2.13676358}"
NDK="${ANDROID_NDK_HOME:-${ANDROID_HOME:-$HOME/Android/Sdk}/ndk/$NDK_VERSION}"
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/windows-x86_64/bin"
if [ ! -d "$TOOLCHAIN" ]; then
    TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
fi
test -d "$TOOLCHAIN" || {
    echo "error: NDK toolchain not found under $NDK (set ANDROID_NDK_HOME)" >&2
    exit 2
}

GO="${GO:-go}"
command -v "$GO" >/dev/null 2>&1 || {
    echo "error: go not found (set GO or PATH; core/go.mod requires go 1.26+)" >&2
    exit 2
}

# Mirrors script/build_android.sh, minus with_gvisor (this fork runs sing-tun's
# own stacks only). The linkname flags are required by sing-box on Go 1.27.
FULL_TAGS="with_quic,with_wireguard,with_utls,with_clash_api,with_openvpn,with_openconnect,with_naive_outbound,badlinkname,tfogo_checklinkname0"
# lite keeps the core proxy protocols (vless/vmess/trojan/shadowsocks/socks/http +
# selector/urltest), QUIC (hysteria/hysteria2/tuic), uTLS and the Clash API, and
# drops the families the owner chose to remove: WireGuard, OpenVPN, OpenConnect and
# naive. See docs/release-flavors.md.
LITE_TAGS="with_quic,with_utls,with_clash_api,badlinkname,tfogo_checklinkname0"
if [ -n "${THRONE_TAGS:-}" ]; then
    # Explicit caller override wins outright, including for michongs: no
    # automatic with_xhttp is appended in this branch.
    TAGS="$THRONE_TAGS"
else
    if [ "$THRONE_FLAVOR" = lite ]; then TAGS="$LITE_TAGS"; else TAGS="$FULL_TAGS"; fi
    TAGS="$TAGS,$KERNEL_EXTRA_TAGS"
fi

# cronet-go's cgo directives pass the GNU "-l:libcronet.a" form, which Go's cgo
# flag filter rejects unless it is allowlisted (Go 1.27.4 with the NDK 28 linker).
# The full flavor links cronet through with_naive_outbound; lite never does, so
# the allowlist is harmless there.
export CGO_LDFLAGS_ALLOW="${CGO_LDFLAGS_ALLOW:-.*-l:libcronet\.a.*}"

# cronet is C++. Linking libcronet.a leaves `operator delete` (_ZdlPv) and friends
# undefined in libthrone.so, to be satisfied at load time by libc++_shared.so.
# Without that library beside the kernel, dlopen fails with "cannot locate symbol
# _ZdlPv", Core.<clinit> dies, setup never runs, and the start reports the kernel
# base path unset — four layers away from the real cause. So the runtime is staged
# with the kernel whenever cronet is linked, and its absence is a build error.
case "$TAGS" in
    *with_naive_outbound*) LINKS_CRONET=1 ;;
    *) LINKS_CRONET=0 ;;
esac

cd "$THRONE_DIR/core"
# The version the binary reports is the one actually compiled: for a replaced
# module `.Version` is the require line's, `.Replace.Version` the fork's tag.
VERSION_SINGBOX="$("$GO" list -m -f '{{if .Replace}}{{.Replace.Version}}{{else}}{{.Version}}{{end}}' github.com/sagernet/sing-box 2>/dev/null || true)"
# A filesystem replace (the documented michongs local-validation flow) reports no
# version; a sentinel keeps the binary's reported version from being empty.
if [ -z "$VERSION_SINGBOX" ]; then
    VERSION_SINGBOX="unknown"
    echo "warning: sing-box module version is empty (filesystem replace?); reporting 'unknown'" >&2
fi
# -s -w strips the ELF symbol table and DWARF (smaller .so) but does NOT break Go
# pprof: runtime/pprof resolves function names from the runtime's embedded function
# table (pclntab), which the linker always keeps. What is lost is native tooling
# (gdb/addr2line on the ELF); Go CPU/heap/goroutine profiles keep full symbols.
# Keep -s -w — the debug-gated diagnostics.profile action (profile_actions.go) still
# yields readable profiles on a device.
LDFLAGS="-s -w -checklinkname=0 -X github.com/sagernet/sing-box/constant.Version=${VERSION_SINGBOX} -X runtime.godebugDefault=multipathtcp=0"

# PGO is opt-in and never on by default: an unrepresentative profile can make
# the core slower, and profiling a desktop host does not model the Android proxy
# workload. PGO=auto picks core/cgoentry/default.pgo when it exists; PGO=<path>
# uses an explicit profile. The capture/measure procedure lives in
# docs/perf-kernel.md; a profile is only worth committing after an arm64
# throughput/CPU comparison, which this build cannot make by itself.
PGO_FLAGS=()
case "${PGO:-off}" in
    off|0|"") ;;
    auto)
        if [ -f "$THRONE_DIR/core/cgoentry/default.pgo" ]; then
            PGO_FLAGS=(-pgo=auto)
            echo "PGO=auto: using core/cgoentry/default.pgo"
        else
            echo "warning: PGO=auto requested but core/cgoentry/default.pgo is missing; building without PGO" >&2
        fi
        ;;
    *)
        PGO_FLAGS=(-pgo="$PGO")
        echo "PGO: using profile $PGO"
        ;;
esac

build_abi() {
    local abi="$1" goarch="$2" cc="$3" extra="${4:-}"
    local out="$DEST/$abi"
    local ldflags="$LDFLAGS"
    # Android 15+ devices may use 16 KB pages; the two 64-bit ABIs must carry
    # LOAD align 0x4000. Pass it explicitly instead of relying on the linker's
    # default, and verify it in the CI action.
    case "$goarch" in
        arm64|amd64) ldflags="$ldflags -extldflags=-Wl,-z,max-page-size=16384" ;;
    esac
    mkdir -p "$out"
    echo "building $abi ($goarch${extra:+ $extra})"
    # A failed build must not leave the previous kernel behind for the caller to
    # stamp as this build's: remove it first, and check go's status explicitly.
    # This function is called in a `||` list, where `set -e` does not apply, so
    # an unchecked `go build` failure would be swallowed.
    rm -f "$out/libthrone.so"
    if ! env GOOS=android GOARCH="$goarch" GOARM="${extra#GOARM=}" CGO_ENABLED=1 GOTOOLCHAIN=local \
        CC="$TOOLCHAIN/$cc" \
        "$GO" build -buildmode=c-shared -trimpath -tags "$TAGS" -ldflags "$ldflags" \
        "${PGO_FLAGS[@]}" \
        -o "$out/libthrone.so" ./cgoentry; then
        echo "error: the c-shared build of $abi failed; no kernel was produced" >&2
        return 1
    fi
    stage_libcpp "$abi" "$out"
}

# The C++ runtime cronet needs, one copy per ABI beside the kernel it serves.
# TOOLCHAIN already resolved the prebuilt platform, so its sysroot is one step up.
stage_libcpp() {
    local abi="$1" out="$2"
    [ "$LINKS_CRONET" = 1 ] || return 0
    local triple
    case "$abi" in
        arm64-v8a) triple=aarch64-linux-android ;;
        armeabi-v7a) triple=arm-linux-androideabi ;;
        x86_64) triple=x86_64-linux-android ;;
        *) echo "error: no libc++ triple for ABI $abi" >&2; return 2 ;;
    esac
    local libcpp="${TOOLCHAIN%/bin}/sysroot/usr/lib/$triple/libc++_shared.so"
    if [ ! -f "$libcpp" ]; then
        echo "error: cronet is linked (with_naive_outbound) but $libcpp is missing;" >&2
        echo "       the kernel would fail dlopen on _ZdlPv at startup" >&2
        return 2
    fi
    cp "$libcpp" "$out/libc++_shared.so"
    echo "staged libc++_shared.so for $abi (cronet)"
}

ABIS="${ABIS:-arm64-v8a}"
CORE_JOBS="${CORE_JOBS:-1}"
case "$CORE_JOBS" in
    ''|*[!0-9]*) echo "error: CORE_JOBS must be a positive integer" >&2; exit 2 ;;
esac
[ "$CORE_JOBS" -ge 1 ] || { echo "error: CORE_JOBS must be at least 1" >&2; exit 2; }

build_requested_abi() {
    local abi="$1"
    case "$abi" in
        arm64-v8a) build_abi "$abi" arm64 aarch64-linux-android24-clang ;;
        armeabi-v7a) build_abi "$abi" arm armv7a-linux-androideabi24-clang GOARM=7 ;;
        x86_64) build_abi "$abi" amd64 x86_64-linux-android24-clang ;;
        *) echo "error: unknown ABI $abi" >&2; return 2 ;;
    esac
}

IFS=',' read -r -a requested <<< "$ABIS"
if [ "$CORE_JOBS" -le 1 ]; then
    for abi in "${requested[@]}"; do
        build_requested_abi "$abi" || exit $?
    done
else
    # Each ABI is an independent cgo build with its own GOARCH cache. CORE_JOBS
    # caps how many run at once: peak memory is that many builds, so keep it low
    # in constrained CI containers and raise it on a workstation (CORE_JOBS=3).
    status=0
    pids=()
    for abi in "${requested[@]}"; do
        build_requested_abi "$abi" &
        pids+=("$!")
        # At the cap, reap the oldest build before starting the next one.
        while [ "${#pids[@]}" -ge "$CORE_JOBS" ]; do
            if ! wait "${pids[0]}"; then status=1; fi
            pids=("${pids[@]:1}")
        done
    done
    # Drain whatever is still running, keeping any failure.
    for pid in "${pids[@]}"; do
        if ! wait "$pid"; then status=1; fi
    done
    [ "$status" -eq 0 ] || exit 1
fi

echo "built c-shared kernel from $THRONE_DIR into $DEST"
