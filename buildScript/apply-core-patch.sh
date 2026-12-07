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
#                  boxmain/create, elevation/protocol_windows, scan/dns, diagnostics
#   core/main.go   upstream minus the Xray version line and the xray distro registration
#   core/gen/libcore.proto
#                  the desktop RPC contract minus the per-request Xray fields
#   script/build_android.sh  upstream's gomobile invocation, with with_gvisor dropped
#                  (this fork runs sing-tun's own stack; see the file's comment)
#
# The overlay cannot express removals, so core-patch/remove-xray.py deletes the
# trees nothing would compile against any more (internal/xray, internal/xraydns,
# internal/distro/all, mobile/xray.go) and then proves no file under core/ still imports
# xtls/xray-core. It runs AFTER the copy, so an overlay file cannot resurrect them.
#
# gobind's generated Java surface is unchanged in SHAPE: the overlay exports no new
# symbols and renames none, so Mobile, Instance and TestRequest keep the methods and
# fields Kotlin already compiles against. Only StartSpeedTest's behaviour differs —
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

cp -R "$HERE/core-patch/core/." "$THONE_DIR/core/"
cp -R "$HERE/core-patch/script/." "$THONE_DIR/script/"

# Files retired from the overlay. The copy above cannot delete them, so an
# incremental checkout would keep their code (and, for an action file, its
# registered handler) alive after the overlay dropped it.
rm -f "$THONE_DIR/core/mobile/scan_actions.go" \
      "$THONE_DIR/core/mobile/scan_actions_test.go"

# Deletions last: the overlay above must not be able to put the sidecar back.
# A previous michongs run may have left core/utls; it is copied AFTER this scan, so
# remove the stale tree first or remove-xray.py sees its comments and refuses.
rm -rf "$THONE_DIR/core/utls"
"$PYTHON" "$HERE/core-patch/remove-xray.py" "$THONE_DIR"

# Kernel selection. ext (the default) keeps the maintained sing-box-ext fork;
# michongs switches to the flrone fork (github.com/yuedaochangmendian/sbextend,
# a throneproj alpha.16 base + MiChongs reality/xhttp/encryption) and repeats
# every fork that fork's go.mod replaces -- a replace in a dependency's go.mod
# is ignored, so it has to be repeated here. The environment wins, then
# nb4a.properties, then ext.
THRONE_KERNEL="${THRONE_KERNEL:-}"
if [ -z "$THRONE_KERNEL" ] && [ -f "$HERE/../nb4a.properties" ]; then
    THRONE_KERNEL="$(sed -n 's/^THRONE_KERNEL=//p' "$HERE/../nb4a.properties" | tr -d '\r[:space:]')"
fi
THRONE_KERNEL="${THRONE_KERNEL:-ext}"
case "$THRONE_KERNEL" in
    ext|michongs) ;;
    *)
        echo "error: THRONE_KERNEL must be ext or michongs (got '$THRONE_KERNEL')" >&2
        exit 2
        ;;
esac

# Ship the michongs uTLS fork as source inside core/ so its go.mod can replace
# github.com/metacubex/utls with the filesystem path ./utls and the APK kernel
# build never fetches the uTLS mirror. Keep buildScript/core-patch/utls in sync
# with the kernel fork's third_party/utls. The ext kernel keeps upstream uTLS,
# so remove a stale tree a previous michongs run may have left behind.
if [ "$THRONE_KERNEL" = ext ]; then
    rm -rf "$THONE_DIR/core/utls"
else
    mkdir -p "$THONE_DIR/core/utls"
    cp -R "$HERE/core-patch/utls/." "$THONE_DIR/core/utls/"
fi

# The kernel itself: ThroneCore's pinned sing-box lacks VLESS encryption, XHTTP
# and mKCP; the public fork carries the same Throneproj base (so the TUN/router
# additions stay) plus those transports and REALITY authentication, built from the
# v1.15.0-ext.9 tag. The existing Throneproj replace line is rewritten in place; a
# checkout without one gets the line appended. The fork tag is not in sum.golang.org
# yet, so GONOSUMDB scopes the checksum bypass to it; upstream modules stay verified.
# go.mod/go.sum are tidied here so the later go build and go test see a complete graph.
# The Throne 8cf3333e (1.5.0 dev) dependency set moves sing-box to 75157d58
# (alpha.16), so this pin needs fork tag ext.12 rebased on that base (ext.11's
# alpha.13 base predates the new sing-tun/quic APIs).
SINGBOX_EXT_VERSION="${SINGBOX_EXT_VERSION:-v1.15.0-ext.12}"
# The fork also replaces sagernet/sing with its own Throneproj fork (the pin's is
# the unrelated shtorm-7 one). A replace in a dependency's go.mod is ignored, so it
# has to be repeated here: the shtorm-7 fork predates the Notice logger, the mmap
# matchers and sing-tun's PacketOffload, and the kernel does not compile against it.
# Keep this version equal to the replace line in sing-box-ext's own go.mod.
SING_FORK_VERSION="${SING_FORK_VERSION:-v0.9.4-0.20261201175423-6d72dec7be91}"
# Kernel fork pin (THRONE_KERNEL=michongs). f1 built a writable fork of
# throneproj/sing-box 75157d58 (alpha.16, keeps systemdns/warpmasque) with
# MiChongs REALITY / XHTTP / VLESS-encryption ported (michongs.3 added NOTICE/
# source headers, ported tests and robustness; michongs.4 enables with_xhttp in
# the default/make tags, fixes the v2raykcp listener race + dialer hang, and adds
# mkcp/kcp to DescribeSchema), published as
# github.com/yuedaochangmendian/sbextend (tag v1.15.0-alpha.16-michongs.7,
# commit d665020; .8 accepts the default xhttp session_id_length (0) after the
# .5 bounds check regressed it, and adds NOTICE provenance + parser/fuzz tests; .7 adds h3+utls support, clone/SNI fixes, xhttp ctx/CORS/schema/
# plugin-registry fixes, KCP race/random fixes and the libthrone version leak fix;
# previous: .5 fixed the reality short_id panic, the xhttp
# session_id_length OOM/hang and the KCP tti divide-by-zero; .6 bounds the
# KCP/XHTTP/0-RTT DoS surfaces, fixes the KCP+TLS first-datagram handshake and
# duplicate-session teardown, and uses crypto/rand for identifiers).
# The michongs branch points sing-box at that fork instead of
# MiChongs/sing-box directly. The dependency set matches f1: only utls comes
# from MiChongs/utls; sing stays on throneproj/sing (alpha.16), and quic-go /
# sing-quic / sing-tun / sing-anytls / sing-snell keep the alpha.16
# sagernet/throneproj versions (a replace in a dependency cannot express them).
#
# These are parameters so the pin is reproducible from CI, never a hard-coded
# absolute path:
#   SINGBOX_FORK_REPO          git module path of the fork (default: public repo)
#   SINGBOX_FORK_VERSION       published tag/commit of the fork
#   SINGBOX_FORK_UTLS_VERSION  provenance of the uTLS source mirrored into core-patch/utls
# For LOCAL validation of an unpublished tree, override SINGBOX_FORK_REPO with a
# filesystem path (a path replace takes no version; the script drops it):
#   SINGBOX_FORK_REPO=E:/hu/Temp/kernel-port/flrone-sing-box \
#   THRONE_KERNEL=michongs bash buildScript/apply-core-patch.sh <throne-checkout>
SINGBOX_FORK_REPO="${SINGBOX_FORK_REPO:-github.com/yuedaochangmendian/sbextend}"
SINGBOX_FORK_VERSION="${SINGBOX_FORK_VERSION:-v1.15.0-alpha.16-michongs.9}"
SINGBOX_FORK_UTLS_VERSION="${SINGBOX_FORK_UTLS_VERSION:-v1.9.0-alpha.1-michongs.2}"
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
        blockline="	${module} => ${target} ${version}"
    else
        blockline="	${module} => ${target}"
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

# Remove a replace directive the selected kernel does not declare. set_replace only
# rewrites the selected kernel's own lines, so a checkout patched for the other kernel
# keeps its fork pins: switching michongs -> ext left the MiChongs utls replace in
# core/go.mod and built the ext kernel against that fork while every stamp still
# described the ext inputs. Returns 0 when a directive was removed, 1 when there was
# none (an awk failure is fatal instead of silently leaving the line).
drop_replace() {
    local module="$1" status=0
    awk -v mod="$module" '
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
                if (ismod(t)) { done = 1; next }
                print; next
            }
            if (t ~ /^replace[[:space:]]*[(]/) { in_block = 1; print; next }
            if (t ~ /^replace[[:space:]]/) {
                u = t
                sub(/^replace[[:space:]]+/, "", u)
                if (ismod(u)) { done = 1; next }
            }
            print
        }
        END { exit(done ? 0 : 3) }
    ' "$CORE_GO_MOD" > "$CORE_GO_MOD.tmp" || status=$?
    if [ "$status" -eq 0 ]; then
        mv "$CORE_GO_MOD.tmp" "$CORE_GO_MOD"
        return 0
    fi
    rm -f "$CORE_GO_MOD.tmp"
    [ "$status" -eq 3 ] || {
        echo "error: could not rewrite $CORE_GO_MOD (awk exit $status)" >&2
        exit 2
    }
    return 1
}

# The kernel's replace set. A replace in a dependency's go.mod is ignored, so
# every fork the selected kernel declares for itself has to be repeated here.
if [ "$THRONE_KERNEL" = ext ]; then
    REPLACES=(
        "github.com/sagernet/sing-box github.com/yuedaochangmendian/sing-box-ext ${SINGBOX_EXT_VERSION}"
        "github.com/sagernet/sing github.com/throneproj/sing ${SING_FORK_VERSION}"
    )
    FORK_NOSUMDB='github.com/yuedaochangmendian/*'
    # Fork pins only the michongs preset declares. A checkout patched for michongs
    # keeps them; the ext kernel must not inherit them (see drop_replace below).
    UNSELECTED_REPLACES=("github.com/metacubex/utls")
else
    # A filesystem path (local validation) takes no version in a go.mod replace;
    # a published git module needs the pinned tag.
    case "$SINGBOX_FORK_REPO" in
        /*|[A-Za-z]:*) FORK_ENTRY_VERSION="" ;;
        *) FORK_ENTRY_VERSION="${SINGBOX_FORK_VERSION}" ;;
    esac
    REPLACES=(
        "github.com/sagernet/sing-box ${SINGBOX_FORK_REPO} ${FORK_ENTRY_VERSION}"
        "github.com/metacubex/utls ./utls"
        "github.com/sagernet/sing github.com/throneproj/sing ${SING_FORK_VERSION}"
    )
    case "$SINGBOX_FORK_REPO" in
        /*|[A-Za-z]:*) FORK_NOSUMDB='github.com/MiChongs/*' ;;
        *) FORK_NOSUMDB="${SINGBOX_FORK_REPO},github.com/MiChongs/*" ;;
    esac
    # Both kernels declare sing-box and sing, so nothing to remove when switching.
    UNSELECTED_REPLACES=()
fi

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
# second invocation in one CI step) normally changes nothing: every selected
# replace line already names the pinned fork. `go mod tidy` there only
# re-resolves a graph that go.sum already completes, at the cost of a
# module-proxy round trip, so it is skipped -- but only when every line matches
# exactly AND go.sum exists. Any doubt (a fresh Throne checkout, a dropped
# go.sum, a changed pin or kernel) runs it, and FORCE_GO_MOD_TIDY=1 always runs it.
# A previous selection's fork pins first: they are not "inputs that did not
# change", they are stale state the selected kernel must not build against.
STALE_REPLACES=false
if [ "${#UNSELECTED_REPLACES[@]}" -gt 0 ]; then
    for module in "${UNSELECTED_REPLACES[@]}"; do
        if drop_replace "$module"; then
            STALE_REPLACES=true
            echo "dropped the leftover $module replace directive (another kernel selection set it)"
        fi
    done
fi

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
if [ "$REPLACES_UP_TO_DATE" = true ] && [ "$STALE_REPLACES" = false ] \
    && [ -s "$CORE_GO_SUM" ] && [ "${FORCE_GO_MOD_TIDY:-0}" != 1 ] \
    && ( cd "$THONE_DIR/core" && env GOFLAGS= go list -mod=readonly -m all >/dev/null 2>&1 ); then
    echo "go.mod already carries every ${THRONE_KERNEL} replace line and a complete module graph was verified; skipped go mod tidy (FORCE_GO_MOD_TIDY=1 runs it)"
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
if [ "$THRONE_KERNEL" = ext ]; then
    echo "patched $THONE_DIR/core/go.mod: sing-box => yuedaochangmendian/sing-box-ext ${SINGBOX_EXT_VERSION};"
    echo "        sing => throneproj/sing ${SING_FORK_VERSION} (the replace the fork declares for itself)"
else
    echo "patched $THONE_DIR/core/go.mod: sing-box => ${SINGBOX_FORK_REPO} ${FORK_ENTRY_VERSION} (flrone f1 fork: MiChongs reality/xhttp/encryption);"
    echo "        utls => ./utls (source copy of ${SINGBOX_FORK_UTLS_VERSION}); sing => throneproj/sing ${SING_FORK_VERSION}"
fi

echo "patched $THONE_DIR/core/mobile: overlaid action.go, bridge_calls.go, test.go,"
echo "        instance.go, log.go, context.go, mobile.go, host_call.go, host_test_hub.go,"
echo "        routetest.go; added bridge_runtime.go, dartbridge.go, profiles_doc.go,"
echo "        *_actions.go, bridge_symbols.h, dartbridge/include/"
echo "patched $THONE_DIR/core: Xray sidecar removed (internal/xray, internal/xraydns,"
echo "        internal/distro/all, mobile/xray.go); main.go, gen/libcore.proto and the"
echo "        internal packages that started or tracked it overlaid without it"
echo "patched $THONE_DIR/script: overlaid build_android.sh (sing-tun stacks only, no with_gvisor)"
