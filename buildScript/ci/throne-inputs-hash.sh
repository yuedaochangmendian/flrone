#!/usr/bin/env bash
# Prints the content hashes the ThroneCore c-shared build and the app's schema
# depend on, in GITHUB_ENV form:
#
#   PROD_HASH=<sha256>      inputs that change the binary or the schema
#   OVERLAY_HASH=<sha256>   PROD_HASH plus the Go tests (invalidates the cached tree)
#
# The hashing lives here, not inline in .github/actions/throne-core/action.yml,
# because two places must agree on the value: that action names its caches with it,
# and buildScript/ci/build-inputs-key.sh names the reusable build-inputs artifact
# with it. One implementation cannot drift from itself.
#
# Runs with the repository root as the working directory so `find` prints the same
# relative paths the action always hashed; an absolute checkout path must not leak
# into a key shared between a workstation and CI.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

# Every file under core-patch is a build input: the Go overlay (core/mobile plus the
# internal packages the Xray removal touches), the AAR build script, and
# remove-xray.py, which deletes what an overlay cannot.
PATCH_DIR="buildScript/core-patch"

ACTION_HASH="$(sha256sum .github/actions/throne-core/action.yml | cut -d' ' -f1)"
# The overlay script decides how the tree is assembled; a change there must
# invalidate the cached tree even when every overlay file is unchanged.
APPLY_HASH="$(sha256sum buildScript/apply-core-patch.sh | cut -d' ' -f1)"
# The c-shared build script and its package-main wrapper decide the binary.
BUILD_HASH="$(sha256sum buildScript/build-cshared.sh buildScript/cgoentry/main.go | sha256sum | cut -d' ' -f1)"
# Toolchain pins are part of the artifact: Go's compiler and the NDK's clang
# change the .so bytes and the generated schema, so a toolchain bump must miss
# the throne-core/throne-tree/go-build caches and the build-inputs artifact.
# Read the pins from the actions that install them (one source of truth).
GO_VERSION="$(sed -n "s/.*go-version: '\([^']*\)'.*/\1/p" .github/actions/throne-core/action.yml | head -1)"
test -n "$GO_VERSION" || { echo "error: go-version missing from .github/actions/throne-core/action.yml" >&2; exit 1; }
# The NDK that compiles the c-shared .so is the one android-build installs; the
# pins in throne-core are already covered by ACTION_HASH, this action is not.
NDK_VERSION="$(sed -n 's/.*sdkmanager" \(--install[[:space:]]\+\)\?"ndk;\([^"]*\)".*/\2/p' .github/actions/android-build/action.yml | head -1)"
test -n "$NDK_VERSION" || { echo "error: ndk pin missing from .github/actions/android-build/action.yml" >&2; exit 1; }
# The pin is duplicated by construction (Gradle asks for it, three actions
# install/path it). Hash inputs that drift from the one that compiles the .so
# would produce a stale-cache false hit, so fail loudly instead.
HELPERS_NDK="$(sed -n 's/^[[:space:]]*ndkVersion = "\([^"]*\)"$/\1/p' buildSrc/src/main/kotlin/Helpers.kt | head -1)"
THRONE_NDK="$(sed -n 's|.*/ndk/\([0-9][^/"]*\).*|\1|p' .github/actions/throne-core/action.yml | head -1)"
CI_NDK="$(sed -n 's|.*/ndk/\([0-9][^/"]*\).*|\1|p' .github/workflows/ci.yml | head -1)"
# build-cshared.sh reads Helpers.kt at run time, but its own fallback literal must
# not drift from the NDK that actually compiles the .so.
CSHARED_NDK="$(sed -n 's/^[[:space:]]*NDK_VERSION="\${NDK_VERSION:-\([0-9][^}"]*\)}".*/\1/p' buildScript/build-cshared.sh | head -1)"
for pin in "Helpers.kt=$HELPERS_NDK" "throne-core/action.yml=$THRONE_NDK" "ci.yml=$CI_NDK" "build-cshared.sh=$CSHARED_NDK"; do
    name="${pin%%=*}"
    value="${pin#*=}"
    if [ "$value" != "$NDK_VERSION" ]; then
        echo "error: NDK pin drift: $name has '${value:-<missing>}', android-build has $NDK_VERSION" >&2
        exit 1
    fi
done
CMAKE_VERSION="$(sed -n 's/.*sdkmanager" "cmake;\([^"]*\)".*/\1/p' .github/actions/android-build/action.yml | head -1)"
test -n "$CMAKE_VERSION" || { echo "error: cmake pin missing from .github/actions/android-build/action.yml" >&2; exit 1; }
# The overlay also replaces this upstream build script; its TAGS= line drives the
# generated schema, so it belongs in both keys.
CORE_SCRIPT_HASH="$(sha256sum "$PATCH_DIR/script/build_android.sh" | cut -d' ' -f1)"

# Production hash: only what changes the binary/schema. *_test.go are never compiled
# into the library, so they are excluded explicitly. The generators
# tools/bindgen/bindgen.py and tools/gen_settings_schema.py are left out on purpose:
# the action never runs them -- their outputs are checked into PATCH_DIR, so editing
# a generator alone cannot change the AAR (CI's generated-file checks catch
# generator/output drift separately).
PROD_HASH="$({
    echo "action:$ACTION_HASH"
    echo "apply:$APPLY_HASH"
    echo "build:$BUILD_HASH"
    echo "core-script:$CORE_SCRIPT_HASH"
    echo "go=$GO_VERSION"
    echo "ndk=$NDK_VERSION"
    echo "cmake=$CMAKE_VERSION"
    find "$PATCH_DIR" -type f ! -name '*_test.go' -print0 | sort -z | xargs -0 -r sha256sum
} | sha256sum | cut -d' ' -f1)"

# Full-overlay hash: the same inputs plus the Go tests, so a test-only edit
# invalidates the tree cache and re-runs them.
OVERLAY_HASH="$({
    echo "action:$ACTION_HASH"
    echo "apply:$APPLY_HASH"
    echo "core-script:$CORE_SCRIPT_HASH"
    echo "go=$GO_VERSION"
    echo "ndk=$NDK_VERSION"
    echo "cmake=$CMAKE_VERSION"
    find "$PATCH_DIR" -type f -print0 | sort -z | xargs -0 -r sha256sum
} | sha256sum | cut -d' ' -f1)"

echo "PROD_HASH=$PROD_HASH"
echo "OVERLAY_HASH=$OVERLAY_HASH"
