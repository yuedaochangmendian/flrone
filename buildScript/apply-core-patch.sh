#!/usr/bin/env bash
# Apply the self-owned kernel bridge to a Throne checkout.
#
# This is an overlay, not a set of side files. Copying into core/ overwrites any
# upstream file of the same relative path. The overlay owns:
#   core/mobile/   the bridge itself
#                  action.go        the action dispatcher, extended with the FFI entry points
#                  bridge_calls.go  the throne_* C ABI exports
#                  test.go          upstream verbatim, except StartSpeedTest and StartURLTest
#                                   resolving the running box when a TestCurrent request
#                                   arrives with a nil instance (ffiMode: the box is built on
#                                   Dart's side, so the gobind entry has no handle to pass)
#                  instance.go, log.go, context.go, mobile.go
#                                   upstream minus the Xray sidecar (see below)
#                  host_call.go, host_test_hub.go, routetest.go
#                                   upstream plus the JSON host-call surface
#                  Every other file here is new (bridge_runtime.go, dartbridge.go, the
#                  *_actions.go handlers, profiles_doc.go, bridge_symbols.h,
#                  dartbridge/include/).
#   core/internal/ the Xray sidecar removal, in files whose Xray blocks are cut out of a
#                  full copy: rpc/{lifecycle,state,testenv,egress,scan,speedtest,
#                  servicetest,urltest,routetest}, probe/dnstunnel, testenv/testenv,
#                  boxmain/create, elevation/protocol_windows, scan/dns, diagnostics,
#                  rulesets/rulesets, routetest/routetest, warpprobe/warpprobe,
#                  vpnauth/vpnauth, rpc/systemresolvers, rulematch/rulematch
#   core/main.go   upstream minus the Xray version line and the xray distro registration
#   core/gen/libcore.proto
#                  the desktop RPC contract minus the per-request Xray fields
#   script/build_android.sh  upstream's gomobile invocation, with with_gvisor dropped
#                  (this fork runs sing-tun's own stack; see the file's comment)
#
# The overlay cannot express removals, so core-patch/remove-xray.py deletes the
# trees nothing would compile against any more (internal/xray, internal/xraydns,
# internal/distro/all, mobile/xray.go) and then proves no file under core/ still
# imports xtls/xray-core. It runs AFTER the copy, so an overlay file cannot
# resurrect them.
#
# gobind's generated Java surface is unchanged in SHAPE: the overlay exports no new
# symbols and renames none, so Mobile, Instance and TestRequest keep the methods and
# fields Kotlin already compiles against. Only StartSpeedTest's behaviour differs -
# gobind binds Mobile.startSpeedTest to it, and in FFI mode Kotlin starts no
# Instance, so the live box is reached through the registry instead of a handle.
#
# What the overlay adds is the throne_* C ABI that Dart's dart:ffi layer and the
# core JNI shim call.
#
# A shape change upstream (a renamed field, a new handler signature) does not merge:
# the overlay file wins and the build breaks. When THRONE_CORE_REF moves, diff these
# files against the new checkout before bumping the pin.
set -euo pipefail

THONE_DIR="${1:?usage: apply-core-patch.sh <throne-checkout>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# A Windows checkout may resolve python3 to the Microsoft Store alias, which is
# `command -v`-visible but exits 49 without running anything; probe before use.
if [ -z "${PYTHON:-}" ]; then
    if python3 -c 'pass' >/dev/null 2>&1; then
        PYTHON=python3
    elif python -c 'pass' >/dev/null 2>&1; then
        PYTHON=python
    else
        echo "error: no working python3/python on PATH" >&2
        exit 2
    fi
fi

test -d "$THONE_DIR/core/mobile" || {
    echo "error: $THONE_DIR does not look like a Throne checkout (no core/mobile)" >&2
    exit 2
}
test -d "$THONE_DIR/script" || {
    echo "error: $THONE_DIR has no script/ directory (the AAR build script lives there)" >&2
    exit 2
}

# Prove the checkout is at the pinned commit before overlaying it, so a stale
# checkout cannot silently produce a kernel that does not match THRONE_CORE_REF.
# A tarball checkout (tools/local-build/local-inputs.sh) has no .git and is
# skipped; ALLOW_CORE_REF_MISMATCH=1 is the escape hatch for the documented
# local-fork flow.
if [ "${ALLOW_CORE_REF_MISMATCH:-0}" != "1" ] && [ -d "$THONE_DIR/.git" ]; then
    expected_ref="$(sed -n 's/^THRONE_CORE_REF=//p' "$HERE/../nb4a.properties" | tr -d '\r[:space:]')"
    actual_ref="$(git -C "$THONE_DIR" rev-parse HEAD 2>/dev/null || true)"
    if [ -n "$expected_ref" ] && [ -n "$actual_ref" ] && [ "$actual_ref" != "$expected_ref" ]; then
        echo "error: $THONE_DIR is at $actual_ref, not the pinned THRONE_CORE_REF=$expected_ref" >&2
        echo "       set ALLOW_CORE_REF_MISMATCH=1 for the documented local-fork flow" >&2
        exit 2
    fi
fi

# Authoritative sync, not cp -R: a file the overlay drops must disappear from
# the target, or an incremental checkout keeps its code (and, for an action file,
# its registered handler) alive. The manifest records what the overlay installed,
# so only overlay-owned paths are pruned — never the upstream checkout's files.
"$PYTHON" "$HERE/core-patch/sync-overlay.py" \
    "$HERE/core-patch/core" "$THONE_DIR/core" "$THONE_DIR/.flrone-overlay-core.manifest"
"$PYTHON" "$HERE/core-patch/sync-overlay.py" \
    "$HERE/core-patch/script" "$THONE_DIR/script" "$THONE_DIR/.flrone-overlay-script.manifest"

# Pre-manifest legacy only. The sync above prunes any file the overlay drops, so
# a NEW retirement needs no entry here. These names were installed by the older
# `cp -R` flow, before any manifest existed, so the sync has no record of them and
# cannot know they were overlay-owned. Keep this list until every checkout has
# been re-applied at least once; do not add to it.
rm -f "$THONE_DIR/core/mobile/scan_actions.go" \
      "$THONE_DIR/core/mobile/scan_actions_test.go" \
      "$THONE_DIR/core/mobile/profile_migrate_xray.go" \
      "$THONE_DIR/core/mobile/profile_migrate_xray_test.go" \
      "$THONE_DIR/core/mobile/managed_config.go" \
      "$THONE_DIR/core/mobile/managed_config_test.go" \
      "$THONE_DIR/core/mobile/managed_template.go" \
      "$THONE_DIR/core/mobile/managed_build_test.go" \
      "$THONE_DIR/core/mobile/profile_xray_convert.go" \
      "$THONE_DIR/core/mobile/xray_compat_shim.go"

# Deletions last: the overlay above must not be able to put the sidecar back.
rm -rf "$THONE_DIR/core/utls"
"$PYTHON" "$HERE/core-patch/remove-xray.py" "$THONE_DIR"

# The speedtest server list is fetched through the box's dialer; upstream's 8s
# allowance expires on a proxied fetch and reports a closed connection instead of
# a timeout. One constant in a Throne-owned file, patched in place so the file is
# not shadowed wholesale.
"$PYTHON" "$HERE/core-patch/tune-probe-timeout.py" "$THONE_DIR"

# The kernel: github.com/yuedaochangmendian/sbextend, the MiChongs xiaoba fork of
# throneproj/sing-box (alpha.16 base) with MiChongs REALITY / XHTTP /
# VLESS-encryption and the v2ray/mKCP transport, plus the flrone patch this app
# needs (protocol/group/autoselector*.go registered in include/registry.go,
# constant.TypeAutoSelector, option.AutoSelector*, adapter.DialFailureListener,
# trafficcontrol.Manager.TotalOutbound). Published at tag
# v1.15.0-alpha.16-xiaobaf14g.2-flrone.1 on branch flrone/xiaobaf14g.2. It is the
# only kernel.
#
# The fork replaces a whole family of sagernet modules with MiChongs/reF1nd forks
# (wazero, quic-go, sing, sing-anytls, sing-quic, sing-snell, sing-tun, tailscale,
# wireguard-go, easytier-go and every cronet-go module). A replace in a
# dependency's go.mod is ignored, so EVERY one of them is repeated in core/go.mod
# below (see REPLACES): omitting any single line silently resolves that module to
# the wrong fork and breaks the build.
#
# Three of those pins (reF1nd/sing, reF1nd/sing-tun, reF1nd/tailscale) are NOT
# resolvable from the module proxy: the pinned commits are on no advertised ref
# (a full refs/heads + refs/tags fetch reports "unknown revision", and goproxy.cn
# 404s all three). Their source trees are shipped in core-patch/localmods and
# replaced by filesystem path, exactly like the uTLS fork, so a build never needs
# the network or an unauthored ref.
#
# These are parameters so the pin is reproducible from CI, never a hard-coded
# absolute path:
#   SINGBOX_FORK_REPO          git module path of the fork (default: public repo)
#   SINGBOX_FORK_VERSION       published tag/commit of the fork
#   SINGBOX_FORK_UTLS_VERSION  provenance of the uTLS source mirrored into core-patch/utls
# For LOCAL validation of an unpublished tree, override SINGBOX_FORK_REPO with a
# filesystem path (a path replace takes no version; the script drops it):
#   SINGBOX_FORK_REPO=E:/hu/Temp/kernel-port/michongs-xiaoba \
#   bash buildScript/apply-core-patch.sh <throne-checkout>
SINGBOX_FORK_REPO="${SINGBOX_FORK_REPO:-github.com/yuedaochangmendian/sbextend}"
SINGBOX_FORK_VERSION="${SINGBOX_FORK_VERSION:-v1.15.0-alpha.16-xiaobaf14g.2-flrone.1}"
SINGBOX_FORK_UTLS_VERSION="${SINGBOX_FORK_UTLS_VERSION:-v0.0.0-20261204161730-77cc72a5b3e6}"

# Ship the MiChongs uTLS fork as source inside core/ so the go.mod can replace
# github.com/metacubex/utls with the filesystem path ./utls. buildScript/core-patch/utls
# is a copy of github.com/MiChongs/utls at the commit the sing-box fork pins
# (77cc72a5b3e6); re-copy it whenever SINGBOX_FORK_UTLS_VERSION changes.
mkdir -p "$THONE_DIR/core/utls"
cp -R "$HERE/core-patch/utls/." "$THONE_DIR/core/utls/"
# Same for the three reF1nd modules the proxy cannot serve (see above).
mkdir -p "$THONE_DIR/core/localmods"
cp -R "$HERE/core-patch/localmods/." "$THONE_DIR/core/localmods/"

CORE_GO_MOD="$THONE_DIR/core/go.mod"
CORE_GO_SUM="$THONE_DIR/core/go.sum"
test -f "$CORE_GO_MOD" || {
    echo "error: $THONE_DIR/core/go.mod is missing" >&2
    exit 2
}
# Rewrite one replace directive in core/go.mod, or append it when the module has
# no line yet. An already-exact line is left untouched, so a re-apply keeps the
# file byte-identical.
make_replace_line() {
    # A go.mod replace to a filesystem path carries no version; a module
    # replace carries the pinned version.
    if [ -n "$3" ]; then
        printf 'replace %s => %s %s' "$1" "$2" "$3"
    else
        printf 'replace %s => %s' "$1" "$2"
    fi
}

set_replace() {
    local module="$1" target="$2" version="$3"
    local line blockline
    line="$(make_replace_line "$module" "$target" "$version")"
    # Exact top-level line present -> no change (keeps a re-apply byte-identical).
    if grep -qxF "$line" "$CORE_GO_MOD"; then
        return 0
    fi
    if [ -n "$version" ]; then
        blockline="\t${module} => ${target} ${version}"
    else
        blockline="\t${module} => ${target}"
    fi
    # Replace a matching directive whether it is a top-level `replace mod => ...`
    # line or an entry inside a `replace ( ... )` block. Never touches
    # require()/other blocks. Matched by a literal
    # module prefix (no regex), so paths with regex metacharacters are safe.
    if awk -v mod="$module" -v single="$line" -v block="$blockline" '
        function ismod(x,   c) {
            if (index(x, mod) != 1) return 0
            c = substr(x, length(mod) + 1, 1)
            return (c == "" || c == " " || c == "\t")
        }
        {
            t = $0
            sub(/^[[:space:]]+/, "", t)
            if (in_block) {
                if (t ~ /^[)]/) { in_block = 0; print; next }
                if (ismod(t)) { print block; done = 1; next }
                print; next
            }
            if (t ~ /^replace[[:space:]]*[(]/) { in_block = 1; print; next }
            if (t ~ /^replace[[:space:]]/) {
                u = t
                sub(/^replace[[:space:]]+/, "", u)
                if (ismod(u)) { print single; done = 1; next }
            }
            print
        }
        END { if (!done) exit 3 }
    ' "$CORE_GO_MOD" > "$CORE_GO_MOD.tmp"; then
        mv "$CORE_GO_MOD.tmp" "$CORE_GO_MOD"
        return 0
    fi
    rm -f "$CORE_GO_MOD.tmp"
    printf '\n%s\n' "$line" >>"$CORE_GO_MOD"
}

# The kernel's replace set. A replace in a dependency's go.mod is ignored, so
# every fork the kernel declares for itself has to be repeated here. The three
# reF1nd modules the proxy cannot serve are replaced by their in-tree copies.
# A filesystem path (local validation) takes no version in a go.mod replace;
# a published git module needs the pinned tag.
case "$SINGBOX_FORK_REPO" in
    /*|[A-Za-z]:*) FORK_ENTRY_VERSION="" ;;
    *) FORK_ENTRY_VERSION="${SINGBOX_FORK_VERSION}" ;;
esac
REPLACES=(
    "github.com/sagernet/sing-box ${SINGBOX_FORK_REPO} ${FORK_ENTRY_VERSION}"
    "github.com/metacubex/utls ./utls"
    "github.com/sagernet/sing ./localmods/sing"
    "github.com/sagernet/sing-tun ./localmods/sing-tun"
    "github.com/sagernet/tailscale ./localmods/tailscale"
    "github.com/metacubex/wazero github.com/MiChongs/wazero v0.0.0-20261028034105-3ae26daa8d18"
    "github.com/sagernet/quic-go github.com/MiChongs/quic-go v0.0.0-20261204162519-81312d1c3b4f"
    "github.com/sagernet/sing-anytls github.com/reF1nd/sing-anytls v0.0.0-20261203092544-35fb4d9a68e8"
    "github.com/sagernet/sing-quic github.com/MiChongs/sing-quic v0.0.0-20261204163302-d7c76dc4dd9b"
    "github.com/sagernet/sing-snell github.com/reF1nd/sing-snell v0.0.0-20261203075542-b932e92962e3"
    "github.com/sagernet/wireguard-go github.com/reF1nd/wireguard-go v0.0.8-0.20261126060006-feba8217c4a5"
    "github.com/easytier/easytier/easytier-go github.com/MiChongs/easytier-go v0.0.0-20261028041007-78dad22f2199"
    "github.com/sagernet/cronet-go github.com/MiChongs/cronet-go v0.0.0-20261029142055-d20ca2de32ca"
    "github.com/sagernet/cronet-go/all github.com/MiChongs/cronet-go/all v0.0.0-20261029142055-d20ca2de32ca"
    "github.com/sagernet/cronet-go/lib/android_386 github.com/MiChongs/cronet-go/lib/android_386 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/android_amd64 github.com/MiChongs/cronet-go/lib/android_amd64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/android_arm github.com/MiChongs/cronet-go/lib/android_arm v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/android_arm64 github.com/MiChongs/cronet-go/lib/android_arm64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/darwin_amd64 github.com/MiChongs/cronet-go/lib/darwin_amd64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/darwin_arm64 github.com/MiChongs/cronet-go/lib/darwin_arm64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/ios_amd64_simulator github.com/MiChongs/cronet-go/lib/ios_amd64_simulator v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/ios_arm64 github.com/MiChongs/cronet-go/lib/ios_arm64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/ios_arm64_simulator github.com/MiChongs/cronet-go/lib/ios_arm64_simulator v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_386 github.com/MiChongs/cronet-go/lib/linux_386 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_386_musl github.com/MiChongs/cronet-go/lib/linux_386_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_amd64 github.com/MiChongs/cronet-go/lib/linux_amd64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_amd64_musl github.com/MiChongs/cronet-go/lib/linux_amd64_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_arm github.com/MiChongs/cronet-go/lib/linux_arm v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_arm64 github.com/MiChongs/cronet-go/lib/linux_arm64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_arm64_musl github.com/MiChongs/cronet-go/lib/linux_arm64_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_arm_musl github.com/MiChongs/cronet-go/lib/linux_arm_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_loong64 github.com/MiChongs/cronet-go/lib/linux_loong64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_loong64_musl github.com/MiChongs/cronet-go/lib/linux_loong64_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_mips64le github.com/MiChongs/cronet-go/lib/linux_mips64le v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_mipsle github.com/MiChongs/cronet-go/lib/linux_mipsle v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_mipsle_musl github.com/MiChongs/cronet-go/lib/linux_mipsle_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_riscv64 github.com/MiChongs/cronet-go/lib/linux_riscv64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/linux_riscv64_musl github.com/MiChongs/cronet-go/lib/linux_riscv64_musl v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/tvos_amd64_simulator github.com/MiChongs/cronet-go/lib/tvos_amd64_simulator v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/tvos_arm64 github.com/MiChongs/cronet-go/lib/tvos_arm64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/tvos_arm64_simulator github.com/MiChongs/cronet-go/lib/tvos_arm64_simulator v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/windows_amd64 github.com/MiChongs/cronet-go/lib/windows_amd64 v0.0.0-20261029141354-a34df4d40fe1"
    "github.com/sagernet/cronet-go/lib/windows_arm64 github.com/MiChongs/cronet-go/lib/windows_arm64 v0.0.0-20261029141354-a34df4d40fe1"
)
case "$SINGBOX_FORK_REPO" in
    /*|[A-Za-z]:*) FORK_NOSUMDB='github.com/MiChongs/*,github.com/reF1nd/*' ;;
    *) FORK_NOSUMDB="${SINGBOX_FORK_REPO},github.com/MiChongs/*,github.com/reF1nd/*" ;;
esac

# Make the sumdb bypass (and module mode) apply to every Go invocation in this
# script (tidy and any nested build), not only `go mod tidy`. Preserve caller
# values and only add -mod=mod when the caller did not pick a -mod flag.
export GONOSUMDB="${GONOSUMDB:+$GONOSUMDB,}${FORK_NOSUMDB}"
export GOPRIVATE="${GOPRIVATE:+$GOPRIVATE,}${FORK_NOSUMDB}"
case " ${GOFLAGS:-} " in
    *" -mod="*) ;;
    *) export GOFLAGS="${GOFLAGS:+$GOFLAGS }-mod=mod" ;;
esac

# A re-apply over an already-patched checkout (the cached local tree, or a
# second invocation in one CI step) normally changes nothing: every replace line
# already names the pinned fork. `go mod tidy` there only re-resolves a graph
# that go.sum already completes, at the cost of a module-proxy round trip, so it
# is skipped -- but only when every line matches exactly AND go.sum exists. Any
# doubt (a fresh Throne checkout, a dropped go.sum, a changed pin) runs it, and
# FORCE_GO_MOD_TIDY=1 always runs it.
REPLACES_UP_TO_DATE=true
for entry in "${REPLACES[@]}"; do
    read -r module target version <<<"$entry"
    if ! grep -qxF "$(make_replace_line "$module" "$target" "$version")" "$CORE_GO_MOD"; then
        REPLACES_UP_TO_DATE=false
        break
    fi
done
for entry in "${REPLACES[@]}"; do
    read -r module target version <<<"$entry"
    set_replace "$module" "$target" "$version"
done
if [ "$REPLACES_UP_TO_DATE" = true ] \
    && [ -s "$CORE_GO_SUM" ] && [ "${FORCE_GO_MOD_TIDY:-0}" != 1 ] \
    && ( cd "$THONE_DIR/core" && env GOFLAGS= go list -mod=readonly -m all >/dev/null 2>&1 ); then
    echo "go.mod already carries every replace line and a complete module graph was verified; skipped go mod tidy (FORCE_GO_MOD_TIDY=1 runs it)"
else
    mod_sum_before="$(sha256sum "$CORE_GO_MOD" "$CORE_GO_SUM" 2>/dev/null | sha256sum | cut -d' ' -f1)"
    (
        cd "$THONE_DIR/core"
        # Keep sumdb verification for upstream modules; only the self-owned forks
        # are not in sum.golang.org. The proxy can be briefly unavailable after a
        # new tag.
        for attempt in 1 2 3; do
            if go mod tidy; then
                break
            fi
            if [ "$attempt" = "3" ]; then
                echo "error: go mod tidy failed three times" >&2
                exit 1
            fi
            sleep 5
        done
    )
    mod_sum_after="$(sha256sum "$CORE_GO_MOD" "$CORE_GO_SUM" 2>/dev/null | sha256sum | cut -d' ' -f1)"
    if [ "$mod_sum_before" = "$mod_sum_after" ]; then
        echo "go mod tidy left go.mod/go.sum unchanged"
    else
        echo "go mod tidy rewrote go.mod/go.sum (the resolved pin graph changed; review it)"
    fi
fi
echo "patched $THONE_DIR/core/go.mod: sing-box => ${SINGBOX_FORK_REPO} ${FORK_ENTRY_VERSION} (MiChongs/xiaoba fork: reality/xhttp/encryption/mkcp);"
echo "        utls => ./utls (${SINGBOX_FORK_UTLS_VERSION}); sing/sing-tun/tailscale => ./localmods/* (their pinned refs are not served by any proxy); wazero/quic-go/sing-anytls/sing-quic/sing-snell/wireguard-go/easytier-go/cronet-go => MiChongs/reF1nd forks"

echo "patched $THONE_DIR/core/mobile: overlaid action.go, bridge_calls.go, test.go,"
echo "        instance.go, log.go, context.go, mobile.go, host_call.go, host_test_hub.go,"
echo "        routetest.go; added bridge_runtime.go, dartbridge.go, profiles_doc.go,"
echo "        *_actions.go, bridge_symbols.h, dartbridge/include/"
echo "patched $THONE_DIR/core: Xray sidecar removed (internal/xray, internal/xraydns,"
echo "        internal/distro/all, mobile/xray.go); main.go, gen/libcore.proto and the"
echo "        internal packages that started or tracked it overlaid without it"
echo "patched $THONE_DIR/script: overlaid build_android.sh (sing-tun stacks only, no with_gvisor)"
