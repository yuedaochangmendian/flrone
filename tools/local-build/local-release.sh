#!/usr/bin/env bash
# Build the next vX.Y.Z-pre.N prerelease locally with the release key and upload
# it to GitHub. Publishing is the default; --build-only keeps the APKs in dist/.
#
#   source tools/local-build/local-env.sh
#   bash tools/local-build/local-release.sh              # build + publish
#   bash tools/local-build/local-release.sh --build-only # build + package into dist/ only
#
# Prereleases no longer run on GitHub: the automatic release workflow was
# removed, so this script is the prerelease path. Stable releases still run in
# CI (stable-release.yml), which calls ci.yml as its gate.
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


say() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --publish) PUBLISH=true ;;
        --build-only|--no-publish) PUBLISH=false ;;
        --allow-dirty) ALLOW_DIRTY=true ;;
        --allow-target-mismatch) ALLOW_TARGET_MISMATCH=true ;;
        --build)
            [ $# -ge 2 ] || die "--build needs a value: --build N"
            BUILD_OVERRIDE="$2"
            shift
            ;;
        --build=*) BUILD_OVERRIDE="${1#--build=}" ;;
        -h|--help)
            awk 'NR==1{next} /^#/{sub(/^# ?/, ""); print; next} {exit}' "$0"
            exit 0
            ;;
        *) die "unknown argument: $1" ;;
    esac
    shift
done

# --- kernel flavor & schema preservation (after argument validation) ---------
# Only reached for a real build: --help and bad arguments exit above with no side
# effects (no git checkout). THRONE_KERNEL selects the schema source (see
# tools/local-build/local-inputs.sh).
THRONE_KERNEL="${THRONE_KERNEL:-}"
if [ -z "$THRONE_KERNEL" ] && [ -f "$PWD/nb4a.properties" ]; then
    THRONE_KERNEL="$(sed -n 's/^THRONE_KERNEL=//p' nb4a.properties | tr -d '\r[:space:]')"
fi
THRONE_KERNEL="${THRONE_KERNEL:-ext}"
case "$THRONE_KERNEL" in ext|michongs) ;; *) echo "error: THRONE_KERNEL must be ext or michongs (got '$THRONE_KERNEL')" >&2; exit 2 ;; esac
export THRONE_KERNEL
FLUTTER_SCHEMA="$PWD/flutter/assets/schema/sing-box.json"
SCHEMA_BACKUP=""
restore_flavor_schema() {
    # Restore the exact bytes this script found at entry (never a blind HEAD
    # checkout), so a user's uncommitted schema edit is preserved and --help has
    # no side effect.
    if [ -n "$SCHEMA_BACKUP" ] && [ -f "$SCHEMA_BACKUP" ]; then
        cp -f "$SCHEMA_BACKUP" "$FLUTTER_SCHEMA"
        rm -f "$SCHEMA_BACKUP"
        SCHEMA_BACKUP=""
    fi
}
if [ "$THRONE_KERNEL" = michongs ]; then
    # Snapshot the tracked schema, then clear leftover flavor dirt so the
    # dirty-tree gate only sees real changes; restored to the snapshot on exit.
    SCHEMA_BACKUP="$(mktemp)"
    if [ -f "$FLUTTER_SCHEMA" ]; then cp -a "$FLUTTER_SCHEMA" "$SCHEMA_BACKUP"; fi
    git checkout -- "$FLUTTER_SCHEMA" 2>/dev/null || true
    trap restore_flavor_schema EXIT
fi
# gh does not read git's proxy configuration; reuse the build proxy when it is
# actually listening. local-env defaults it to 127.0.0.1:7890, so a machine whose
# proxy app is closed would otherwise fail every gh call (auth, tags, upload).
if [ -n "${LOCAL_BUILD_PROXY:-}" ] && curl -s -m 2 -x "http://$LOCAL_BUILD_PROXY" \
    -o /dev/null "https://api.github.com/zen" 2>/dev/null; then
    export HTTPS_PROXY="http://$LOCAL_BUILD_PROXY" HTTP_PROXY="http://$LOCAL_BUILD_PROXY"
fi

# --- prerequisites -----------------------------------------------------------

command -v gh >/dev/null || die "gh is required (release upload and tag lookup)"
# Keyring-backed auth can time out on a headless/slow login while `gh auth token`
# still works; prefer the token so the release does not fail on a status probe.
if [ -z "${GH_TOKEN:-}" ]; then
    GH_TOKEN="$(gh auth token 2>/dev/null || true)"
    export GH_TOKEN
fi
gh auth status >/dev/null 2>&1 || [ -n "${GH_TOKEN:-}" ] \
    || die "gh is not authenticated (gh auth login)"

if [ "$ALLOW_DIRTY" != true ] && [ -n "$(git status --porcelain)" ]; then
    die "the working tree has uncommitted changes; commit them first (or pass --allow-dirty)"
fi
# A dirty tree can never be published (the APK must match the tag). Let
# --allow-dirty mean what it says instead of failing after the build.
if [ "$ALLOW_DIRTY" = true ] && [ "$PUBLISH" = true ]; then
    say "--allow-dirty implies --build-only; the result will not be uploaded"
    PUBLISH=false
fi

# The kernel, the Flutter AAR and the sing-box schema are content-keyed: these
# steps are instant no-ops when the tracked inputs (overlay, Dart sources, pins,
# toolchains) have not changed, and rebuild exactly the stale artifact when they
# have. Order matters: core -> schema -> AAR. The schema depends on the patched
# core tree, and the Flutter AAR's input stamp hashes flutter/assets (which ships
# the schema), so the schema must be regenerated BEFORE the AAR is built. A
# kernel-flavor schema swap after the AAR would leave it stale and the --check
# below would fail (the t11 'stale: flutter AAR' regression).
bash tools/local-build/local-inputs.sh --only=core >/dev/null
bash tools/local-build/local-inputs.sh --only=schema >/dev/null
bash tools/local-build/local-inputs.sh --only=routeprofiles >/dev/null
bash tools/local-build/local-inputs.sh --only=flutter >/dev/null
# dashboard is refreshed by its own step; this check proves every input is
# current before signing.
bash tools/local-build/local-inputs.sh --check >/dev/null \
    || die "build inputs are missing; run: bash tools/local-build/local-inputs.sh"

SHA="$(git rev-parse HEAD)"
DECLARED="$(sed -n 's/^VERSION_NAME=//p' nb4a.properties | tr -d '\r[:space:]')"
VERSION_CODE="$(sed -n 's/^VERSION_CODE=//p' nb4a.properties | tr -d '\r[:space:]')"
test -n "$DECLARED" || die "VERSION_NAME is missing in nb4a.properties"
test -n "$VERSION_CODE" || die "VERSION_CODE is missing in nb4a.properties"

# --- preview number ----------------------------------------------------------

if [ -n "$BUILD_OVERRIDE" ]; then
    N="$BUILD_OVERRIDE"
    say "preview number from --build: $N"
else
    say "reading existing v$DECLARED-pre.* tags from GitHub"
    # Escape the dots before using the version as a regex, so a stray similar tag
    # (v4x19y0-pre.N) cannot be counted as this version line.
    DECLARED_ESC="$(printf '%s' "$DECLARED" | sed 's/[.]/\\./g')"
    TAGS="$(gh api --paginate "repos/$REPO/git/matching-refs/tags/v$DECLARED-pre." \
        --jq '.[].ref')" \
        || die "could not list preview tags; refusing to guess N (retry when the API is reachable)"
    LAST="$(printf '%s\n' "$TAGS" |
        sed -n "s#.*/v$DECLARED_ESC-pre\.\([0-9]\{1,\}\)$FLAVOR_SUFFIX\$#\1#p" | sort -n | tail -1)"
    N=$(( ${LAST:-0} + 1 ))
fi
[ "$N" -ge 1 ] && [ "$N" -le 998 ] || die "preview number $N is out of range 1..998"
TAG="v$DECLARED-pre.$N$FLAVOR_SUFFIX"

# --- signing -----------------------------------------------------------------

# No default paths: the keystore and password file must come from the environment
# (or a repo-external config) so a different machine never reuses a stale key.
KEYSTORE="${LOCAL_SIGNING_KEYSTORE:-}"
PASS_FILE="${LOCAL_SIGNING_PASS_FILE:-}"
ALIAS="${LOCAL_SIGNING_KEY_ALIAS:-throne-release}"

[ -f "$KEYSTORE" ] || die "release keystore not found: $KEYSTORE (set LOCAL_SIGNING_KEYSTORE)"

if [ -n "${LOCAL_SIGNING_STORE_PASS:-}" ]; then
    STORE_PASS="$LOCAL_SIGNING_STORE_PASS"
elif [ -f "$PASS_FILE" ]; then
    STORE_PASS="$(sed -n 's/^STORE_PASS=//p' "$PASS_FILE" | head -1)"
else
    die "no store password: set LOCAL_SIGNING_STORE_PASS or LOCAL_SIGNING_PASS_FILE"
fi
[ -n "$STORE_PASS" ] || die "the store password file has no STORE_PASS= line"

# Portable base64 (GNU -w vs BSD/macOS): strip the newlines ourselves.
SIGNING_KEYSTORE_B64="$(base64 < "$KEYSTORE" | tr -d '\n')"
SIGNING_STORE_PASSWORD="$STORE_PASS"
SIGNING_KEY_ALIAS="$ALIAS"
SIGNING_KEY_PASSWORD="${LOCAL_SIGNING_KEY_PASS:-$STORE_PASS}"
# -storepass:env keeps the password off the command line (ps / /proc/*/cmdline).
KEYSTORE_PASS_ENV="$STORE_PASS"
UPDATE_SIGNER_SHA256="$(KEYSTORE_PASS_ENV="$KEYSTORE_PASS_ENV" "$JAVA_HOME/bin/keytool" -exportcert -keystore "$KEYSTORE" \
    -storepass:env KEYSTORE_PASS_ENV -alias "$ALIAS" | sha256sum | cut -d' ' -f1)"
export SIGNING_KEYSTORE_B64 SIGNING_STORE_PASSWORD SIGNING_KEY_ALIAS SIGNING_KEY_PASSWORD UPDATE_SIGNER_SHA256

say "building $TAG (versionCode $(( VERSION_CODE * 1000 + N )), commit ${SHA:0:12})"
say "signing certificate SHA-256 $UPDATE_SIGNER_SHA256"

# --- build and package -------------------------------------------------------

# The Flutter AAR and the patched kernel were refreshed (or proven current) by
# the content-keyed local-inputs steps above; Gradle only links them.

# Signed builds use the configuration cache like every other build: the release
# keystore is written by the writeReleaseKeystore task (buildSrc Helpers.kt), not
# as a configuration side effect, so a CC replay cannot skip it.
THRONE_CHANNEL=preview THRONE_BUILD="$N" ./gradlew --stacktrace -Pthrone.flavor="$THRONE_FLAVOR" app:assembleOssRelease

rm -rf "$PWD/dist"
mkdir -p "$PWD/dist"
"$PYTHON" buildScript/release_assets.py app/build/outputs/apk/oss/release "$PWD/dist" preview

say "packaged:"
ls -1 "$PWD/dist"
# The APK already carries the flavor schema (app/src/main/assets is gitignored);
# restore the tracked flutter copy now so publishing sees a clean tree and the
# checkout matches the committed ext default.
restore_flavor_schema

# --- publish -----------------------------------------------------------------

if [ "$PUBLISH" != true ]; then
    echo
    if [ "$ALLOW_TARGET_MISMATCH" = true ]; then
        say "note: --allow-target-mismatch has no effect with --build-only (nothing is uploaded)"
    fi
    say "built only (--build-only). To upload: bash tools/local-build/local-release.sh --build=$N (requires a clean tree)"
    exit 0
fi

# The tag must point at a commit that is already on main: a release built from
# an unpushed or feature-branch commit would be unreproducible for everyone else.
status="$(gh api "repos/$REPO/compare/main...$SHA" -q .status 2>/dev/null || true)"
case "$status" in
    identical|behind) ;;
    ahead|diverged)
        die "commit $SHA is not on main ($status); merge it before publishing a prerelease" ;;
    *)
        die "could not verify that $SHA is on main (compare status: ${status:-unknown})" ;;
esac

say "publishing $TAG"
if [ "$ALLOW_TARGET_MISMATCH" = true ]; then
    say "WARNING: --allow-target-mismatch: an existing $TAG on another commit will be overwritten with these assets"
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

say "done: $TAG (prerelease, releases/latest untouched)"
