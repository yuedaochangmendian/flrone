#!/usr/bin/env python3
"""Validate the generated srslist.h catalog and the bundled route profiles.

The catalog is bett-rules only and the bundled route profiles are tag-only:
every ``rule_set`` entry must resolve through ``srslist.h``. This check runs
after gen_srslist.py in CI and in local-inputs.sh, so a catalog swap cannot ship
a profile that only breaks on a device.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

ENTRY = re.compile(r'\{\s*"([^"]+)"\s*,\s*"([^"]+)"\s*\}')
BETT_PREFIX = "https://raw.githubusercontent.com/appshubcc/bett-rules/"

# Exact count for the pinned BETT_RULES_REF. Bump it together with the pin: a
# partial tree that still parses must not silently drop rule sets. bett only.
EXPECTED_BETT_ENTRIES = 2290
EXPECTED_CATALOG_ENTRIES = 2290


def _expected_url(ref: str, name: str) -> str:
    if name.startswith("geosite-"):
        group, stem = "geosite", name[len("geosite-"):]
    elif name.startswith("geoip-"):
        group, stem = "geoip", name[len("geoip-"):]
    else:
        raise SystemExit(f"error: catalog name {name!r} is not a geosite/geoip key")
    return f"{BETT_PREFIX}{ref}/geo/{group}/{stem}.srs"


def load_catalog(path: Path, ref: str | None = None) -> dict[str, str]:
    text = path.read_text(encoding="utf-8")
    entries: dict[str, str] = {}
    for name, url in ENTRY.findall(text):
        if name in entries:
            raise SystemExit(f"error: duplicate catalog name {name!r}")
        entries[name] = url
    if len(entries) != EXPECTED_CATALOG_ENTRIES:
        raise SystemExit(
            f"error: {path} has {len(entries)} entries; expected "
            f"{EXPECTED_CATALOG_ENTRIES} for the pinned catalog"
        )
    for name, url in entries.items():
        if not url.startswith(BETT_PREFIX):
            raise SystemExit(f"error: catalog entry {name!r} is not from bett-rules: {url}")
        if ref is not None:
            expected = _expected_url(ref, name)
            if url != expected:
                raise SystemExit(
                    f"error: catalog entry {name!r} does not match the pinned commit:\n"
                    f"  got      {url}\n  expected {expected}"
                )
    return entries


def collect_tags(value: object, tags: set[str]) -> None:
    if isinstance(value, dict):
        for key, item in value.items():
            if key == "rule_set":
                if isinstance(item, str):
                    tags.add(item)
                elif isinstance(item, dict) and isinstance(item.get("tag"), str):
                    tags.add(item["tag"])
                elif isinstance(item, list):
                    for entry in item:
                        if isinstance(entry, str):
                            tags.add(entry)
                        elif isinstance(entry, dict) and isinstance(entry.get("tag"), str):
                            tags.add(entry["tag"])
            else:
                collect_tags(item, tags)
    elif isinstance(value, list):
        for item in value:
            collect_tags(item, tags)


def profile_tags(profile_dir: Path) -> dict[str, set[str]]:
    tags: dict[str, set[str]] = {}
    for path in sorted(profile_dir.glob("*.json")):
        try:
            document = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            raise SystemExit(f"error: cannot read {path}: {error}") from error
        found: set[str] = set()
        collect_tags(document, found)
        tags[path.name] = found
    if not tags:
        raise SystemExit(f"error: no profile JSON files under {profile_dir}")
    return tags


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--assets",
        type=Path,
        default=Path("app/src/main/assets/routeprofiles"),
        help="directory containing srslist.h and profile/",
    )
    parser.add_argument(
        "--ref",
        help="pinned bett-rules commit; when set, every URL must match it exactly",
    )
    args = parser.parse_args(argv)

    if args.ref is not None and not re.fullmatch(r"[0-9a-f]{40}", args.ref):
        raise SystemExit("error: --ref must be a full 40-character commit SHA")
    catalog = load_catalog(args.assets / "srslist.h", args.ref)
    bett = sum(1 for url in catalog.values() if url.startswith(BETT_PREFIX))
    if bett != EXPECTED_BETT_ENTRIES:
        raise SystemExit(
            f"error: {bett} catalog entries point at bett-rules; expected {EXPECTED_BETT_ENTRIES}"
        )

    unresolved: list[str] = []
    total = 0
    for profile, tags in profile_tags(args.assets / "profile").items():
        for tag in sorted(tags):
            total += 1
            if tag not in catalog:
                unresolved.append(f"{profile}: {tag}")
    if unresolved:
        raise SystemExit("error: rule-set tags missing from srslist.h:\n  " + "\n  ".join(unresolved))

    print(
        f"routeprofiles ok: catalog={len(catalog)} bett={bett} "
        f"profiles={len(list((args.assets / 'profile').glob('*.json')))} tags={total}"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
