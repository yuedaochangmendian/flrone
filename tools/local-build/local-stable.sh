#!/usr/bin/env bash
# Full LOCAL stable release (the CI alternative is stable-release.yml, which
# runs the complete ci.yml gate first): build the full and lite editions for
# arm64-v8a and publish ONE vX.Y.Z release. full is the releases/latest +
# in-app updater target; lite is an extra manual artifact.
set -euo pipefail
cd "$(dirname "$0")/../.."
# shellcheck disable=SC1091
source tools/local-build/local-env.sh
# shellcheck disable=SC1091
source tools/local-build/release-lib.sh

REPO="${LOCAL_RELEASE_REPO:-yuedaochangmendian/flrone}"
THRONE_ABIS="${THRONE_ABIS:-arm64-v8a}"
export THRONE_ABIS
export ABIS="$THRONE_ABIS"
BUILD_NUMBER=999

# --- preflight (fail before any expensive work) ------------------------------
release_read_version
TAG="v$DECLARED"
release_ensure_gh
release_use_gh_proxy
release_require_clean_tree
if gh api "repos/$REPO/git/ref/tags/$TAG" >/dev/null 2>&1; then release_die "tag $TAG already exists"; fi
top="$(sed -n 's/^####[[:space:]]\{1,\}\([^[:space:]]*\).*/\1/p' CHANGELOG.md | head -1)"
if [ "$top" != "$DECLARED" ]; then release_die "CHANGELOG top is $top, expected $DECLARED"; fi
bash buildScript/release_notes.sh "$DECLARED" >/dev/null || release_die "no release notes for $DECLARED"

release_read_signing
release_say "stable $TAG  versionCode $(( VERSION_CODE * 1000 + BUILD_NUMBER ))  ABIs $THRONE_ABIS  commit ${SHA:0:12}"

# --- build the full edition ---------------------------------------------------
export THRONE_FLAVOR=full
release_refresh_inputs
THRONE_CHANNEL=stable THRONE_BUILD="$BUILD_NUMBER" ./gradlew --stacktrace -Pthrone.flavor=full -Pthrone.abis="$THRONE_ABIS" app:assembleOssRelease
rm -rf "$PWD/dist"; mkdir -p "$PWD/dist"
"$PYTHON" buildScript/release_assets.py app/build/outputs/apk/oss/release "$PWD/dist" stable || release_die "release_assets failed"

# --- build lite stable (arm64) and add it as an extra asset ------------------
export THRONE_FLAVOR=lite
# Only the kernel differs between the editions; schema, AAR and app assets were
# refreshed (or already stamped) by the full-edition pass above.
bash tools/local-build/local-inputs.sh --only=core >/dev/null \
    || release_die "could not refresh the lite kernel; run 'bash tools/local-build/local-inputs.sh --only=core'"
# Clear the APK output tree first: it is never emptied between builds, so a stale
# *-lite-*.apk from a previous version would otherwise be selected below.
rm -rf app/build/outputs/apk
THRONE_CHANNEL=stable THRONE_BUILD="$BUILD_NUMBER" ./gradlew --stacktrace -Pthrone.flavor=lite -Pthrone.abis="$THRONE_ABIS" app:assembleOssRelease
shopt -s nullglob
lite_apks=(app/build/outputs/apk/oss/release/*-"$DECLARED"-lite-*.apk)
shopt -u nullglob
[ "${#lite_apks[@]}" -eq 1 ] || release_die "expected exactly one lite apk for $DECLARED, found ${#lite_apks[@]}"
# Validate and stage it exactly like the full APKs (signer, version, ABI,
# SHA256SUMS-lite) instead of trusting whatever the glob picked.
"$PYTHON" buildScript/release_assets.py --lite app/build/outputs/apk/oss/release "$PWD/dist" \
    || release_die "lite release_assets validation failed"
release_say "packaged:"; ls -1 "$PWD/dist"

# --- publish one stable release (full = latest/updater, lite = extra) ---
GH_TOKEN="${GH_TOKEN:-$(gh auth token)}" GH_REPO="$REPO" VERSION_NAME="$DECLARED" NOTES_VERSION="$DECLARED" TAG="$TAG" PRERELEASE=false TARGET_SHA="$SHA" GITHUB_SHA="$SHA" bash buildScript/publish_release.sh
gh release edit "$TAG" -R "$REPO" --latest
release_say "done: $TAG (stable; lite arm64 extra assets)"
