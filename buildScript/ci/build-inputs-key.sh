#!/usr/bin/env bash
# Prints the content key of the reusable CI build inputs (the Flutter module AAR,
# the ThroneCore c-shared libraries and the generated schema), and can write the
# manifest that travels inside the artifact:
#
#   key=$(bash buildScript/ci/build-inputs-key.sh)
#   bash buildScript/ci/build-inputs-key.sh --manifest "$dir/build-inputs.key"
#
# The key is <THRONE_CORE_REF>-<PROD_HASH>-<flutter sdk>-<flutter module hash>.
# It names the `build-inputs-*` artifact that ci.yml's build job uploads and that
# stable-release.yml's release job (and, when it starts late enough to see it,
# ci.yml's fdroid-build job) downloads instead of rebuilding.
#
# Why the key is provable:
#  * PROD_HASH is the value .github/actions/throne-core names its caches with,
#    computed by the same script (buildScript/ci/throne-inputs-hash.sh) from the
#    overlay, the build script, the c-shared wrapper and the pinned Go/NDK/CMake
#    toolchain, so a toolchain bump cannot reuse an old .so or schema.
#  * The Flutter hash covers exactly the files the action's actions/cache key
#    covers (flutter/lib, assets, shaders, pubspec, the manifest), plus the SDK
#    version the action pins: another AAR cannot carry the same key.
#  * The consumer recomputes the key from its own checkout and refuses an artifact
#    whose manifest records anything else, so a stale (or foreign) artifact is a
#    fallback to a local build, never a silently wrong input.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

CORE_REF="$(sed -n 's/^THRONE_CORE_REF=//p' nb4a.properties | tr -d '\r[:space:]')"
test -n "$CORE_REF" || { echo "error: THRONE_CORE_REF missing in nb4a.properties" >&2; exit 1; }

PROD_HASH="$(bash buildScript/ci/throne-inputs-hash.sh | sed -n 's/^PROD_HASH=//p')"
test -n "$PROD_HASH" || { echo "error: PROD_HASH was not produced" >&2; exit 1; }

# The Flutter SDK is part of the AAR: the same Dart sources built by another engine
# are another artifact.
FLUTTER_SDK="$(sed -n "s/.*flutter-version: '\([^']*\)'.*/\1/p" .github/actions/android-build/action.yml | head -1)"
test -n "$FLUTTER_SDK" || { echo "error: flutter-version missing from .github/actions/android-build/action.yml" >&2; exit 1; }

# Same inputs as the action's AAR cache key (flutter/lib, assets, shaders,
# pubspec.yaml, pubspec.lock, flclash-manifest.json).
FLUTTER_HASH="$({
    for dir in flutter/lib flutter/assets flutter/shaders; do
        find "$dir" -type f -print0 | sort -z | xargs -0 sha256sum
    done
    for file in flutter/pubspec.yaml flutter/pubspec.lock flutter/flclash-manifest.json; do
        # `if`, not `[ -f ] &&`: an absent optional file must not fail the block.
        if [ -f "$file" ]; then sha256sum "$file"; fi
    done
} | sha256sum | cut -d' ' -f1)"

KEY="$CORE_REF-$PROD_HASH-$FLUTTER_SDK-$FLUTTER_HASH"

if [ "${1:-}" = "--manifest" ]; then
    [ -n "${2:-}" ] || { echo "usage: build-inputs-key.sh [--manifest <path>]" >&2; exit 2; }
    mkdir -p "$(dirname "$2")"
    {
        echo "key=$KEY"
        echo "core_ref=$CORE_REF"
        echo "prod_hash=$PROD_HASH"
        echo "flutter_sdk=$FLUTTER_SDK"
        echo "flutter_hash=$FLUTTER_HASH"
    } >"$2"
fi

echo "$KEY"
