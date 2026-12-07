#!/usr/bin/env bash
# Full LOCAL stable release (owner chose to skip the CI gate): build the full and
# lite editions for arm64-v8a and publish ONE vX.Y.Z release. full is the
# releases/latest + in-app updater target; lite is an extra manual artifact.
set -euo pipefail
cd "$(dirname "$0")/../.."
source tools/local-build/local-env.sh

REPO="${LOCAL_RELEASE_REPO:-yuedaochangmendian/flrone}"
DECLARED="$(sed -n 's/^VERSION_NAME=//p' nb4a.properties | tr -d '\r[:space:]')"
VERSION_CODE="$(sed -n 's/^VERSION_CODE=//p' nb4a.properties | tr -d '\r[:space:]')"
THRONE_ABIS="${THRONE_ABIS:-arm64-v8a}"
export THRONE_ABIS
export ABIS="$THRONE_ABIS"
TAG="v$DECLARED"
BUILD_NUMBER=999

say(){ echo "==> $*"; }
die(){ echo "error: $*" >&2; exit 1; }

# --- kernel selection and the tracked schema -------------------------------
# THRONE_KERNEL=michongs makes local-inputs --only=schema install the committed
# MiChongs schema over the tracked flutter copy. Snapshot the tracked bytes and
# put them back on exit, the way local-release.sh does: otherwise this script
# leaves the tree dirty (the next run is refused by the dirty-tree gate below)
# and a leftover flavor schema is treated as a real local change.
THRONE_KERNEL="${THRONE_KERNEL:-}"
if [ -z "$THRONE_KERNEL" ] && [ -f "$PWD/nb4a.properties" ]; then
    THRONE_KERNEL="$(sed -n 's/^THRONE_KERNEL=//p' nb4a.properties | tr -d '\r[:space:]')"
fi
THRONE_KERNEL="${THRONE_KERNEL:-ext}"
case "$THRONE_KERNEL" in ext|michongs) ;; *) die "THRONE_KERNEL must be ext or michongs (got '$THRONE_KERNEL')" ;; esac
export THRONE_KERNEL
FLUTTER_SCHEMA="$PWD/flutter/assets/schema/sing-box.json"
SCHEMA_BACKUP=""
restore_flavor_schema() {
    # Restore the exact bytes this script found at entry (never a blind HEAD
    # checkout), so an uncommitted schema edit survives.
    if [ -n "$SCHEMA_BACKUP" ] && [ -f "$SCHEMA_BACKUP" ]; then
        cp -f "$SCHEMA_BACKUP" "$FLUTTER_SCHEMA"
        rm -f "$SCHEMA_BACKUP"
        SCHEMA_BACKUP=""
    fi
}
if [ "$THRONE_KERNEL" = michongs ]; then
    SCHEMA_BACKUP="$(mktemp)"
    if [ -f "$FLUTTER_SCHEMA" ]; then
        cp -a "$FLUTTER_SCHEMA" "$SCHEMA_BACKUP"
    else
        rm -f "$SCHEMA_BACKUP"
        SCHEMA_BACKUP=""
    fi
    git checkout -- "$FLUTTER_SCHEMA" 2>/dev/null || true
    trap restore_flavor_schema EXIT
fi

command -v gh >/dev/null || die "gh required"
gh auth status >/dev/null 2>&1 || die "gh not authenticated"
if [ -n "$(git status --porcelain)" ]; then die "working tree has uncommitted changes; commit first"; fi
[ -n "$DECLARED" ] || die "VERSION_NAME missing"
[ -n "$VERSION_CODE" ] || die "VERSION_CODE missing"
if gh api "repos/$REPO/git/ref/tags/$TAG" >/dev/null 2>&1; then die "tag $TAG already exists"; fi
top="$(sed -n 's/^####[[:space:]]\{1,\}\([^[:space:]]*\).*/\1/p' CHANGELOG.md | head -1)"
if [ "$top" != "$DECLARED" ]; then die "CHANGELOG top is $top, expected $DECLARED"; fi
bash buildScript/release_notes.sh "$DECLARED" >/dev/null || die "no release notes for $DECLARED"

# --- signing (same key as previews) ---
# No default paths: the keystore and password file must come from the environment
# (or a repo-external config) so a different machine never reuses a stale key.
KEYSTORE="${LOCAL_SIGNING_KEYSTORE:-}"
PASS_FILE="${LOCAL_SIGNING_PASS_FILE:-}"
ALIAS="${LOCAL_SIGNING_KEY_ALIAS:-throne-release}"
[ -f "$KEYSTORE" ] || die "keystore not found: ${KEYSTORE:-<empty>} (set LOCAL_SIGNING_KEYSTORE)"
if [ -n "${LOCAL_SIGNING_STORE_PASS:-}" ]; then STORE_PASS="$LOCAL_SIGNING_STORE_PASS"; elif [ -f "$PASS_FILE" ]; then STORE_PASS="$(sed -n 's/^STORE_PASS=//p' "$PASS_FILE" | head -1)"; else die "no store password"; fi
[ -n "$STORE_PASS" ] || die "empty store password"
# Portable base64 (GNU -w vs BSD/macOS): strip the newlines ourselves.
SIGNING_KEYSTORE_B64="$(base64 < "$KEYSTORE" | tr -d '\n')"
SIGNING_STORE_PASSWORD="$STORE_PASS"
SIGNING_KEY_ALIAS="$ALIAS"
SIGNING_KEY_PASSWORD="${LOCAL_SIGNING_KEY_PASS:-$STORE_PASS}"
# -storepass:env keeps the password off the command line (ps / /proc/*/cmdline).
KEYSTORE_PASS_ENV="$STORE_PASS"
UPDATE_SIGNER_SHA256="$(KEYSTORE_PASS_ENV="$KEYSTORE_PASS_ENV" "$JAVA_HOME/bin/keytool" -exportcert -keystore "$KEYSTORE" -storepass:env KEYSTORE_PASS_ENV -alias "$ALIAS" | sha256sum | cut -d' ' -f1)"
export SIGNING_KEYSTORE_B64 SIGNING_STORE_PASSWORD SIGNING_KEY_ALIAS SIGNING_KEY_PASSWORD UPDATE_SIGNER_SHA256
SHA="$(git rev-parse HEAD)"
say "stable $TAG  versionCode $(( VERSION_CODE * 1000 + BUILD_NUMBER ))  ABIs $THRONE_ABIS  commit ${SHA:0:12}"

# --- inputs for the full kernel + AAR + schema ---
# Dependency order, the same one local-release.sh uses: the core patch produces
# the schema, the schema is part of flutter/assets, and the Flutter AAR input
# stamp hashes flutter/assets. Building the AAR first stamps an AAR that the
# --check below rejects ("stale: flutter AAR") whenever the schema changed, and
# always when a kernel step installs a flavor schema (THRONE_KERNEL=michongs).
export THRONE_FLAVOR=full
bash tools/local-build/local-inputs.sh --only=core >/dev/null
bash tools/local-build/local-inputs.sh --only=schema >/dev/null
bash tools/local-build/local-inputs.sh --only=routeprofiles >/dev/null
bash tools/local-build/local-inputs.sh --only=flutter >/dev/null
bash tools/local-build/local-inputs.sh --check >/dev/null || die "build inputs missing"

# --- build full stable + package the updater asset set ---
THRONE_CHANNEL=stable THRONE_BUILD="$BUILD_NUMBER" ./gradlew --stacktrace -Pthrone.flavor=full -Pthrone.abis="$THRONE_ABIS" app:assembleOssRelease
rm -rf "$PWD/dist"; mkdir -p "$PWD/dist"
"$PYTHON" buildScript/release_assets.py app/build/outputs/apk/oss/release "$PWD/dist" stable || die "release_assets failed"

# --- build lite stable (arm64) and add it as an extra asset ---
export THRONE_FLAVOR=lite
bash tools/local-build/local-inputs.sh --only=core >/dev/null
# Clear the APK output tree first: it is never emptied between builds, so a stale
# *-lite-*.apk from a previous version would otherwise be selected below.
rm -rf app/build/outputs/apk
THRONE_CHANNEL=stable THRONE_BUILD="$BUILD_NUMBER" ./gradlew --stacktrace -Pthrone.flavor=lite -Pthrone.abis="$THRONE_ABIS" app:assembleOssRelease
shopt -s nullglob
lite_apks=(app/build/outputs/apk/oss/release/*-"$DECLARED"-lite-*.apk)
shopt -u nullglob
[ "${#lite_apks[@]}" -eq 1 ] || die "expected exactly one lite apk for $DECLARED, found ${#lite_apks[@]}"
# Validate and stage it exactly like the full APKs (signer, version, ABI,
# SHA256SUMS-lite) instead of trusting whatever the glob picked.
"$PYTHON" buildScript/release_assets.py --lite app/build/outputs/apk/oss/release "$PWD/dist" \
    || die "lite release_assets validation failed"
say "packaged:"; ls -1 "$PWD/dist"
# The APKs already carry the flavor schema; put the tracked copy back before
# publishing so the checkout is clean again (the EXIT trap repeats this on failure).
restore_flavor_schema

# --- publish one stable release (full = latest/updater, lite = extra) ---
GH_TOKEN="${GH_TOKEN:-$(gh auth token)}" GH_REPO="$REPO" VERSION_NAME="$DECLARED" NOTES_VERSION="$DECLARED" TAG="$TAG" PRERELEASE=false TARGET_SHA="$SHA" GITHUB_SHA="$SHA" bash buildScript/publish_release.sh
gh release edit "$TAG" -R "$REPO" --latest
say "done: $TAG (stable; lite arm64 extra assets)"