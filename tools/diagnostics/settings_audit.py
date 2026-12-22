"""settings audit diagnostic for the B-box UI settings surface.

Three-way diff of what Throne stores, what the bridge exposes and what the UI edits:
  - store keys: SettingsRegistry.kt (`bool|int|long|string|oneOf|stringList("key" ...)`) and the
    `Key` object in Constants.kt (the camelCase keys DataStore binds through ktx delegates)
  - bridge keys: SettingsSchema.kt (`boolEntry|intEntry|textEntry|listEntry("key" ...)` and
    `Entry(bridgeKey = "key" ...)`) plus the RESET_ROW_ALIASES store-row map
  - UI keys: flutter/lib/pages/throne.dart (`Setting*(<title>, 'key' ...)`) and the keys each
    page's restoreDefaultsAction resets

A store key is covered when it is the row of some schema entry (camelToSnake(key), the key
itself, or an alias). A bridge key is covered when a Setting* control edits it. A UI key is
covered when a schema entry backs it.

The keys no column claims fall in three non-actionable books, kept apart so the diff only names
what batch work remains: NON_SETTING (runtime state, managed by code), SHELL_OWNED (a user
setting the B-box shell edits through its own store or flow, not the Throne settings surface) and
RESTORE_ONLY (a key no settings page on either side ever edits; it travels through restores).

Run from the repository root:
    uv run tools/diagnostics/settings_audit.py [--summary]
    uv run tools/diagnostics/settings_audit.py --self-test

Exit code 0 when every column is covered, 1 when any gap is listed. ANDROID_OMITTED
keys must still exist in the Kotlin schema; stale entries are a separate gap.
"""

from __future__ import annotations

import argparse
import re
import sys
import tempfile
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
SCHEMA = REPO_ROOT / "app/src/main/java/io/flrone/bridge/SettingsSchema.kt"

STORE_CALL = re.compile(r'(?:bool|int|long|string|oneOf|stringList)\(\s*"([A-Za-z0-9_]+)"')
KEY_CONST = re.compile(r'const val [A-Z0-9_]+ = "([A-Za-z0-9_]+)"')
BRIDGE_KEY = re.compile(
    r'(?:boolEntry|intEntry|textEntry|listEntry)\(\s*"([A-Za-z0-9_]+)"'
    r'|bridgeKey = "([A-Za-z0-9_]+)"'
    r'|Entry\(\s*"([A-Za-z0-9_]+)"'
)
ALIAS_ROW = re.compile(r'"([A-Za-z0-9_]+)"\s+to\s+"([A-Za-z0-9_]+)"')
_Q = r"[\"']"
UI_KEY = re.compile(r"Setting(?:Toggle|Text|Number|Lines|DnsServer|Json)\(\s*" + _Q + r"[^\"']*" + _Q + r"\s*,\s*" + _Q + r"([A-Za-z0-9_]+)" + _Q)
UI_CHOICE = re.compile(r"SettingChoice<[^>]*>\(\s*" + _Q + r"[^\"']*" + _Q + r"\s*,\s*" + _Q + r"([A-Za-z0-9_]+)" + _Q)
# settings.dart's own switch primitive, which reads box.settings and writes box.setSetting.
UI_NATIVE = re.compile(r"NativeToggle\(\s*" + _Q + r"[^\"']*" + _Q + r"\s*,\s*" + _Q + r"([A-Za-z0-9_]+)" + _Q)
UI_SET = re.compile(r"setSetting\(\s*" + _Q + r"([A-Za-z0-9_]+)" + _Q)
UI_READ = re.compile(r"settings\[\s*" + _Q + r"([A-Za-z0-9_]+)" + _Q + r"\s*\]")
RESTORE_KEYS = re.compile(r"restoreDefaultsAction\(\s*context\s*,\s*const\s*\[([^\]]*)\]")
RESTORE_KEY_ITEM = re.compile(r"[\"']([A-Za-z0-9_]+)[\"']")

# Store keys that are runtime state rather than user settings: they carry a selection, a
# history or a service status and are managed by code, never edited on a settings page.
# They are listed here so the diff only names actionable gaps.
NON_SETTING = {
    "current_group",            # GroupRepo's selected group
    "current_route_id",         # the route profile in use
    "direct_dns_history",       # DnsServerHistory input log
    "remote_dns_history",
    "route_auto_update_last",   # update timestamps
    "sub_auto_update_last",
    "profileId",                # DataStore.selectedProxy: the started node
    "profileCurrent",           # service bookkeeping
    "profileDirty",
    "profileGroup",
    "runningProfiles",
    "runningRoute",
    "serviceError",             # last start failure, shown as status
    "serviceErrorDns",
    "serviceErrorGeo",
    "serviceErrorRuleSets",
    "deviceId",                 # device identity for subscriptions
    "deviceName",
    "hwidFallback",
    "batteryPromptShown",       # one-shot prompts
    "previewHintDismissedVersion",
    "wifiPermissionAsked",
    "updateSkippedVersionCode",
    "resumeAfterUpdate",
    "logExportRedact",          # the log export dialog's checkbox state
    "subscriptionLink",         # share-sheet scratch
    "groupName",                # group form scratch
    "groupType",
    "warp_amnezia_packets",     # generated with the WARP identity, never edited
    "warp_masque_ifc_addrs",    # written by the MASQUE registration, never edited
    "proxy",                    # Key names shared with intents, not settings
    "vpn",
    "serverConfig",
}

# ADR 0005 phase 2: the UI-only overlay set lives in SettingsSchema.UI_ONLY_KEYS
# (the code-side single source of truth). Derived below so this audit cannot drift
# from the Kotlin/Dart authority. The four font keys are the former SETTINGS_KEY
# overlay; the rest are shell presentation keys in the preferences document.
def _ui_only_keys() -> set[str]:
    text = SCHEMA.read_text(encoding="utf-8")
    m = re.search(r"val UI_ONLY_KEYS: Set<String> = setOf\((.*?)\n\)", text, re.S)
    return set(re.findall(r'"([A-Za-z0-9_]+)"', m.group(1))) if m else set()

OVERLAY_SETTING = _ui_only_keys()

# User settings the B-box shell edits through its own store or its own flow rather than the
# Throne settings surface: the appearance page keeps its own theme and language, the B-box list
# presentation replaces the old layout options, and the backup page owns the WebDAV account.
# The account is now only a Dart-owned preferences document value; the four legacy rows below
# are device-local leftovers still recognised by the backup restore filter, not a mirror writer.
SHELL_OWNED = OVERLAY_SETTING | {
    # Keys that are still Dart-owned but are not in the settings overlay (the
    # traffic graph presentation is not configurable, and the WebDAV keys are
    # legacy device-local rows kept out of the settings surface).
    "traffic_graph_hidden",  # the B-box dashboard's sparklines are not configurable
    "traffic_graph_hidden_dirs",
    "traffic_graph_range",
    "traffic_graph_smooth",
    "traffic_graph_markers",
    "webdavServer",          # legacy device-local row; the live account is one Dart document value
    "webdavUsername",
    "webdavPassword",
    "webdavPath",
}

# Keys no settings page on either side ever edits: they travel through .thrbackup restores and
# desktop sync, and the code reads them where it needs them.
RESTORE_ONLY = {
    "appTLSVersion",         # Nets.kt restricts the app's own TLS; no page surfaces it
    "notificationActions",   # ServiceNotification picks its buttons from it
    "notificationTitlePrefix",  # legacy; folded into the title template on read, never edited now
    "show_config_security",  # ProfileRowHolder reads it for its display flags
    "allowBetaUpdate",       # UpdateChecker reads the preview channel; no settings control
    "updateCheckAuto",       # the host's automatic check gate; no settings control
    "use_dns_object",        # retired: the document migration drops this row
    "dns_object",            # retired raw DNS object, kept only for old backup rows
}

# Keys that deliberately have no settings control on Android. They stay valid bridge keys, so
# restores and old installs keep working.
ANDROID_OMITTED = {
    # The log screen's recording-level control owns logLevel, and this is a host
    # default now: the Core page's Logging group was removed on purpose.
    "logBufSize",
    # The WARP registration UI (WarpPage) died with the registration chain (PR #179):
    # these stay valid bridge keys so restores round-trip and the config generator
    # can still build the WARP outbound from an old install's values.
    "enableWarp",
    "warpEndpoint",
    "warpIfcAddrs",
    "warpMode",
    "warpPrivateKey",
    "warpPublicKey",
    "warpReserved",
    # 9497571d intentionally removed the advanced-settings UI rows below. They
    # remain valid bridge/backup keys, so restores and old installs round-trip.
    # DNS/cache tuning:
    "coreBoxUnderlyingDns",
    # DNS document/routing switches: the DNS page edits the profile's DNS document;
    # the diagnostics bundle still exports these bridge keys.
    "directDnsDisableIpv6",
    "enableDnsRouting",
    "fakeipDisableIpv6",
    "remoteDnsDisableIpv6",
    "dnsCacheCapacity",
    "dnsDisableCache",
    "dnsDisableExpire",
    "dnsOptimistic",
    "dnsOptimisticTimeout",
    "dnsPersistCache",
    "dnsQueryTimeout",
    "dnsReverseMapping",
    # Mux / H2 / QUIC tuning:
    "h2ConnectionReceiveWindow",
    "h2IdleTimeout",
    "h2KeepAlivePeriod",
    "h2MaxConcurrentStreams",
    "h2StreamReceiveWindow",
    "muxBrutal",
    "muxBrutalDownMbps",
    "muxBrutalUpMbps",
    "quicDisablePathMtuDiscovery",
    "quicInitialPacketSize",
    # NTP:
    "ntpInterval",
    "ntpOutbound",
    "ntpServerPort",
    # Diagnostics / speed test:
    "directTestUrl",
    "simpleDlUrl",
    "speedTestTimeoutMs",
    "testConcurrent",
    # Subscription compatibility:
    "subCustomHwidParams",
    "subHttpVersion",
    "subTlsVersion",
    # TUN address override; changing them still requires a tunnel restart.
    "vpnTunIpv4Cidr",
    "vpnTunIpv6Cidr",
    # Host-only notification and status settings: ServiceNotification reads the
    # notification templates and speed toggles; settings_defaults.go reads
    # tlsTricksDefaultOn for the config generator. No Flutter settings control
    # edits them, but restores and old installs still round-trip.
    "notificationContentTemplate",
    "notificationTitleTemplate",
    "showProxySpeed",
    "showTrafficTotal",
    "tlsTricksDefaultOn",
}

# Every book the three-way diff consults before it names a store key as a gap.
NON_ACTIONABLE = NON_SETTING | SHELL_OWNED | RESTORE_ONLY


def camel_to_snake(name: str) -> str:
    return re.sub(r"(?<!^)(?=[A-Z])", "_", name).lower()


def go_schema_keys(root: Path = REPO_ROOT) -> set[str]:
    """Bridge keys from the generated settings_schema.go."""
    go_file = root / "buildScript/core-patch/core/mobile/settings_schema.go"
    if not go_file.exists():
        return set()
    return set(re.findall(r'bridgeKey: "([A-Za-z0-9_]+)"', go_file.read_text(encoding="utf-8")))


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def parse_store_keys(root: Path = REPO_ROOT) -> tuple[set[str], set[str]]:
    registry = set(STORE_CALL.findall(read(root / "app/src/main/java/io/nekohasekai/sagernet/database/SettingsRegistry.kt")))
    key_object = read(root / "app/src/main/java/io/nekohasekai/sagernet/Constants.kt")
    key_block = key_object[key_object.index("object Key {"):]
    # Stop at the object's closing brace; later top-level `const val` lines are other constants.
    end = key_block.index("\n}")
    key_block = key_block[:end]
    constants = set(KEY_CONST.findall(key_block))
    return registry, constants


def parse_schema(root: Path = REPO_ROOT) -> tuple[set[str], dict[str, set[str]]]:
    text = read(root / "app/src/main/java/io/flrone/bridge/SettingsSchema.kt")
    keys = {a or b or c for a, b, c in BRIDGE_KEY.findall(text)}
    keys.discard("")
    alias_block = text[text.index("RESET_ROW_ALIASES"):]
    alias_block = alias_block[: alias_block.index(")")]
    aliases: dict[str, set[str]] = {}
    for key, row in ALIAS_ROW.findall(alias_block):
        aliases.setdefault(key, set()).add(row)
    return keys, aliases


def parse_ui(root: Path = REPO_ROOT) -> tuple[set[str], set[str]]:
    # Consumption is spread over the pages: the Setting* primitives edit by key, and the
    # custom sheets (access, settings) call setSetting / read settings by key directly.
    controls: set[str] = set()
    restored: set[str] = set()
    for path in (root / "flutter/lib").rglob("*.dart"):
        text = path.read_text(encoding="utf-8")
        controls |= set(UI_KEY.findall(text))
        controls |= set(UI_CHOICE.findall(text))
        controls |= set(UI_NATIVE.findall(text))
        controls |= set(UI_SET.findall(text))
        controls |= set(UI_READ.findall(text))
        for block in RESTORE_KEYS.findall(text):
            restored |= set(RESTORE_KEY_ITEM.findall(block))
    return controls, restored


GAP_HINTS = {
    "schema bridge keys with no Setting* control": (
        "restore a Setting* row or add to ANDROID_OMITTED with a reason"),
    "ANDROID_OMITTED keys no longer in schema": (
        "remove the stale ANDROID_OMITTED entry or restore the bridge key"),
}


def run_audit(root: Path = REPO_ROOT,
              android_omitted: set[str] = ANDROID_OMITTED) -> dict[str, list[str]]:
    registry, constants = parse_store_keys(root)
    bridge, aliases = parse_schema(root)
    ui_controls, ui_restored = parse_ui(root)

    # Every store row a schema entry covers, however the row is named.
    covered_rows: set[str] = set()
    for key in bridge:
        covered_rows.add(key)
        covered_rows.add(camel_to_snake(key))
        covered_rows |= aliases.get(key, set())

    registry_missing = sorted(key for key in registry if key not in covered_rows and key not in NON_ACTIONABLE)
    constants_missing = sorted(key for key in constants if key not in covered_rows and key not in NON_ACTIONABLE)
    bridge_missing_ui = sorted(
        key for key in bridge
        if key not in ui_controls and key not in NON_ACTIONABLE and key not in android_omitted)
    ui_missing_bridge = sorted(
        key for key in ui_controls if key not in bridge and key not in NON_SETTING and key not in OVERLAY_SETTING)
    restored_missing_control = sorted(key for key in ui_restored if key not in ui_controls)

    # Go schema column: the generated settings_schema.go must cover the same bridge keys.
    go_keys = go_schema_keys(root)
    go_missing = sorted(key for key in bridge if key not in go_keys)
    go_extra = sorted(key for key in go_keys if key not in bridge)

    # ANDROID_OMITTED is an explicit decision, not a permanent blind spot: once a
    # bridge key disappears from the schema, its exemption must go with it.
    omitted_stale = sorted(key for key in android_omitted if key not in bridge)

    return {
        "registry store keys with no schema entry": registry_missing,
        "Key constants with no schema entry": constants_missing,
        "schema bridge keys with no Setting* control": bridge_missing_ui,
        "Setting* keys with no schema entry": ui_missing_bridge,
        "restoreDefaults keys with no control on the page": restored_missing_control,
        "schema keys missing from Go settings_schema.go": go_missing,
        "Go settings_schema.go keys not in Kotlin schema": go_extra,
        "ANDROID_OMITTED keys no longer in schema": omitted_stale,
    }


def _write_fixture(root: Path, *, bridge: tuple[str, ...], ui: tuple[str, ...],
                   go: tuple[str, ...]) -> None:
    registry = root / "app/src/main/java/io/nekohasekai/sagernet/database/SettingsRegistry.kt"
    constants = root / "app/src/main/java/io/nekohasekai/sagernet/Constants.kt"
    schema = root / "app/src/main/java/io/flrone/bridge/SettingsSchema.kt"
    dart = root / "flutter/lib/fake_settings.dart"
    go_file = root / "buildScript/core-patch/core/mobile/settings_schema.go"
    for path in (registry, constants, schema, dart, go_file):
        path.parent.mkdir(parents=True, exist_ok=True)

    registry.write_text("object SettingsRegistry { }\n", encoding="utf-8")
    constants.write_text("object Key {\n}\n", encoding="utf-8")
    bridge_lines = "\n".join(f'  boolEntry("{key}")' for key in bridge)
    schema.write_text(
        "object SettingsSchema {\n"
        "  val UI_ONLY_KEYS: Set<String> = setOf(\n  )\n"
        "  val RESET_ROW_ALIASES = mapOf(\n  )\n"
        f"{bridge_lines}\n"
        "}\n",
        encoding="utf-8",
    )
    dart.write_text(
        "\n".join(f"SettingToggle('Title', '{key}')" for key in ui) + "\n",
        encoding="utf-8",
    )
    go_lines = "\n".join(f'  {{ bridgeKey: "{key}" }},' for key in go)
    go_file.write_text("var settingsSchema = []entry{\n" + go_lines + "\n}\n", encoding="utf-8")


def _self_test() -> int:
    """Fixture checks for whitelist, stale entries and UI/schema gaps."""
    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix="flrone-settings-audit-") as tmp:
        root = Path(tmp)

        # (a) schema key with no UI and no whitelist must fail.
        _write_fixture(root, bridge=("fakeNewKey",), ui=(), go=("fakeNewKey",))
        gaps = run_audit(root, android_omitted=set())
        if "fakeNewKey" not in gaps["schema bridge keys with no Setting* control"]:
            failures.append("unwhitelisted schema key without UI was not reported")

        # (b) adding it to ANDROID_OMITTED makes the same tree pass.
        _write_fixture(root, bridge=("fakeNewKey",), ui=(), go=("fakeNewKey",))
        gaps = run_audit(root, android_omitted={"fakeNewKey"})
        if any(gaps.values()):
            failures.append(f"whitelisted schema key still produced gaps: {gaps}")

        # (c) a UI-only key with no schema entry must still fail.
        _write_fixture(root, bridge=(), ui=("fakeUiOnly",), go=())
        gaps = run_audit(root, android_omitted=set())
        if "fakeUiOnly" not in gaps["Setting* keys with no schema entry"]:
            failures.append("UI key without schema entry was not reported")

        # (d) a whitelist entry whose schema key vanished must fail.
        _write_fixture(root, bridge=(), ui=(), go=())
        gaps = run_audit(root, android_omitted={"fakeStaleKey"})
        if "fakeStaleKey" not in gaps["ANDROID_OMITTED keys no longer in schema"]:
            failures.append("stale ANDROID_OMITTED entry was not reported")

    if failures:
        for failure in failures:
            print(f"FAIL: settings_audit self-test: {failure}", file=sys.stderr)
        return 1
    print("settings_audit self-test: whitelist, stale check, UI/schema gaps enforced")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--summary", action="store_true", help="counts only")
    parser.add_argument("--self-test", action="store_true",
                        help="run in-memory fixture checks and exit")
    args = parser.parse_args()

    if args.self_test:
        return _self_test()

    gaps = run_audit(REPO_ROOT)
    if args.summary:
        for title, items in gaps.items():
            print(f"{len(items):4d}  {title}")
    else:
        for title, items in gaps.items():
            print(f"## {title} ({len(items)})")
            for item in items:
                print(f"  - {item}")
            if items and title in GAP_HINTS:
                print(f"  hint: {GAP_HINTS[title]}")
            print()
    return 1 if any(gaps.values()) else 0


if __name__ == "__main__":
    sys.exit(main())
