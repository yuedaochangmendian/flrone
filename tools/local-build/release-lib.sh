#!/usr/bin/env bash
# Shared preflight helpers for the local release scripts (local-release.sh and
# local-stable.sh). Source after local-env.sh, from the repository root, under
# `set -euo pipefail`.

release_say() { echo "==> $*"; }
release_die() { echo "error: $*" >&2; exit 1; }

# gh CLI presence and auth. A keyring-backed login can time out on a
# headless/slow session while `gh auth token` still works, so prefer the token.
release_ensure_gh() {
    command -v gh >/dev/null || release_die "gh is required (release upload and tag lookup)"
    if [ -z "${GH_TOKEN:-}" ]; then
        GH_TOKEN="$(gh auth token 2>/dev/null || true)"
        export GH_TOKEN
    fi
    gh auth status >/dev/null 2>&1 || [ -n "${GH_TOKEN:-}" ] \
        || release_die "gh is not authenticated (gh auth login)"
}

# gh does not read git's proxy configuration; reuse the build proxy when it is
# actually listening. local-env defaults it to 127.0.0.1:7890, so a machine whose
# proxy app is closed would otherwise fail every gh call (auth, tags, upload).
release_use_gh_proxy() {
    if [ -n "${LOCAL_BUILD_PROXY:-}" ] && curl -s -m 2 -x "http://$LOCAL_BUILD_PROXY" \
        -o /dev/null "https://api.github.com/zen" 2>/dev/null; then
        export HTTPS_PROXY="http://$LOCAL_BUILD_PROXY" HTTP_PROXY="http://$LOCAL_BUILD_PROXY"
    fi
}

release_read_version() {
    DECLARED="$(sed -n 's/^VERSION_NAME=//p' nb4a.properties | tr -d '\r[:space:]')"
    VERSION_CODE="$(sed -n 's/^VERSION_CODE=//p' nb4a.properties | tr -d '\r[:space:]')"
    [ -n "$DECLARED" ] || release_die "VERSION_NAME is missing in nb4a.properties"
    [ -n "$VERSION_CODE" ] || release_die "VERSION_CODE is missing in nb4a.properties"
    SHA="$(git rev-parse HEAD)"
}

release_require_clean_tree() {
    local allow_dirty="${1:-false}"
    if [ "$allow_dirty" != true ] && [ -n "$(git status --porcelain)" ]; then
        release_die "the working tree has uncommitted changes; commit them first (or pass --allow-dirty)"
    fi
}

# One local-inputs run refreshes every build input in dependency order (core ->
# schema -> flutter AAR -> routeprofiles -> dashboard) and ends with its own
# --check. Steps are content-stamped, so unchanged inputs are cheap no-ops, and
# no explicit pre-step is needed before a release.
release_refresh_inputs() {
    bash tools/local-build/local-inputs.sh >/dev/null \
        || release_die "could not refresh the build inputs; run 'bash tools/local-build/local-inputs.sh' to see why"
}

# Resolve the release keystore and password and export the Gradle signing
# environment. There are no default key-material paths: the keystore and
# password must come from the environment (or a repo-external config) so a
# different machine never reuses a stale key. A different key is a signature
# conflict on every installed device, so the script refuses to guess one.
# -storepass:env keeps the password off the command line (ps / cmdline).
release_read_signing() {
    KEYSTORE="${LOCAL_SIGNING_KEYSTORE:-}"
    PASS_FILE="${LOCAL_SIGNING_PASS_FILE:-}"
    ALIAS="${LOCAL_SIGNING_KEY_ALIAS:-throne-release}"
    [ -f "$KEYSTORE" ] || release_die "release keystore not found: ${KEYSTORE:-<empty>} (set LOCAL_SIGNING_KEYSTORE)"
    if [ -n "${LOCAL_SIGNING_STORE_PASS:-}" ]; then
        STORE_PASS="$LOCAL_SIGNING_STORE_PASS"
    elif [ -f "$PASS_FILE" ]; then
        STORE_PASS="$(sed -n 's/^STORE_PASS=//p' "$PASS_FILE" | head -1)"
    else
        release_die "no store password: set LOCAL_SIGNING_STORE_PASS or LOCAL_SIGNING_PASS_FILE"
    fi
    [ -n "$STORE_PASS" ] || release_die "the store password file has no STORE_PASS= line"
    # Portable base64 (GNU -w vs BSD/macOS): strip the newlines ourselves.
    SIGNING_KEYSTORE_B64="$(base64 < "$KEYSTORE" | tr -d '\n')"
    SIGNING_STORE_PASSWORD="$STORE_PASS"
    SIGNING_KEY_ALIAS="$ALIAS"
    SIGNING_KEY_PASSWORD="${LOCAL_SIGNING_KEY_PASS:-$STORE_PASS}"
    KEYSTORE_PASS_ENV="$STORE_PASS"
    UPDATE_SIGNER_SHA256="$(KEYSTORE_PASS_ENV="$KEYSTORE_PASS_ENV" "$JAVA_HOME/bin/keytool" -exportcert \
        -keystore "$KEYSTORE" -storepass:env KEYSTORE_PASS_ENV -alias "$ALIAS" | sha256sum | cut -d' ' -f1)"
    [ -n "$UPDATE_SIGNER_SHA256" ] || release_die "could not read the signing certificate from $KEYSTORE (alias $ALIAS)"
    export SIGNING_KEYSTORE_B64 SIGNING_STORE_PASSWORD SIGNING_KEY_ALIAS SIGNING_KEY_PASSWORD UPDATE_SIGNER_SHA256
}
