#!/usr/bin/env bash
# Local full-build environment for flrone.
#
#   source tools/local-build/local-env.sh
#   bash tools/local-build/local-env.sh --check   # verify the resolved toolchain only
#   bash tools/local-build/local-inputs.sh        # prepare every build input CI prepares
#   bash tools/local-build/local-release.sh       # signed preview APKs (uploads by default; --build-only to skip)
#   ./gradlew app:testOssDebugUnitTest app:assembleOssDebug
#
# This complements /e/hu/toolchain/env.sh (the shared machine toolchain) with the
# things a full local build needs and the generic env does not pin: the Flutter
# and Go versions CI builds with, and the NDK/Gradle settings the c-shared kernel
# and the Gradle build expect.
#
# Every default lives under one root, LOCAL_TOOLCHAIN_ROOT (E:/hu/toolchain), and
# the version pins are read from the files that own them (the CI actions and
# buildSrc/Helpers.kt), never repeated here. Override any single variable before
# sourcing to use a different install.

LOCAL_BUILD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# --- path helpers ------------------------------------------------------------

# The persisted user variables are Windows paths (E:\...). Bash launchers need
# MSYS paths; Gradle and Java want Windows-style paths with slashes. cygpath
# only exists in MSYS/Cygwin shells: this script is also sourced on Linux CI
# (test_local_env.py), where POSIX paths must pass through untouched.
_msys_path() {
    local value="${1%\"}"
    value="${value#\"}"
    case "$value" in
        [A-Za-z]:[\\/]*)
            if command -v cygpath >/dev/null 2>&1; then
                cygpath -u "$value"
            else
                printf '%s' "$value" | tr '\\' '/'
            fi ;;
        *) printf '%s' "$value" ;;
    esac
}
_win_slash_path() {
    local value="${1%\"}"
    value="${value#\"}"
    case "$value" in
        [A-Za-z]:[\\/]*) printf '%s' "$value" | tr '\\' '/' ;;
        /*)
            if command -v cygpath >/dev/null 2>&1; then
                cygpath -m "$value"
            else
                printf '%s' "$value"
            fi ;;
        *) printf '%s' "$value" ;;
    esac
}

# --- version pins (single source: the files that consume them) ---------------

: "${LOCAL_TOOLCHAIN_ROOT:=E:/hu/toolchain}"
LOCAL_TOOLCHAIN_ROOT="$(_win_slash_path "$LOCAL_TOOLCHAIN_ROOT")"
LOCAL_TOOLCHAIN_MSYS="$(_msys_path "$LOCAL_TOOLCHAIN_ROOT")"

CI_FLUTTER_VERSION="$(sed -n "s/.*flutter-version: '\([^']*\)'.*/\1/p" \
    "$LOCAL_BUILD_ROOT/.github/actions/android-build/action.yml" | head -1)"
CI_GO_VERSION="$(sed -n "s/.*go-version: '\([^']*\)'.*/\1/p" \
    "$LOCAL_BUILD_ROOT/.github/actions/throne-core/action.yml" | head -1)"
CI_NDK_VERSION="$(sed -n 's/.*ndkVersion = "\([^"]*\)".*/\1/p' \
    "$LOCAL_BUILD_ROOT/buildSrc/src/main/kotlin/Helpers.kt" | head -1)"

# --- toolchain locations -----------------------------------------------------
: "${JAVA_HOME:=$LOCAL_TOOLCHAIN_ROOT/jdk21}"
: "${ANDROID_HOME:=$LOCAL_TOOLCHAIN_ROOT/android-sdk}"
: "${ANDROID_SDK_ROOT:=$ANDROID_HOME}"
: "${ANDROID_NDK_HOME:=$ANDROID_HOME/ndk/${CI_NDK_VERSION:-28.2.13676358}}"
: "${GRADLE_USER_HOME:=$LOCAL_TOOLCHAIN_ROOT/gradle-home}"
: "${LOCAL_BUILD_CACHE:=E:/hu/Temp/local-build-cache}"

# Shared caches under the toolchain root when they exist. The Go module/build
# caches hold the pinned kernel's dependencies (several GB) and the Android user
# home holds the AVD/keys; without these defaults a clean shell would miss them
# and download everything again. A preset value always wins.
if [ -d "$LOCAL_TOOLCHAIN_MSYS/go-home" ]; then : "${GOPATH:=$LOCAL_TOOLCHAIN_ROOT/go-home}"; fi
if [ -d "$LOCAL_TOOLCHAIN_MSYS/go-cache" ]; then : "${GOCACHE:=$LOCAL_TOOLCHAIN_ROOT/go-cache}"; fi
if [ -d "$LOCAL_TOOLCHAIN_MSYS/pub-cache" ]; then : "${PUB_CACHE:=$LOCAL_TOOLCHAIN_ROOT/pub-cache}"; fi
if [ -d "$LOCAL_TOOLCHAIN_MSYS/android-home" ]; then : "${ANDROID_USER_HOME:=$LOCAL_TOOLCHAIN_ROOT/android-home}"; fi

# Java must see a Windows path: Flutter/Gradle hand JAVA_HOME to a native
# launcher, which rejects MSYS `/e/...`. Bash tools accept `E:/...` too.
JAVA_HOME="$(_win_slash_path "$JAVA_HOME")"
ANDROID_HOME="$(_win_slash_path "$ANDROID_HOME")"
ANDROID_SDK_ROOT="$(_win_slash_path "$ANDROID_SDK_ROOT")"
ANDROID_NDK_HOME="$(_win_slash_path "$ANDROID_NDK_HOME")"
GRADLE_USER_HOME="$(_win_slash_path "$GRADLE_USER_HOME")"
LOCAL_BUILD_CACHE="$(_msys_path "$LOCAL_BUILD_CACHE")"
# Paths consumed by Flutter/Go/Rust/SQLite accept a Windows path with slashes;
# the same setx quotes leak into them from an older shell. Every caller sources
# this file under `set -u` (local-inputs/local-release/local-stable), so a
# machine that does not preset one of these must not abort the source: normalize
# an empty value, and export only the ones that were actually preset (an empty
# PUB_CACHE/RUSTUP_HOME would override the tool's own default with "").
ANDROID_USER_HOME="$(_win_slash_path "${ANDROID_USER_HOME:-}")"
PUB_CACHE="$(_win_slash_path "${PUB_CACHE:-}")"
if [ -z "${BACKUP_TEST_SQLITE:-}" ] && [ -f "$LOCAL_TOOLCHAIN_MSYS/sqlite3/sqlite3.dll" ]; then
    BACKUP_TEST_SQLITE="$LOCAL_TOOLCHAIN_ROOT/sqlite3/sqlite3.dll"
fi
BACKUP_TEST_SQLITE="$(_win_slash_path "${BACKUP_TEST_SQLITE:-}")"
GOPATH="$(_win_slash_path "${GOPATH:-}")"
GOMODCACHE="$(_win_slash_path "${GOMODCACHE:-}")"
GOCACHE="$(_win_slash_path "${GOCACHE:-}")"
RUSTUP_HOME="$(_win_slash_path "${RUSTUP_HOME:-}")"
CARGO_HOME="$(_win_slash_path "${CARGO_HOME:-}")"

# Flutter: CI pins a version in .github/actions/android-build/action.yml. Prefer
# that versioned SDK under the toolchain, then the shared alias.
if [ -z "${FLUTTER_BIN:-}" ]; then
    if [ -n "$CI_FLUTTER_VERSION" ] && [ -x "$LOCAL_TOOLCHAIN_MSYS/flutter-$CI_FLUTTER_VERSION/bin/flutter" ]; then
        FLUTTER_BIN="$LOCAL_TOOLCHAIN_MSYS/flutter-$CI_FLUTTER_VERSION/bin/flutter"
    elif [ -x "$LOCAL_TOOLCHAIN_MSYS/flutter/bin/flutter" ]; then
        FLUTTER_BIN="$LOCAL_TOOLCHAIN_MSYS/flutter/bin/flutter"
    else
        FLUTTER_BIN="$(command -v flutter || true)"
    fi
fi

export JAVA_HOME ANDROID_HOME ANDROID_SDK_ROOT ANDROID_NDK_HOME GRADLE_USER_HOME
export FLUTTER_BIN LOCAL_BUILD_CACHE
# Normalized above but not exported before: a shell that does not preset these
# never handed the normalized value to go/flutter/cargo.
for _optional_var in GOPATH GOMODCACHE GOCACHE PUB_CACHE ANDROID_USER_HOME \
    RUSTUP_HOME CARGO_HOME BACKUP_TEST_SQLITE; do
    if [ -n "${!_optional_var}" ]; then
        export "$_optional_var"
    fi
done
unset _optional_var

# --- Go ----------------------------------------------------------------------
# core/go.mod requires Go >= 1.26 and build-cshared.sh runs with GOTOOLCHAIN=local
# (a cross build must not switch toolchains mid-run), so an older Go fails the
# kernel build (cgo's link-flag check on cronet-go's `-l:libcronet.a`). Prefer
# the exact version CI pins in .github/actions/throne-core/action.yml, then the
# newest Go 1.26+ install found under the toolchain (the zip layout names its
# directory `go1.27.5`, older installs used `go-1.27.4`).
_go_version_of() { "$1" version 2>/dev/null | sed -n 's/.* go\([0-9][0-9.]*\).*/\1/p' | head -1; }
_go_supported() { # 1.26+
    local v="$1" major minor
    major="${v%%.*}"
    minor="${v#*.}"
    minor="${minor%%.*}"
    case "$major:$minor" in
        *[!0-9:]*|:*|*:) return 1 ;;
    esac
    [ "$major" -gt 1 ] || { [ "$major" -eq 1 ] && [ "$minor" -ge 26 ]; }
}

if [ -z "${GO:-}" ] && [ -n "$CI_GO_VERSION" ]; then
    for candidate in "$LOCAL_TOOLCHAIN_MSYS/go-$CI_GO_VERSION/bin/go" \
        "$LOCAL_TOOLCHAIN_MSYS/go$CI_GO_VERSION/bin/go"; do
        if [ -x "$candidate" ]; then
            GO="$candidate"
            break
        fi
    done
fi
if [ -z "${GO:-}" ]; then
    _go_best=""
    _go_best_version=""
    for candidate in "$LOCAL_TOOLCHAIN_MSYS"/go-*/bin/go "$LOCAL_TOOLCHAIN_MSYS"/go*/bin/go; do
        [ -x "$candidate" ] || continue
        _candidate_version="$(_go_version_of "$candidate")"
        _go_supported "$_candidate_version" || continue
        if [ -z "$_go_best" ] || [ "$(printf '%s\n%s\n' "$_go_best_version" "$_candidate_version" | sort -V | tail -1)" != "$_go_best_version" ]; then
            _go_best="$candidate"
            _go_best_version="$_candidate_version"
        fi
    done
    GO="$_go_best"
    unset _go_best _go_best_version _candidate_version
fi
if [ -z "${GO:-}" ]; then
    echo "error: go not found (need Go 1.26+ under $LOCAL_TOOLCHAIN_ROOT/go*/ or set GO)" >&2
    return 1 2>/dev/null || exit 1
fi
export GO

# Go module proxy: proxy.golang.org is not reachable from every network this repo
# is built on (the Gradle build already goes through Aliyun mirrors in
# repositories.gradle.kts). goproxy.cn serves the same modules.
: "${GOPROXY:=https://goproxy.cn,direct}"
export GOPROXY

# Python for the dashboard/patch helpers (stdlib only). On Windows `python3` is
# usually a Microsoft Store stub that exits 49, so prefer a working `python`.
if [ -z "${PYTHON:-}" ]; then
    if python3 -c 'pass' >/dev/null 2>&1; then
        PYTHON=python3
    else
        PYTHON=python
    fi
fi
export PYTHON

# Keep the pinned tools first so `go`, `flutter` and adb resolve to them.
# The toolchain's go-bin (gobind/gomobile) and ~/go/bin stay reachable when they
# exist; derived from the account, not a fixed profile.
GOBIN_DIR="$(_msys_path "${USERPROFILE:-$HOME}/go/bin")"
_PATH_PREFIX="$(dirname "$FLUTTER_BIN"):$(dirname "$GO")"
if [ -d "$LOCAL_TOOLCHAIN_MSYS/go-bin" ]; then
    _PATH_PREFIX="$_PATH_PREFIX:$LOCAL_TOOLCHAIN_MSYS/go-bin"
fi
if [ -d "$GOBIN_DIR" ]; then
    _PATH_PREFIX="$_PATH_PREFIX:$GOBIN_DIR"
fi
export PATH="$_PATH_PREFIX:$ANDROID_HOME/platform-tools:$PATH"
unset _PATH_PREFIX GOBIN_DIR

# Optional proxy for the snapshot downloads (routeprofiles, dashboard, kernel
# tarball). Gradle's own proxy lives in $GRADLE_USER_HOME/gradle.properties.
# Only an explicitly provided proxy is used, so a machine without one reports a
# real connection error instead of one naming 127.0.0.1:7890.
LOCAL_BUILD_PROXY_EXPLICIT=false
if [ -n "${LOCAL_BUILD_PROXY:-}" ]; then LOCAL_BUILD_PROXY_EXPLICIT=true; fi
: "${LOCAL_BUILD_PROXY:=127.0.0.1:7890}"

# curl with a retry and a connect timeout, used by local-inputs.sh. The proxy is
# applied only when it was explicitly requested.
local_build_curl() {
    if [ "$LOCAL_BUILD_PROXY_EXPLICIT" = true ]; then
        HTTPS_PROXY="http://$LOCAL_BUILD_PROXY" HTTP_PROXY="http://$LOCAL_BUILD_PROXY" \
            curl -fsSL --retry 3 --connect-timeout 15 --max-time 600 "$@"
    else
        curl -fsSL --retry 3 --connect-timeout 15 --max-time 600 "$@"
    fi
}

# Warn (do not fail) when Flutter or Go is not the exact version CI pins: the
# artifacts are then not byte-identical to a CI release, which is fine for local
# verification but worth knowing before shipping.
_local_flutter_version="$("$FLUTTER_BIN" --version 2>/dev/null | head -1 || true)"
if [ -n "$CI_FLUTTER_VERSION" ] && ! printf '%s' "$_local_flutter_version" | grep -q " $CI_FLUTTER_VERSION "; then
    echo "warning: local Flutter is not the CI pin." >&2
    echo "         CI:    $CI_FLUTTER_VERSION" >&2
    echo "         local: ${_local_flutter_version:-missing}" >&2
    echo "         Install $LOCAL_TOOLCHAIN_ROOT/flutter-$CI_FLUTTER_VERSION for identical artifacts." >&2
fi
_local_go_version="$(_go_version_of "$GO")"
if [ -n "$CI_GO_VERSION" ] && [ "$_local_go_version" != "$CI_GO_VERSION" ]; then
    echo "warning: local Go is not the CI pin." >&2
    echo "         CI:    $CI_GO_VERSION" >&2
    echo "         local: ${_local_go_version:-missing}" >&2
fi

# `bash tools/local-build/local-env.sh --check`: validate the resolved toolchain
# and exit non-zero when a required component is missing. Sourced callers skip
# this (their own arguments belong to them).
_local_build_env_summary() {
    echo "local build env ready:"
    echo "  root     $LOCAL_BUILD_ROOT"
    echo "  java     $JAVA_HOME"
    echo "  sdk      $ANDROID_HOME"
    echo "  ndk      $ANDROID_NDK_HOME"
    echo "  gradle   $GRADLE_USER_HOME"
    echo "  go       $("$GO" version 2>/dev/null || echo missing) ($GO)"
    echo "  flutter  ${_local_flutter_version:-missing} ($FLUTTER_BIN)"
    echo "  cache    $LOCAL_BUILD_CACHE"
}
if [ "${BASH_SOURCE[0]}" != "$0" ]; then
    _local_build_env_summary
fi

_local_build_env_check() {
    local failed=0
    _check_ok() { echo "  ok       $*"; }
    _check_missing() { echo "  MISSING  $*" >&2; failed=1; }
    echo "toolchain check:"
    if [ -x "$JAVA_HOME/bin/java" ] || [ -x "$JAVA_HOME/bin/java.exe" ]; then
        _check_ok "java     $JAVA_HOME"
    else
        _check_missing "java at $JAVA_HOME/bin/java"
    fi
    if [ -d "$ANDROID_HOME" ]; then
        _check_ok "sdk      $ANDROID_HOME"
    else
        _check_missing "Android SDK at $ANDROID_HOME"
    fi
    if [ -d "$ANDROID_NDK_HOME" ]; then
        _check_ok "ndk      $ANDROID_NDK_HOME"
    else
        _check_missing "NDK at $ANDROID_NDK_HOME"
    fi
    if [ -x "$FLUTTER_BIN" ]; then
        if [ -n "$CI_FLUTTER_VERSION" ] && printf '%s' "$_local_flutter_version" | grep -q " $CI_FLUTTER_VERSION "; then
            _check_ok "flutter  $CI_FLUTTER_VERSION (CI pin) $FLUTTER_BIN"
        else
            _check_ok "flutter  ${_local_flutter_version:-unknown} (CI pin $CI_FLUTTER_VERSION) $FLUTTER_BIN"
        fi
    else
        _check_missing "flutter at ${FLUTTER_BIN:-<none>}"
    fi
    if [ -x "$GO" ] || [ -x "$GO.exe" ]; then
        _check_ok "go       ${_local_go_version:-unknown} (CI pin $CI_GO_VERSION) $GO"
    else
        _check_missing "go at ${GO:-<none>}"
    fi
    if "$PYTHON" -c 'pass' >/dev/null 2>&1; then
        _check_ok "python   $PYTHON"
    else
        _check_missing "python ($PYTHON)"
    fi
    if command -v gcc >/dev/null 2>&1 || command -v clang >/dev/null 2>&1; then
        _check_ok "cc       $(command -v gcc || command -v clang)"
    else
        echo "  warn     no host C compiler (gcc/clang): 'go vet/test ./mobile/' needs cgo; the kernel cross-build uses the NDK clang"
    fi
    if [ "$failed" = 0 ]; then
        echo "toolchain check OK"
        return 0
    fi
    echo "toolchain check FAILED" >&2
    return 1
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    case "${1:-}" in
        --check) _local_build_env_check ;;
        -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//' ;;
        "") _local_build_env_summary ;;
        *) echo "usage: bash tools/local-build/local-env.sh [--check]" >&2; exit 2 ;;
    esac
fi
