#!/usr/bin/env bash
# Prepare every build input `.github/actions/*` prepares, so a full Gradle build
# (and the unit-test job) can run on this machine:
#
#   source tools/local-build/local-env.sh
#   bash tools/local-build/local-inputs.sh          # all inputs
#   bash tools/local-build/local-inputs.sh --check  # verify presence AND content stamps
#   bash tools/local-build/local-inputs.sh --only=flutter,routeprofiles
#   bash tools/local-build/local-inputs.sh --force-core   # rebuild the kernel even if unchanged
#   bash tools/local-build/local-inputs.sh --force        # rebuild everything
#
# The core and Flutter steps are content-keyed: an unchanged overlay/AAR input
# set reuses the built artifacts, a changed one rebuilds them. --check reports
# a stale kernel/AAR, so a release cannot ship bytes from an older overlay.
#
# Steps, mirroring the CI actions:
#   flutter        flutter/build/host/outputs/repo (io.flrone.ui:flutter_release)
#   core           deployment/android-cshared/<abi>/libthrone.so
#   schema         app/src/main/assets/schema/sing-box.json
#   routeprofiles  app/src/main/assets/routeprofiles/srslist.h + profile/
#   dashboard      app/src/main/assets/sb-dashboard/index.html
#
# All remote pulls use the pins the workflows use (THRONE_CORE_REF in
# nb4a.properties, BETT_RULES_REF in the routeprofiles action, DASHBOARD_REF in
# the dashboard action), so a local build is the same snapshot CI builds. The
# bett-rules catalog generator uses a blob-less partial clone of the pinned
# commit, so it needs git and network but no GitHub API token.

set -euo pipefail

cd "$(dirname "$0")/../.."
# shellcheck disable=SC1091
source tools/local-build/local-env.sh

ROOT="$PWD"
THRONE_DIR="$LOCAL_BUILD_CACHE/Throne-$(sed -n 's/^THRONE_CORE_REF=//p' nb4a.properties | tr -d '\r[:space:]')"
# Edition: full (default) or lite (-Pthrone.flavor / THRONE_FLAVOR). lite lands in a
# separate kernel directory and stamp so the two kernels never overwrite each other.
THRONE_FLAVOR="${THRONE_FLAVOR:-full}"
case "$THRONE_FLAVOR" in full|lite) ;; *) echo "error: THRONE_FLAVOR must be full or lite, got $THRONE_FLAVOR" >&2; exit 2 ;; esac
# Kernel flavor selects the schema source. ext (default) regenerates the schema
# from the patched kernel; michongs installs the committed MiChongs schema
# (flutter/assets/schema/sing-box.michongs.json) into both schema paths instead
# of regenerating. Same precedence as apply-core-patch.sh: env, nb4a.properties, ext.
THRONE_KERNEL="${THRONE_KERNEL:-}"
if [ -z "$THRONE_KERNEL" ] && [ -f "$ROOT/nb4a.properties" ]; then
    THRONE_KERNEL="$(sed -n 's/^THRONE_KERNEL=//p' "$ROOT/nb4a.properties" | tr -d '\r[:space:]')"
fi
THRONE_KERNEL="${THRONE_KERNEL:-ext}"
case "$THRONE_KERNEL" in ext|michongs) ;; *) echo "error: THRONE_KERNEL must be ext or michongs (got '$THRONE_KERNEL')" >&2; exit 2 ;; esac
MICHONGS_SCHEMA="$ROOT/flutter/assets/schema/sing-box.michongs.json"
# Kernel fork pin parameters (THRONE_KERNEL=michongs). Keep in sync with the
# defaults in buildScript/apply-core-patch.sh; the core/schema stamps hash these
# so a pin bump (or a local fork path content change) forces a rebuild.
SINGBOX_FORK_REPO="${SINGBOX_FORK_REPO:-github.com/yuedaochangmendian/sbextend}"
SINGBOX_FORK_VERSION="${SINGBOX_FORK_VERSION:-v1.15.0-alpha.16-michongs.8}"
SINGBOX_FORK_UTLS_VERSION="${SINGBOX_FORK_UTLS_VERSION:-v0.0.0-20261204161730-77cc72a5b3e6}"
CORE_DEST="$ROOT/deployment/android-cshared"
if [ "$THRONE_FLAVOR" = lite ]; then CORE_DEST="$CORE_DEST-lite"; fi
CORE_STAMP="$CORE_DEST/.input-stamp"
SCHEMA_OUT="$ROOT/app/src/main/assets/schema/sing-box.json"
# The Flutter JSON editor bundles its own copy of the same generated schema
# (pubspec assets/schema/). It is checked in so the AAR can build before the
# kernel step runs; every generation must overwrite it or the editor drifts.
FLUTTER_SCHEMA="$ROOT/flutter/assets/schema/sing-box.json"
ROUTE_DEST="$ROOT/app/src/main/assets/routeprofiles"
DASH_DEST="$ROOT/app/src/main/assets/sb-dashboard"
AAR_REPO="$ROOT/flutter/build/host/outputs/repo"
AAR_STAMP="$AAR_REPO/io/flrone/ui/flutter_release/1.0/.input-stamp"
STAMP_DIR="$ROOT/.local-build-stamps"
SCHEMA_STAMP="$STAMP_DIR/schema"
SCHEMA_SOURCE_STAMP="$STAMP_DIR/schema-source"
ROUTE_STAMP="$STAMP_DIR/routeprofiles"
DASH_STAMP="$STAMP_DIR/dashboard"

pin_from() { # pin_from <file> <VAR>
    sed -n "s/.*\b$2=\([0-9a-f]\{40\}\).*/\1/p" "$1" | head -1
}

say() { echo "==> $*"; }
die() { echo "error: $*" >&2; exit 1; }

# Content hashes, not mtimes: a checkout or a touch must not decide whether the
# shipped native kernel / Flutter AAR is current. Hashes the tracked files plus
# untracked, non-ignored files under each path (git ls-files --cached --others
# --exclude-standard), so edits to new non-ignored sources also force a rebuild;
# gitignored build outputs are excluded.
hash_tracked() { # hash_tracked <path>...
    ( cd "$ROOT" && git ls-files -z --cached --others --exclude-standard -- "$@" | xargs -0 -r sha256sum ) \
        | sha256sum | cut -d' ' -f1
}

# Deterministic key for the michongs fork pin. A git module contributes repo@version;
# a filesystem path (local validation) also hashes the tree so editing the fork
# forces a rebuild. Excludes .git and large build artifacts.
kernel_fork_stamp_key() {
    case "$SINGBOX_FORK_REPO" in
        /*|[A-Za-z]:*)
            if [ -d "$SINGBOX_FORK_REPO" ]; then
                printf 'path:%s:%s' "$SINGBOX_FORK_REPO" \
                    "$( ( cd "$SINGBOX_FORK_REPO" && find . -type f \
                        -not -path './.git/*' -not -path './build/*' \
                        -not -name '*.so' -not -name '*.exe' -not -name '*.a' \
                        -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum ) | sha256sum | cut -d' ' -f1)"
            else
                printf 'path-missing:%s' "$SINGBOX_FORK_REPO"
            fi
            ;;
        *) printf 'module:%s@%s' "$SINGBOX_FORK_REPO" "$SINGBOX_FORK_VERSION" ;;
    esac
}

core_input_stamp() {
    local ref go_version ndk_version pgo_key
    ref="$(sed -n 's/^THRONE_CORE_REF=//p' nb4a.properties | tr -d '\r[:space:]')"
    go_version="$("$GO" version 2>/dev/null || echo missing)"
    ndk_version="$(sed -n 's/^Pkg.Revision *= *//p' "$ANDROID_NDK_HOME/source.properties" 2>/dev/null | head -1)"
    pgo_key="${PGO:-off}"
    case "$pgo_key" in
        auto)
            pgo_key="auto:$(sha256sum "$THRONE_DIR/core/cgoentry/default.pgo" 2>/dev/null | cut -d' ' -f1)" ;;
        off|0|"") ;;
        *)
            [ -f "$pgo_key" ] && pgo_key="file:$(sha256sum "$pgo_key" | cut -d' ' -f1)" ;;
    esac
    {
        hash_tracked buildScript/core-patch buildScript/cgoentry buildScript/build-cshared.sh buildScript/apply-core-patch.sh
        printf '%s\n' "core-ref=$ref" "go=$go_version" "ndk=$ANDROID_NDK_HOME" "ndk-rev=$ndk_version" \
            "singbox=${SINGBOX_EXT_VERSION:-default}" "sing=${SING_FORK_VERSION:-default}" \
            "abis=${ABIS:-arm64-v8a}" "pgo=$pgo_key" "flavor=$THRONE_FLAVOR" \
            "kernel=$THRONE_KERNEL"
        if [ "$THRONE_KERNEL" = michongs ]; then
            printf 'fork-utls=%s\nfork-key=%s\n' "$SINGBOX_FORK_UTLS_VERSION" "$(kernel_fork_stamp_key)"
        fi
    } | sha256sum | cut -d' ' -f1
}

flutter_input_stamp() {
    local flutter_version
    # `flutter --version` costs several seconds (it may touch the SDK). The
    # cached version JSON carries the same framework revision/channel; fall
    # back to the command only when the SDK was installed without it.
    flutter_version="$(sha256sum "$(dirname "$FLUTTER_BIN")/cache/flutter.version.json" 2>/dev/null | cut -d' ' -f1)"
    if [ -z "$flutter_version" ]; then
        flutter_version="$("$FLUTTER_BIN" --version 2>/dev/null | head -1)"
    fi
    {
        # Same inputs as CI's AAR cache key / build-inputs-key.sh: flutter/lib,
        # assets, shaders, pubspec.yaml/lock and the manifest. flutter/android and
        # analysis_options.yaml are not AAR inputs (no android module in this
        # Flutter tree; analysis only), so leave them out here too -- otherwise a
        # local stamp and a CI key could disagree about identical AAR inputs.
        hash_tracked flutter/lib flutter/assets flutter/shaders \
            flutter/pubspec.yaml flutter/pubspec.lock flutter/flclash-manifest.json
        printf '%s\n' "flutter=$flutter_version" "aar=release-no-debug-no-profile"
    } | sha256sum | cut -d' ' -f1
}

core_libs_present() {
    local _abis abi
    IFS=',' read -r -a _abis <<< "${ABIS:-arm64-v8a}"
    for abi in "${_abis[@]}"; do
        [ -s "$CORE_DEST/$abi/libthrone.so" ] || return 1
    done
}

aar_present() {
    [ -d "$AAR_REPO/io/flrone/ui" ]
}

schema_input_stamp() {
    local tags schema_src
    tags="$(sed -n 's/^TAGS="\(.*\)"$/\1/p' "$THRONE_DIR/script/build_android.sh" 2>/dev/null)"
    if [ "$THRONE_KERNEL" = michongs ]; then
        schema_src="michongs:$(sha256sum "$MICHONGS_SCHEMA" 2>/dev/null | cut -d' ' -f1)"
    else
        schema_src="ext:generated"
    fi
    {
        core_input_stamp
        printf 'tags=%s\n' "$tags"
        printf 'kernel=%s\nschema-src=%s\n' "$THRONE_KERNEL" "$schema_src"
    } | sha256sum | cut -d' ' -f1
}

route_input_stamp() {
    local action=".github/actions/routeprofiles/action.yml"
    {
        hash_tracked "$action" tools/local-build/gen_srslist.py \
            tools/local-build/check_routeprofiles.py buildScript/routeprofiles/templates/*.json \
            .github/actions/routeprofiles/bett-rules-counts.json
        printf 'bett=%s\n' "$(pin_from "$action" BETT_RULES_REF)"
    } | sha256sum | cut -d' ' -f1
}

dashboard_input_stamp() {
    local action=".github/actions/sing-box-dashboard/action.yml"
    {
        hash_tracked "$action" buildScript/dashboard_css.py buildScript/dashboard_slim.py
        printf 'ref=%s\n' "$(pin_from "$action" DASHBOARD_REF)"
    } | sha256sum | cut -d' ' -f1
}

# --- steps --------------------------------------------------------------------

step_flutter() {
    local stamp
    stamp="$(flutter_input_stamp)"
    if [ "${FORCE_FLUTTER:-false}" != true ] && aar_present && [ -f "$AAR_STAMP" ] \
        && [ "$(cat "$AAR_STAMP")" = "$stamp" ]; then
        say "Flutter AAR inputs unchanged ($stamp); reusing $AAR_REPO"
        return
    fi
    say "Flutter AAR ($("$FLUTTER_BIN" --version 2>/dev/null | head -1))"
    ( cd flutter && "$FLUTTER_BIN" pub get && "$FLUTTER_BIN" build aar --no-debug --no-profile )
    aar_present || die "flutter build aar produced no io.flrone.ui artifact"
    printf '%s\n' "$stamp" > "$AAR_STAMP"
}

# A stamp proves the *inputs*; the staged kernel must also carry the pinned
# fork's version tag. An interrupted run can leave a stamp for the new pin next
# to the old .so (observed with michongs.4 -> .5), and the stamp alone would
# then reuse it. The grep is cheap next to a 50 MB cshared build.
core_libs_match_pin() {
    if [ "$THRONE_KERNEL" != michongs ]; then
        return 0
    fi
    local want so
    case "$SINGBOX_FORK_VERSION" in
        *-michongs.*) want="${SINGBOX_FORK_VERSION##*-michongs.}" ;;
        *) return 0 ;;
    esac
    for so in "$CORE_DEST"/*/libthrone.so; do
        [ -f "$so" ] || continue
        if ! grep -aq "michongs.${want}" "$so"; then
            say "staged kernel does not carry michongs.${want}: $so"
            return 1
        fi
    done
    return 0
}

step_core() {
    local ref stamp
    ref="$(sed -n 's/^THRONE_CORE_REF=//p' nb4a.properties | tr -d '\r[:space:]')"
    test -n "$ref" || die "THRONE_CORE_REF missing in nb4a.properties"
    stamp="$(core_input_stamp)"
    if [ "${FORCE_CORE:-false}" != true ] && core_libs_present && [ -f "$CORE_STAMP" ] \
        && [ "$(cat "$CORE_STAMP")" = "$stamp" ] && core_libs_match_pin; then
        say "core inputs unchanged ($stamp); reusing $CORE_DEST"
        return
    fi

    if [ ! -d "$THRONE_DIR/core/mobile" ]; then
        say "Throne checkout at $ref (codeload tarball, no git history needed)"
        mkdir -p "$LOCAL_BUILD_CACHE"
        local tmp
        tmp="$(mktemp -d)"
        local_build_curl "https://codeload.github.com/throneproj/Throne/tar.gz/$ref" -o "$tmp/throne.tgz"
        mkdir -p "$THRONE_DIR"
        tar -xzf "$tmp/throne.tgz" --strip-components=1 -C "$THRONE_DIR"
        rm -rf "$tmp"
    else
        say "Throne checkout reused: $THRONE_DIR"
    fi

    # The self-owned fork tags are not in sum.golang.org; make the checksum bypass
    # (and GOPRIVATE) apply to the whole kernel build (apply + build-cshared), not
    # only `go mod tidy`.
    local fork_private
    if [ "$THRONE_KERNEL" = michongs ]; then
        case "$SINGBOX_FORK_REPO" in
            /*|[A-Za-z]:*) fork_private='github.com/MiChongs/*' ;;
            *) fork_private="${SINGBOX_FORK_REPO},github.com/MiChongs/*" ;;
        esac
    else
        fork_private='github.com/yuedaochangmendian/*'
    fi
    export GONOSUMDB="${GONOSUMDB:+$GONOSUMDB,}${fork_private}"
    export GOPRIVATE="${GOPRIVATE:+$GOPRIVATE,}${fork_private}"

    say "Applying the core bridge overlay"
    bash buildScript/apply-core-patch.sh "$THRONE_DIR"

    say "Building the c-shared kernel (${ABIS:-arm64-v8a})"
    DEST="$CORE_DEST" bash buildScript/build-cshared.sh "$THRONE_DIR"

    core_libs_present || die "the c-shared build left a missing ABI under $CORE_DEST"
    printf '%s\n' "$stamp" > "$CORE_STAMP"
}

step_schema() {
    test -d "$THRONE_DIR/core" || die "run the core step first (no checkout at $THRONE_DIR)"
    local stamp tags
    stamp="$(schema_input_stamp)"
    if [ "$THRONE_KERNEL" = michongs ]; then
        [ -s "$MICHONGS_SCHEMA" ] || die "missing committed michongs schema: $MICHONGS_SCHEMA"
        say "michongs flavor: installing committed MiChongs schema (no kernel regeneration)"
        mkdir -p "$(dirname "$SCHEMA_OUT")" "$(dirname "$FLUTTER_SCHEMA")"
        cp -f "$MICHONGS_SCHEMA" "$SCHEMA_OUT"
        cp -f "$MICHONGS_SCHEMA" "$FLUTTER_SCHEMA"
        mkdir -p "$STAMP_DIR"
        printf '%s\n' "$stamp" > "$SCHEMA_STAMP"
        printf '%s\n' "$THRONE_KERNEL" > "$SCHEMA_SOURCE_STAMP"
        return
    fi
    if [ "${FORCE_SCHEMA:-false}" != true ] && [ -s "$SCHEMA_OUT" ] && [ -f "$SCHEMA_STAMP" ] \
        && [ "$(cat "$SCHEMA_STAMP")" = "$stamp" ]; then
        say "schema inputs unchanged ($stamp); reusing $SCHEMA_OUT"
        mkdir -p "$(dirname "$FLUTTER_SCHEMA")"
        cp -f "$SCHEMA_OUT" "$FLUTTER_SCHEMA"
        printf '%s\n' "$THRONE_KERNEL" > "$SCHEMA_SOURCE_STAMP"
        return
    fi
    say "Generating the sing-box schema"
    tags="$(sed -n 's/^TAGS="\(.*\)"$/\1/p' "$THRONE_DIR/script/build_android.sh")"
    test -n "$tags" || die "TAGS= not found in $THRONE_DIR/script/build_android.sh"
    mkdir -p "$(dirname "$SCHEMA_OUT")"
    ( cd "$THRONE_DIR/core" && CGO_ENABLED=0 go run -trimpath -ldflags=-checklinkname=0 \
        -tags "$tags,with_purego" ./cmd/schemagen -o "$SCHEMA_OUT" )
    test -s "$SCHEMA_OUT" || die "schemagen produced no $SCHEMA_OUT"
    mkdir -p "$(dirname "$FLUTTER_SCHEMA")"
    cp -f "$SCHEMA_OUT" "$FLUTTER_SCHEMA"
    mkdir -p "$STAMP_DIR"
    printf '%s\n' "$stamp" > "$SCHEMA_STAMP"
    printf '%s\n' "$THRONE_KERNEL" > "$SCHEMA_SOURCE_STAMP"
}

step_routeprofiles() {
    local action=".github/actions/routeprofiles/action.yml"
    local bett stamp
    bett="$(pin_from "$action" BETT_RULES_REF)"
    test -n "$bett" || die "BETT_RULES_REF missing in $action"
    stamp="$(route_input_stamp)"
    if [ "${FORCE_ROUTE:-false}" != true ] && [ -s "$ROUTE_DEST/srslist.h" ] \
        && [ -d "$ROUTE_DEST/profile" ] && [ -f "$ROUTE_STAMP" ] \
        && [ "$(cat "$ROUTE_STAMP")" = "$stamp" ]; then
        say "routeprofiles inputs unchanged ($stamp); reusing $ROUTE_DEST"
        return
    fi

    say "routeprofiles inputs (bett-rules $bett)"
    rm -rf "$ROUTE_DEST"
    mkdir -p "$ROUTE_DEST/profile"
    "$PYTHON" tools/local-build/gen_srslist.py \
        --ref "$bett" \
        --out "$ROUTE_DEST/srslist.h"
    test -s "$ROUTE_DEST/srslist.h" || die "srslist.h is missing or empty"
    cp buildScript/routeprofiles/templates/*.json "$ROUTE_DEST/profile/"
    "$PYTHON" tools/local-build/check_routeprofiles.py --assets "$ROUTE_DEST" --ref "$bett"
    mkdir -p "$STAMP_DIR"
    printf '%s\n' "$stamp" > "$ROUTE_STAMP"
}

step_dashboard() {
    local action=".github/actions/sing-box-dashboard/action.yml"
    local ref stamp
    ref="$(pin_from "$action" DASHBOARD_REF)"
    test -n "$ref" || die "DASHBOARD_REF missing in $action"
    stamp="$(dashboard_input_stamp)"
    if [ "${FORCE_DASHBOARD:-false}" != true ] && [ -s "$DASH_DEST/index.html" ] \
        && [ -f "$DASH_STAMP" ] && [ "$(cat "$DASH_STAMP")" = "$stamp" ]; then
        say "dashboard inputs unchanged ($stamp); reusing $DASH_DEST"
        return
    fi

    say "sing-box dashboard snapshot ($ref)"
    rm -rf "$DASH_DEST"
    mkdir -p "$DASH_DEST"
    local tmp
    tmp="$(mktemp -d)"
    local_build_curl "https://codeload.github.com/SagerNet/sing-box-dashboard/tar.gz/$ref" -o "$tmp/dashboard.tgz"
    tar -xzf "$tmp/dashboard.tgz" --strip-components=1 -C "$DASH_DEST"
    rm -rf "$tmp"
    # aapt drops dot files and `_`-prefixed directories without failing the build.
    find "$DASH_DEST" -type f -name '.*' -delete
    if [ -n "$(find "$DASH_DEST" -type d -name '_*')" ]; then
        die "the dashboard has _-prefixed directories the APK would lack"
    fi
    test -s "$DASH_DEST/index.html" || die "the dashboard has no index.html"
    "$PYTHON" buildScript/dashboard_css.py "$DASH_DEST"
    "$PYTHON" buildScript/dashboard_slim.py "$DASH_DEST"
    mkdir -p "$STAMP_DIR"
    printf '%s\n' "$stamp" > "$DASH_STAMP"
}

# --- check --------------------------------------------------------------------

check_all() {
    local missing=0
    check_file() { if [ ! -s "$1" ]; then echo "missing: $1"; missing=1; fi; }
    check_dir() { if [ ! -d "$1" ]; then echo "missing: $1"; missing=1; fi; }
    check_stamp() { # check_stamp <stamp-file> <expected> <label> <hint>
        if [ ! -f "$1" ] || [ "$(cat "$1")" != "$2" ]; then
            echo "stale: $3 (run: bash tools/local-build/local-inputs.sh $4)"
            missing=1
        fi
    }

    if aar_present; then
        check_stamp "$AAR_STAMP" "$(flutter_input_stamp)" "flutter AAR" "--only=flutter"
    else
        check_dir flutter/build/host/outputs/repo
    fi
    if core_libs_present; then
        check_stamp "$CORE_STAMP" "$(core_input_stamp)" "core kernel" "--only=core"
    else
        check_dir "$CORE_DEST"
        IFS=',' read -r -a _abis <<< "${ABIS:-arm64-v8a}"; for abi in "${_abis[@]}"; do check_file "$CORE_DEST/$abi/libthrone.so"; done
    fi
    check_file "$SCHEMA_OUT"
    if [ -s "$SCHEMA_OUT" ]; then
        check_stamp "$SCHEMA_STAMP" "$(schema_input_stamp)" "schema" "--only=schema"
        if [ ! -f "$SCHEMA_SOURCE_STAMP" ] || [ "$(cat "$SCHEMA_SOURCE_STAMP")" != "$THRONE_KERNEL" ]; then
            echo "stale: schema source (want $THRONE_KERNEL; run: bash tools/local-build/local-inputs.sh --only=schema)"
            missing=1
        fi
        # For michongs the tracked flutter copy is intentionally restored to the
        # ext default after a build, so only require the ext copy to match.
        if [ "$THRONE_KERNEL" != michongs ] && { [ ! -f "$FLUTTER_SCHEMA" ] || ! cmp -s "$SCHEMA_OUT" "$FLUTTER_SCHEMA"; }; then
            echo "stale: flutter schema copy (run: bash tools/local-build/local-inputs.sh --only=schema)"
            missing=1
        fi
    fi
    check_file "$ROUTE_DEST/srslist.h"
    if [ -s "$ROUTE_DEST/srslist.h" ]; then
        check_stamp "$ROUTE_STAMP" "$(route_input_stamp)" "routeprofiles" "--only=routeprofiles"
    fi
    check_dir "$DASH_DEST"
    check_file "$DASH_DEST/index.html"
    if [ -s "$DASH_DEST/index.html" ]; then
        check_stamp "$DASH_STAMP" "$(dashboard_input_stamp)" "dashboard" "--only=dashboard"
    fi

    if [ "$missing" = 0 ]; then
        echo "all build inputs present"
    else
        return 1
    fi
}

# --- dispatch ----------------------------------------------------------------

ONLY=""
MODE=all
FORCE_CORE=false
FORCE_FLUTTER=false
FORCE_SCHEMA=false
FORCE_ROUTE=false
FORCE_DASHBOARD=false
for arg in "$@"; do
    case "$arg" in
        --check) MODE=check ;;
        --only=*) ONLY="${arg#--only=}" ;;
        --force)
            FORCE_CORE=true; FORCE_FLUTTER=true; FORCE_SCHEMA=true
            FORCE_ROUTE=true; FORCE_DASHBOARD=true ;;
        --force-core) FORCE_CORE=true ;;
        --force-flutter) FORCE_FLUTTER=true ;;
        --force-schema) FORCE_SCHEMA=true ;;
        --force-route) FORCE_ROUTE=true ;;
        --force-dashboard) FORCE_DASHBOARD=true ;;
        -h|--help)
            sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
            exit 0
            ;;
        *) die "unknown argument: $arg" ;;
    esac
done

if [ "$MODE" = check ]; then
    check_all
    exit $?
fi

wanted() { # wanted <step>
    [ -z "$ONLY" ] && return 0
    case ",$ONLY," in *",$1,"*) return 0 ;; *) return 1 ;; esac
}

# core must precede schema; the rest are independent.
if wanted core; then step_core; fi
if wanted schema; then step_schema; fi
if wanted flutter; then step_flutter; fi
if wanted routeprofiles; then step_routeprofiles; fi
if wanted dashboard; then step_dashboard; fi

echo
say "inputs ready"
# A partial run (--only) is expected to leave other inputs absent, so only the
# full run asserts that every input is present.
if [ -z "$ONLY" ]; then check_all; fi
