#!/usr/bin/env bash
# Build the next vX.Y.Z-pre.N prerelease locally with the release key and upload
# it to GitHub. Publishing is the default; --build-only keeps the APKs in dist/.
#
#   source tools/local-build/local-env.sh
#   bash tools/local-build/local-release.sh              # build + publish
#   bash tools/local-build/local-release.sh --build-only # build + package into dist/ only
#
# Prereleases do not run on GitHub: the automatic release workflow was removed,
# so this script is the prerelease path. Stable releases run in CI
# (stable-release.yml, which calls ci.yml as its gate), or locally with
# tools/local-build/local-stable.sh.
#
# Signing: the same key the released APKs were signed with, so a preview built
# here installs over an earlier release. LOCAL_SIGNING_KEYSTORE (no default: the
# script never guesses a path) points at the keystore, and LOCAL_SIGNING_PASS_FILE
# at the file holding `STORE_PASS=...`, or set LOCAL_SIGNING_STORE_PASS. A different
# key is a signature conflict on every installed device, so the script refuses
# to guess one.
#
# Build number: N = the highest existing vX.Y.Z-pre.N tag + 1, read from GitHub.
# A failed lookup aborts instead of guessing: a reused tag would clobber an
# already published APK.
#
# Build inputs: every local-inputs step is refreshed once in dependency order
# (core -> schema -> flutter AAR -> routeprofiles -> dashboard); content stamps
# make unchanged steps no-ops, so there is no separate pre-step to run.
#
# Options:
#   --build-only     build + package only; do not create the GitHub prerelease
#   --publish        explicit form of the default (kept for existing scripts)
#   --build N        override the preview number (re-running an unpublished build)
#   --allow-dirty    build from a dirty tree; implies --build-only
#   --allow-target-mismatch
#                    reusing a preview tag that points at another commit is a
#                    deliberate recovery: forward the override to publish_release.sh
#   -h, --help       this text

set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck disable=SC1091
source tools/local-build/local-env.sh
# shellcheck disable=SC1091
source tools/local-build/release-lib.sh

REPO="${LOCAL_RELEASE_REPO:-yuedaochangmendian/flrone}"
PUBLISH=true
ALLOW_DIRTY=false
ALLOW_TARGET_MISMATCH=false
BUILD_OVERRIDE=""

# Edition: full (default) or lite. lite builds the kernel without WireGuard/OpenVPN/
# OpenConnect/naive and publishes under a -lite tag so the pre.N lines stay distinct.
# Previews are lite-only: the lite kernel is the preview deliverable.
THRONE_FLAVOR="${THRONE_FLAVOR:-lite}"
case "$THRONE_FLAVOR" in full|lite) ;; *) echo "error: THRONE_FLAVOR must be full or lite, got $THRONE_FLAVOR" >&2; exit 2 ;; esac
FLAVOR_SUFFIX=""
if [ "$THRONE_FLAVOR" = lite ]; then FLAVOR_SUFFIX="-lite"; fi
export THRONE_FLAVOR
# Scope the preview prune to the lite tags so full previews are never deleted.
if [ "$THRONE_FLAVOR" = lite ]; then export PRUNE_SUFFIX="-lite"; else export PRUNE_EXCLUDE_SUFFIX="-lite"; fi
# Default ABI is arm64-v8a (THRONE_ABIS still overrides); keep the core build in step.
export ABIS="${ABIS:-${THRONE_ABIS:-arm64-v8a}}"

while [ $# -gt 0 ]; do
    case "$1" in
        --publish) PUBLISH=true ;;
        --build-only|--no-publish) PUBLISH=false ;;
        --allow-dirty) ALLOW_DIRTY=true ;;
        --allow-target-mismatch) ALLOW_TARGET_MISMATCH=true ;;
        --build)
            [ $# -ge 2 ] || release_die "--build needs a value: --build N"
            BUILD_OVERRIDE="$2"
            shift
            ;;
        --build=*) BUILD_OVERRIDE="${1#--build=}" ;;
        -h|--help)
            awk 'NR==1{next} /^#/{sub(/^# ?/, ""); print; next} {exit}' "$0"
            exit 0
            ;;
        *) release_die "unknown argument: $1" ;;
    esac
    shift
done

# --- preflight (fail before any expensive work) ------------------------------
release_read_version
release_ensure_gh
release_use_gh_proxy
release_require_clean_tree "$ALLOW_DIRTY"
# A dirty tree can never be published (the APK must match the tag). Let
# --allow-dirty mean what it says instead of failing after the build.
if [ "$ALLOW_DIRTY" = true ] && [ "$PUBLISH" = true ]; then
    release_say "--allow-dirty implies --build-only; the result will not be uploaded"
    PUBLISH=false
fi

# --- preview number ----------------------------------------------------------

if [ -n "$BUILD_OVERRIDE" ]; then
    N="$BUILD_OVERRIDE"
    release_say "preview number from --build: $N"
else
    release_say "reading existing v$DECLARED-pre.* tags from GitHub"
    # Escape the dots before using the version as a regex, so a stray similar tag
    # (v4x19y0-pre.N) cannot be counted as this version line.
    DECLARED_ESC="$(printf '%s' "$DECLARED" | sed 's/[.]/\\./g')"
    TAGS="$(gh api --paginate "repos/$REPO/git/matching-refs/tags/v$DECLARED-pre." \
        --jq '.[].ref')" \
        || release_die "could not list preview tags; refusing to guess N (retry when the API is reachable)"
    LAST="$(printf '%s\n' "$TAGS" |
        sed -n "s#.*/v$DECLARED_ESC-pre\.\([0-9]\{1,\}\)$FLAVOR_SUFFIX\$#\1#p" | sort -n | tail -1)"
    N=$(( ${LAST:-0} + 1 ))
fi
[ "$N" -ge 1 ] && [ "$N" -le 998 ] || release_die "preview number $N is out of range 1..998"
TAG="v$DECLARED-pre.$N$FLAVOR_SUFFIX"

# --- signing and build inputs ------------------------------------------------
release_read_signing
release_refresh_inputs

release_say "building $TAG (versionCode $(( VERSION_CODE * 1000 + N )), commit ${SHA:0:12})"
release_say "signing certificate SHA-256 $UPDATE_SIGNER_SHA256"

# --- build and package -------------------------------------------------------

# Signed builds use the configuration cache like every other build: the release
# keystore is written by the writeReleaseKeystore task (buildSrc Helpers.kt), not
# as a configuration side effect, so a CC replay cannot skip it.
THRONE_CHANNEL=preview THRONE_BUILD="$N" ./gradlew --stacktrace -Pthrone.flavor="$THRONE_FLAVOR" app:assembleOssRelease

rm -rf "$PWD/dist"
mkdir -p "$PWD/dist"
"$PYTHON" buildScript/release_assets.py app/build/outputs/apk/oss/release "$PWD/dist" preview

release_say "packaged:"
ls -1 "$PWD/dist"

# --- publish -----------------------------------------------------------------

if [ "$PUBLISH" != true ]; then
    echo
    if [ "$ALLOW_TARGET_MISMATCH" = true ]; then
        release_say "note: --allow-target-mismatch has no effect with --build-only (nothing is uploaded)"
    fi
    release_say "built only (--build-only). To upload: bash tools/local-build/local-release.sh --build=$N (requires a clean tree)"
    exit 0
fi

# The tag must point at a commit that is already on main: a release built from
# an unpushed or feature-branch commit would be unreproducible for everyone else.
status="$(gh api "repos/$REPO/compare/main...$SHA" -q .status 2>/dev/null || true)"
case "$status" in
    identical|behind) ;;
    ahead|diverged)
        release_die "commit $SHA is not on main ($status); merge it before publishing a prerelease" ;;
    *)
        release_die "could not verify that $SHA is on main (compare status: ${status:-unknown})" ;;
esac

release_say "publishing $TAG"
if [ "$ALLOW_TARGET_MISMATCH" = true ]; then
    release_say "WARNING: --allow-target-mismatch: an existing $TAG on another commit will be overwritten with these assets"
fi
GH_TOKEN="${GH_TOKEN:-$(gh auth token)}" \
GH_REPO="$REPO" \
VERSION_NAME="$DECLARED-pre.$N" \
NOTES_VERSION="$DECLARED" \
TAG="$TAG" \
PRERELEASE=true \
TARGET_SHA="$SHA" \
GITHUB_SHA="$SHA" \
ALLOW_TARGET_MISMATCH="$ALLOW_TARGET_MISMATCH" \
    bash buildScript/publish_release.sh

release_say "done: $TAG (prerelease, releases/latest untouched)"
