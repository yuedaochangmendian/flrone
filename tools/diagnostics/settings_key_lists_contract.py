#!/usr/bin/env python3
"""Cross-language settings key-list contract (D-06).

Three device-local and Android-only key lists used to be gated by
`room_snapshot_audit.py`. That audit was retired with Room (ADR 0006 C2c2b,
see `legacy_reader_audit.py`) and nothing replaced it, so the lists quietly
drifted: the registry — the documented authority — was missing the legacy
`runningRoute` row both of its mirrors still filtered. A key that only one side
knows about is a backup that exports a device-local value, or a restore that
overwrites one.

This audit is the live gate. It compares three files:

  * `SettingsRegistry.kt` — `ANDROID_KEYS` / `DEVICE_LOCAL_KEYS`, the authority
    (wire names, written as `Key.*` constants or the legacy literal).
  * `FlroneRoomSnapshot.kt` — `ANDROID_ONLY_SETTINGS` / `DEVICE_LOCAL_SETTINGS`,
    the `settings.restore` merge filters.
  * `backup_write.dart` — `backupAndroidKeys` / `backupDeviceLocalKeys`, the
    backup export and restore filters.

Contract:

  * the Android-only trio is equal;
  * the device-local trio is equal, except that Dart also filters the
    preference-document keys below that are not settings rows at all (Dart is
    the only writer of those, so the Kotlin registry cannot own them);
  * no list repeats a key, and every key is a plain identifier.

Usage:
    python tools/diagnostics/settings_key_lists_contract.py [--self-test]
Exit code 0 when the three lists agree, 1 otherwise.
"""

from __future__ import annotations

import argparse
import re
import shutil
import sys
import tempfile
from pathlib import Path
from typing import Callable, NamedTuple

ROOT = Path(__file__).resolve().parents[2]

REGISTRY = Path("app/src/main/java/io/nekohasekai/sagernet/database/SettingsRegistry.kt")
CONSTANTS = Path("app/src/main/java/io/nekohasekai/sagernet/Constants.kt")
SNAPSHOT = Path("app/src/main/java/io/flrone/bridge/FlroneRoomSnapshot.kt")
DART = Path("flutter/lib/services/backup_write.dart")
FILES = (REGISTRY, CONSTANTS, SNAPSHOT, DART)

# Keys the Dart filter must additionally drop because they are preference
# document values, not `settings.json` rows: BootGate's launch marker, the
# Keystore-sealed WebDAV account (S-02) and AppliedConfigStore's runtime record
# of the last applied config (its options embed the whole coreConfig). The Kotlin
# authority only lists settings rows, so these may never appear there.
DART_PREFERENCE_ONLY = {
    "bootGuardRecord": "BootGate's launch marker (UI preferences document)",
    "webdavAccount": "the Keystore-sealed account is one preferences value (S-02)",
    "kernel_applied_fingerprint": "AppliedConfigStore runtime record",
    "kernel_applied_options": "AppliedConfigStore runtime record; embeds the coreConfig",
}

KEY_RE = re.compile(r"^[A-Za-z0-9_]+$")
# `val CORE_BOX_API_PORT = int("core_box_api_port", 9090)`: a Setting's wire key.
SETTING_DEF_RE = re.compile(
    r'(?m)^\s*(?:@JvmField\s+)?val\s+([A-Z0-9_]+)\s*=\s*'
    r'(?:bool|int|long|string|oneOf|stringList)\(\s*"([A-Za-z0-9_]+)"')
# `const val WEBDAV_SERVER = "webdavServer"` inside `object Key`.
KEY_CONST_RE = re.compile(r'(?m)^\s*const val\s+([A-Z0-9_]+)\s*=\s*"([A-Za-z0-9_]+)"')
# `val LEGACY_RUNNING_ROUTE: String = "runningRoute"` on the registry object.
STRING_CONST_RE = re.compile(
    r'(?m)^\s*(?:@JvmField\s+)?val\s+([A-Z0-9_]+)\s*:\s*String\s*=\s*"([A-Za-z0-9_]+)"'
)


class Lists(NamedTuple):
    android_registry: list[str]
    android_snapshot: list[str]
    android_dart: list[str]
    device_registry: list[str]
    device_snapshot: list[str]
    device_dart: list[str]


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def key_wire_names(registry: str, constants: str) -> dict[str, str]:
    """`Key.NAME` -> wire name, from Constants.kt's `object Key`."""
    block = constants[constants.index("object Key {"):]
    block = block[: block.index("\n}")]
    return dict(KEY_CONST_RE.findall(block))


def setting_wire_names(registry: str) -> dict[str, str]:
    """`SOME_SETTING.key` -> wire name, from the registry's own definitions."""
    return dict(SETTING_DEF_RE.findall(registry))


def kotlin_set(src: str, name: str) -> list[str]:
    """The raw entries of `val <name> = setOf(...)`, in source order.

    Entries are `Key.NAME`, `SOME_SETTING.key` or a quoted literal; comments and
    whitespace are ignored, and the setOf argument list must close on its own.
    """
    marker = re.search(
        rf"(?m)^\s*(?:@\w+(?:\([^)]*\))?\s+|(?:private|internal|public|protected)\s+)*"
        rf"val\s+{name}\b[^=]*=\s*setOf\(",
        src,
    )
    if marker is None:
        raise AssertionError(f"{name}: setOf(...) definition not found")
    body = src[marker.end():]
    end = body.index("\n    )")
    body = body[:end]
    entries: list[str] = []
    for raw in body.split(","):
        entry = raw.split("//", 1)[0].strip()
        if entry:
            entries.append(entry)
    return entries


def resolve_kotlin_entries(
    entries: list[str],
    keys: dict[str, str],
    settings: dict[str, str],
    strings: dict[str, str],
    where: str,
) -> list[str]:
    resolved: list[str] = []
    for entry in entries:
        if entry.startswith('"') and entry.endswith('"'):
            resolved.append(entry[1:-1])
        elif entry.startswith("Key."):
            name = entry[len("Key."):]
            if name not in keys:
                raise AssertionError(f"{where}: Key.{name} is not a Constants.kt key")
            resolved.append(keys[name])
        elif entry.endswith(".key"):
            name = entry[: -len(".key")]
            if name not in settings:
                raise AssertionError(f"{where}: {name} is not a registry Setting")
            resolved.append(settings[name])
        elif entry in strings:
            resolved.append(strings[entry])
        else:
            raise AssertionError(f"{where}: unsupported entry {entry!r}")
    return resolved


def dart_set(src: str, name: str) -> list[str]:
    """The literal entries of `const Set<String> <name> = <String>{ ... };`."""
    marker = re.search(rf"const Set<String> {name} = <String>\{{", src)
    if marker is None:
        raise AssertionError(f"{name}: const Set<String> definition not found")
    body = src[marker.end():]
    body = body[: body.index("};")]
    entries: list[str] = []
    for line in body.splitlines():
        for token in re.findall(r"'([^']*)'", line.split("//", 1)[0]):
            entries.append(token)
    return entries


def parse_lists(root: Path) -> Lists:
    registry = read(root / REGISTRY)
    constants = read(root / CONSTANTS)
    snapshot = read(root / SNAPSHOT)
    dart = read(root / DART)
    keys = key_wire_names(registry, constants)
    settings = setting_wire_names(registry)
    strings = dict(STRING_CONST_RE.findall(registry))
    return Lists(
        android_registry=resolve_kotlin_entries(
            kotlin_set(registry, "ANDROID_KEYS"),
            keys,
            settings,
            strings,
            "SettingsRegistry.ANDROID_KEYS",
        ),
        android_snapshot=resolve_kotlin_entries(
            kotlin_set(snapshot, "ANDROID_ONLY_SETTINGS"),
            keys,
            settings,
            strings,
            "FlroneRoomSnapshot.ANDROID_ONLY_SETTINGS",
        ),
        android_dart=dart_set(dart, "backupAndroidKeys"),
        device_registry=resolve_kotlin_entries(
            kotlin_set(registry, "DEVICE_LOCAL_KEYS"),
            keys,
            settings,
            strings,
            "SettingsRegistry.DEVICE_LOCAL_KEYS",
        ),
        device_snapshot=resolve_kotlin_entries(
            kotlin_set(snapshot, "DEVICE_LOCAL_SETTINGS"),
            keys,
            settings,
            strings,
            "FlroneRoomSnapshot.DEVICE_LOCAL_SETTINGS",
        ),
        device_dart=dart_set(dart, "backupDeviceLocalKeys"),
    )


def _shape_problems(name: str, entries: list[str]) -> list[str]:
    problems: list[str] = []
    seen: set[str] = set()
    for entry in entries:
        if not KEY_RE.match(entry):
            problems.append(f"{name}: {entry!r} is not a plain key")
        elif entry in seen:
            problems.append(f"{name}: {entry!r} is listed twice")
        seen.add(entry)
    if not entries:
        problems.append(f"{name}: no keys parsed (did the file change shape?)")
    return problems


def compare(lists: Lists) -> list[str]:
    problems: list[str] = []
    problems += _shape_problems("ANDROID_KEYS", lists.android_registry)
    problems += _shape_problems("backupAndroidKeys", lists.android_dart)
    problems += _shape_problems("DEVICE_LOCAL_KEYS", lists.device_registry)
    problems += _shape_problems("backupDeviceLocalKeys", lists.device_dart)

    android = {
        "SettingsRegistry.ANDROID_KEYS": set(lists.android_registry),
        "FlroneRoomSnapshot.ANDROID_ONLY_SETTINGS": set(lists.android_snapshot),
        "backupAndroidKeys": set(lists.android_dart),
    }
    problems += _trios_must_match("Android-only keys", android)

    device = {
        "SettingsRegistry.DEVICE_LOCAL_KEYS": set(lists.device_registry),
        "FlroneRoomSnapshot.DEVICE_LOCAL_SETTINGS": set(lists.device_snapshot),
    }
    problems += _trios_must_match("device-local keys (Kotlin side)", device)

    allowed = set(DART_PREFERENCE_ONLY)
    for key in sorted(set(lists.device_dart) - set(lists.device_registry) - allowed):
        problems.append(
            f"backupDeviceLocalKeys: {key!r} is not in DEVICE_LOCAL_KEYS and is not one of "
            "the documented preference-document keys"
        )
    for key in sorted(allowed - set(lists.device_dart)):
        problems.append(
            f"backupDeviceLocalKeys: the preference-document key {key!r} is no longer filtered"
        )
    for key in sorted(set(lists.device_registry) - set(lists.device_dart)):
        problems.append(f"backupDeviceLocalKeys: device-local key {key!r} is not filtered")
    return problems


def _trios_must_match(label: str, groups: dict[str, set[str]]) -> list[str]:
    problems: list[str] = []
    names = list(groups)
    authority = names[0]
    for other in names[1:]:
        extra = sorted(groups[other] - groups[authority])
        missing = sorted(groups[authority] - groups[other])
        if extra:
            problems.append(f"{label}: {other} lists {extra} which {authority} does not")
        if missing:
            problems.append(f"{label}: {other} is missing {missing} from {authority}")
    return problems


def check(root: Path) -> list[str]:
    return compare(parse_lists(root))


def _mutated_tree(root: Path, mutate: Callable[[dict[Path, str]], None]) -> Path:
    texts = {rel: read(root / rel) for rel in FILES}
    mutate(texts)
    target = Path(tempfile.mkdtemp(prefix="flrone-keylists-"))
    for rel, text in texts.items():
        path = target / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    return target


def self_test(root: Path = ROOT) -> int:
    """Prove the gate fails for every way the lists can drift."""
    baseline = check(root)
    if baseline:
        print("self-test: the checked-in lists are already inconsistent")
        for problem in baseline:
            print(f"  - {problem}")
        return 1

    cases: list[tuple[str, Callable[[dict[Path, str]], None]]] = [
        (
            "the authority renames the legacy row and its mirrors do not follow",
            lambda texts: texts.__setitem__(
                REGISTRY,
                texts[REGISTRY].replace(
                    'val LEGACY_RUNNING_ROUTE: String = "runningRoute"',
                    'val LEGACY_RUNNING_ROUTE: String = "runningRoute2"',
                ),
            ),
        ),
        (
            "the restore merge drops a device-local key",
            lambda texts: texts.__setitem__(
                SNAPSHOT,
                texts[SNAPSHOT].replace(
                    '"startWithoutRuleSets", "runningProfiles", "runningRoute", "core_box_api_port",',
                    '"startWithoutRuleSets", "runningProfiles", "core_box_api_port",',
                ),
            ),
        ),
        (
            "Dart stops filtering a device-local key",
            lambda texts: texts.__setitem__(
                DART, texts[DART].replace("  'deviceName',\n", "", 1)
            ),
        ),
        (
            "Dart grows an undocumented preference key",
            lambda texts: texts.__setitem__(
                DART, texts[DART].replace("  'bootGuardRecord',\n", "  'bootGuardRecord',\n  'brandNewKey',\n", 1)
            ),
        ),
        (
            "Dart stops dropping a documented preference key",
            lambda texts: texts.__setitem__(
                DART, texts[DART].replace("  'webdavAccount',\n", "", 1)
            ),
        ),
        (
            "a list repeats a key",
            lambda texts: texts.__setitem__(
                DART, texts[DART].replace("  'deviceName',\n", "  'deviceName',\n  'deviceName',\n", 1)
            ),
        ),
    ]

    failures: list[str] = []
    for label, mutate in cases:
        tree = _mutated_tree(root, mutate)
        try:
            found = check(tree)
        finally:
            shutil.rmtree(tree, ignore_errors=True)
        if not found:
            failures.append(label)
            print(f"FAIL self-test: {label} was not detected")
        else:
            print(f"ok   self-test: {label} -> {found[0]}")
    return 1 if failures else 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--self-test", action="store_true", help="prove the gate detects drift")
    parser.add_argument("--root", type=Path, default=ROOT, help="repository root to audit")
    args = parser.parse_args(argv)

    if args.self_test:
        code = self_test(args.root)
        if code:
            return code
        print("self-test OK")

    problems = check(args.root)
    if problems:
        for problem in problems:
            print(f"FAIL {problem}")
        return 1
    lists = parse_lists(args.root)
    print(
        "settings key lists OK: "
        f"{len(lists.android_registry)} Android-only, "
        f"{len(lists.device_registry)} device-local "
        f"(+ {len(DART_PREFERENCE_ONLY)} Dart-only preference keys)"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
