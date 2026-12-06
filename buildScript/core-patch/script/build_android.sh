#!/bin/bash
set -euo pipefail

# Android AAR of core/mobile via the sagernet gomobile fork (gomobile + gobind on PATH, JDK 17,
# ANDROID_HOME/ANDROID_NDK_HOME set). No protoc step: core/mobile does not import gen.
# Run from the Throne checkout root: the checks below name a missing toolchain or checkout
# instead of letting a build succeed with the wrong one.
#
# Fork overlay (buildScript/apply-core-patch.sh): upstream also builds with_gvisor, which compiles
# sing-tun's gVisor and mixed stacks into the AAR. This fork's TUN inbound leaves `stack` unset, so
# sing-tun's own "go" stack is what runs, and the JNI/Android side never selects gvisor or mixed;
# keeping them only bloated libthrone.so (the largest item in the APK). The tag stays off so the
# binary carries sing-tun's go and system stacks only. Re-add `with_gvisor` here if a stack picker
# is ever exposed.
TAGS="with_quic,with_wireguard,with_utls,with_clash_api,with_openvpn,with_openconnect,with_naive_outbound,badlinkname,tfogo_checklinkname0"
TARGET="android/arm64,android/arm,android/amd64"
DEST=${DEST:-$PWD/deployment/android}

[ -d core/mobile ] || {
  echo "error: run from the Throne checkout root (core/mobile is missing under $PWD)" >&2
  exit 2
}
command -v go >/dev/null 2>&1 || { echo "error: go not on PATH" >&2; exit 2; }
command -v gomobile >/dev/null 2>&1 || {
  echo "error: gomobile not on PATH (the sagernet fork is required; see core/go.mod)" >&2
  exit 2
}
echo "go: $(go version)"
echo "gomobile: $(command -v gomobile)"
# The go directive is the toolchain the pinned module graph was verified with; go itself
# refuses an older one, so printing it explains any version mismatch in a build log.
GO_DIRECTIVE="$(awk '$1 == "go" { print $2; exit }' core/go.mod)"
if [ -n "$GO_DIRECTIVE" ]; then
  echo "core/go.mod go directive: $GO_DIRECTIVE"
fi

# -s -w strips the ELF symbol table and DWARF. Go profiles still resolve function names from
# pclntab, but Play Console native stack traces cannot be symbolised without the unstripped
# library: build with KEEP_SYMBOLS=1 and archive that .so with the release.
STRIP_FLAGS="-s -w"
if [ "${KEEP_SYMBOLS:-0}" = "1" ]; then
  STRIP_FLAGS=""
  echo "KEEP_SYMBOLS=1: building unstripped (larger .so, symbolisable native crashes)"
fi

# -checklinkname=0 is required by the pinned sing-box: it uses //go:linkname against runtime
# internals and the Go 1.23+ check fails the link closed without it. It is scoped to this build
# recipe, so a Go upgrade must re-verify the pin (buildScript/README.md).
LDFLAGS="$STRIP_FLAGS -checklinkname=0"

mkdir -p "$DEST"

#### Go: core/mobile -> ThroneCore.aar ####
pushd core
VERSION_SINGBOX=$(go list -m -f '{{.Version}}' github.com/sagernet/sing-box 2>/dev/null || true)
# A filesystem replace (local-fork validation) reports no version; a sentinel keeps
# the reported kernel version from being empty.
if [ -z "${VERSION_SINGBOX:-}" ]; then
  VERSION_SINGBOX="unknown"
  echo "warning: sing-box module version is empty (filesystem replace?); reporting 'unknown'" >&2
fi
gomobile bind -v -o "$DEST/ThroneCore.aar" -target "$TARGET" -androidapi 24 -javapkg=io.throneproj -libname=throne -trimpath \
  -ldflags "$LDFLAGS -X github.com/sagernet/sing-box/constant.Version=${VERSION_SINGBOX} -X runtime.godebugDefault=multipathtcp=0" \
  -tags "$TAGS" ./mobile
popd
