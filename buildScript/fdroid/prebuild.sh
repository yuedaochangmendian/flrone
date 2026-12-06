#!/bin/bash
set -euo pipefail

# Run from the repository root: every path below (nb4a.properties, buildScript/,
# tools/, app/src) is repo-relative, and the script may be invoked from any CWD.
cd "$(dirname "$0")/../.."

# Build deployment/android-cshared/<abi>/libthrone.so and the sing-box schema asset from
# throneproj/Throne at the ref pinned in nb4a.properties (Go + ANDROID_HOME/ANDROID_NDK_HOME
# set), the same as .github/actions/throne-core. No gomobile/gobind.
THRONE_CORE_REF=$(sed -n 's/^THRONE_CORE_REF=//p' nb4a.properties | tr -d '\r[:space:]')
test -n "$THRONE_CORE_REF"
THRONE_DIR="${THRONE_DIR:-$PWD/../Throne}"
# Only delete a directory this script created (it carries .flrone-throne-scratch)
# or one the caller explicitly allowed: a real ../Throne worktree with uncommitted
# work must not be lost on the first run.
if [ -e "$THRONE_DIR" ]; then
    if [ -f "$THRONE_DIR/.flrone-throne-scratch" ] || [ "${ALLOW_RM_THRONE_DIR:-0}" = "1" ]; then
        rm -rf "$THRONE_DIR"
    else
        echo "error: refusing to delete $THRONE_DIR (no .flrone-throne-scratch marker; set ALLOW_RM_THRONE_DIR=1 to override)" >&2
        exit 1
    fi
fi
git init -q "$THRONE_DIR"
: > "$THRONE_DIR/.flrone-throne-scratch"
git -C "$THRONE_DIR" remote add origin https://github.com/throneproj/Throne
git -C "$THRONE_DIR" fetch -q --depth 1 origin "$THRONE_CORE_REF"
git -C "$THRONE_DIR" checkout -q --detach FETCH_HEAD

bash buildScript/apply-core-patch.sh "$THRONE_DIR"

DEST="$PWD/deployment/android-cshared"
bash buildScript/build-cshared.sh "$THRONE_DIR" "$DEST"

SCHEMA="$PWD/app/src/main/assets/schema/sing-box.json"
mkdir -p "$(dirname "$SCHEMA")"
TAGS=$(sed -n 's/^TAGS="\(.*\)"$/\1/p' "$THRONE_DIR/script/build_android.sh")
test -n "$TAGS"
# The michongs fork's with_xhttp tag is appended by build-cshared.sh, not present in
# the patched script's TAGS=, so add it here too: otherwise the shipped kernel has
# XHTTP and the schema does not (the drift docs/michongs-schema-p0.md prevents).
THRONE_KERNEL_RESOLVED="${THRONE_KERNEL:-}"
if [ -z "$THRONE_KERNEL_RESOLVED" ]; then
    THRONE_KERNEL_RESOLVED="$(sed -n 's/^THRONE_KERNEL=//p' nb4a.properties | tr -d '\r[:space:]')"
fi
THRONE_KERNEL_RESOLVED="${THRONE_KERNEL_RESOLVED:-ext}"
if [ "$THRONE_KERNEL_RESOLVED" = michongs ]; then TAGS="$TAGS,with_xhttp"; fi
(cd "$THRONE_DIR/core" && CGO_ENABLED=0 go run -trimpath -ldflags=-checklinkname=0 -tags "$TAGS,with_purego" ./cmd/schemagen -o "$SCHEMA")

# The three remote inputs must use the SAME immutable SHAs CI and local builds
# use. Fetching a moving branch head made the F-Droid APK bundle a different
# snapshot than every other build of the same tag. The pins live in the composite
# actions; parse them with the same `pin_from` logic tools/local-build/local-inputs.sh
# uses (POSIX sed, no bash-only features) so there is a single source of truth.
pin_from() { # pin_from <file> <VAR>
    sed -n "s/.*\b$2=\([0-9a-f]\{40\}\).*/\1/p" "$1" | head -1
}
die() { echo "error: $*" >&2; exit 1; }

ROUTE_ACTION=".github/actions/routeprofiles/action.yml"
BETT_RULES_REF=$(pin_from "$ROUTE_ACTION" BETT_RULES_REF)
[ -n "$BETT_RULES_REF" ] || die "BETT_RULES_REF missing in $ROUTE_ACTION"

# Bundle the generated bett-rules catalog and the checked-in bett-only templates
# (same as .github/actions/routeprofiles).
ROUTES="$PWD/app/src/main/assets/routeprofiles"
rm -rf "$ROUTES"
mkdir -p "$ROUTES/profile"
python3 tools/local-build/gen_srslist.py \
    --ref "$BETT_RULES_REF" \
    --out "$ROUTES/srslist.h"
test -s "$ROUTES/srslist.h" || die "srslist.h is missing or empty"
cp buildScript/routeprofiles/templates/*.json "$ROUTES/profile/"
python3 tools/local-build/check_routeprofiles.py --assets "$ROUTES" --ref "$BETT_RULES_REF"

# Bundle the sing-box dashboard (same as .github/actions/sing-box-dashboard).
DASH_ACTION=".github/actions/sing-box-dashboard/action.yml"
DASHBOARD_REF=$(pin_from "$DASH_ACTION" DASHBOARD_REF)
[ -n "$DASHBOARD_REF" ] || die "DASHBOARD_REF missing in $DASH_ACTION"
DASHBOARD="$PWD/app/src/main/assets/sb-dashboard"
rm -rf "$DASHBOARD"
mkdir -p "$DASHBOARD"
curl -fsSL --retry 3 "https://codeload.github.com/SagerNet/sing-box-dashboard/tar.gz/$DASHBOARD_REF" \
    | tar -xz --strip-components=1 -C "$DASHBOARD"
# aapt silently drops dot files and "_"-prefixed directories without failing the
# build, so remove/forbid them here just like the dashboard CI action does.
find "$DASHBOARD" -type f -name '.*' -delete
if [ -n "$(find "$DASHBOARD" -type d -name '_*')" ]; then
    die "the dashboard has _-prefixed directories the APK would lack"
fi
test -s "$DASHBOARD/index.html" || die "the dashboard has no index.html"
python3 buildScript/dashboard_css.py "$DASHBOARD"
python3 buildScript/dashboard_slim.py "$DASHBOARD"

# F-Droid builds stable tags: the same versionCode as the GitHub release (VERSION_CODE * 1000 + 999).
grep -q '^throne.build=' gradle.properties || printf '\nthrone.build=999\n' >> gradle.properties
