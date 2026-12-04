#!/usr/bin/env python3
"""Read-only naming audit for the Profile -> Configuration migration.

Reports four things the rename left behind:

1. UpperCamel ``Profile*`` / ``Configuration*`` identifiers by scope, with the
   remaining ``Profile*`` symbols classified as boundary names, pending Kotlin
   domain names, or stale Dart code.
2. Legacy Kotlin packages (``io.nekohasekai.sagernet``, ``moe.matsuri.nb4a``),
   which are deliberately kept for Manifest/service/native-callback compatibility.
3. ``selectedProfileId`` occurrences. The name is a boundary key with two
   meanings: dashboard wire = configuration id, profile_selection document =
   selected member id. It must not be renamed mechanically.
4. Page-file suffix anomalies under ``flutter/lib/pages``: a file declaring a
   ``*Page`` widget without the ``_page.dart`` suffix, or a ``_page.dart`` file
   declaring no page widget.

Comments and string literals are masked before symbol counting, so UI text,
l10n source strings and docs do not pollute the identifier counts. The tool
never writes to the repository. Exit status is 0 unless ``--strict`` is given
and a stale Dart symbol or an unexpected page suffix is found.

Usage:
    python3 tools/diagnostics/naming_audit.py
    python3 tools/diagnostics/naming_audit.py --strict
    python3 tools/diagnostics/naming_audit.py --json
    python3 tools/diagnostics/naming_audit.py --self-test
"""

from __future__ import annotations

import argparse
import bisect
import json
import re
import sys
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

SKIP_DIRS = {
    ".git", ".dart_tool", ".gradle", ".kotlin", "__pycache__",
    ".local-build-stamps", "build", "dist", "downloads", "remediation",
}

SCOPES = {
    "dart/lib": (ROOT / "flutter" / "lib", ".dart"),
    "dart/test": (ROOT / "flutter" / "test", ".dart"),
    "kotlin/app": (ROOT / "app" / "src", ".kt"),
    "kotlin/model": (ROOT / "model" / "src", ".kt"),
    "kotlin/core": (ROOT / "core" / "src", ".kt"),
    "kotlin/buildSrc": (ROOT / "buildSrc", ".kt"),
    "go/overlay": (ROOT / "buildScript" / "core-patch", ".go"),
}

LEGACY_PACKAGES = ("io.nekohasekai.sagernet", "moe.matsuri.nb4a")

# Document-format / bridge / route / ownership names that legitimately contain
# "Profile". New app-level code should use Configuration instead.
BOUNDARY_EXACT = {
    "ProfilesDocument", "AppliedProfilesDocument", "ProfileSelectionDocument",
    "Profiles", "Profile",
}
BOUNDARY_PREFIXES = (
    "ProfilesDocument", "AppliedProfilesDocument", "ProfileSelectionDocument",
    "RouteProfile", "DartProfile", "FlroneProfile", "TurnProfil",
)

# Multi-page libraries intentionally left alone: splitting them changes app
# structure, not just a file suffix (see fix/NAMING/PLAN.md, batch b5).
DEFERRED_AGGREGATES = {
    "appearance.dart", "configurations.dart", "network_shared.dart",
    "settings.dart", "settings_pages.dart",
}

TOKEN = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
PAGE_CLASS = re.compile(r"\bclass\s+([A-Za-z_][A-Za-z0-9_]*Page)\b")
SELECTED_PROFILE_ID = "selectedProfileId"


def source_files():
    """Yield (scope, path) for source files, skipping generated/build trees."""
    for scope, (base, suffix) in SCOPES.items():
        if not base.is_dir():
            continue
        for path in sorted(base.rglob("*" + suffix)):
            if any(part in SKIP_DIRS for part in path.relative_to(ROOT).parts):
                continue
            yield scope, path


def code_mask(text: str, suffix: str) -> list[bool]:
    """Per-character mask: True in code, False inside a comment or string.

    A small scanner rather than a regex: Dart/Kotlin have nested block
    comments, raw strings and triple-quoted strings, and counting the words in
    an l10n label as identifiers would be wrong.
    """
    out = [True] * len(text)
    i = 0
    n = len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if ch == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out[i] = False
                i += 1
        elif ch == "/" and nxt == "*":
            depth = 1
            out[i] = out[i + 1] = False
            i += 2
            while i < n and depth:
                if text[i] == "/" and i + 1 < n and text[i + 1] == "*":
                    out[i] = out[i + 1] = False
                    i += 2
                    depth += 1
                elif text[i] == "*" and i + 1 < n and text[i + 1] == "/":
                    out[i] = out[i + 1] = False
                    i += 2
                    depth -= 1
                else:
                    if text[i] != "\n":
                        out[i] = False
                    i += 1
        elif ch in "\"'":
            # Triple quotes (Dart/Kotlin raw/multiline strings).
            triple = text[i:i + 3] in ('"""', "'''")
            quote = text[i:i + 3] if triple else ch
            raw = i > 0 and text[i - 1] in "rR" and (
                i == 1 or not (text[i - 2].isalnum() or text[i - 2] == "_")
            )
            width = len(quote)
            for k in range(width):
                out[i + k] = False
            i += width
            while i < n:
                if not raw and text[i] == "\\":
                    out[i] = False
                    if i + 1 < n and text[i + 1] != "\n":
                        out[i + 1] = False
                    i += 2
                    continue
                if text[i:i + width] == quote:
                    for k in range(width):
                        out[i + k] = False
                    i += width
                    break
                if text[i] != "\n":
                    out[i] = False
                i += 1
        else:
            i += 1
    return out


def line_starts(text: str) -> list[int]:
    """Byte offsets of each line start, for O(log n) line-number lookup."""
    return [0] + [i + 1 for i, ch in enumerate(text) if ch == "\n"]


def line_of(starts: list[int], index: int) -> int:
    return bisect.bisect_right(starts, index)


def rel(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def is_boundary(symbol: str) -> bool:
    return symbol in BOUNDARY_EXACT or symbol.startswith(BOUNDARY_PREFIXES)


def audit_symbols(files):
    profile: dict[str, Counter] = {}
    configuration: dict[str, Counter] = {}
    locations: dict[str, str] = {}
    stale_dart: list[dict] = []
    for scope, path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        mask = code_mask(text, path.suffix)
        starts = line_starts(text)
        profile.setdefault(scope, Counter())
        configuration.setdefault(scope, Counter())
        for match in TOKEN.finditer(text):
            if not mask[match.start()]:
                continue
            word = match.group()
            if "Profile" in word and word[0].isupper():
                profile[scope][word] += 1
                locations.setdefault(word, f"{rel(path)}:{line_of(starts, match.start())}")
                if scope.startswith("dart/") and not is_boundary(word):
                    stale_dart.append({
                        "symbol": word, "file": rel(path),
                        "line": line_of(starts, match.start()),
                    })
            elif word.startswith("Configuration") and (
                len(word) == len("Configuration") or word[len("Configuration")].isupper()
            ):
                configuration[scope][word] += 1
                locations.setdefault(word, f"{rel(path)}:{line_of(starts, match.start())}")
    return {
        "profile_by_scope": {s: dict(c) for s, c in profile.items() if c},
        "configuration_by_scope": {s: dict(c) for s, c in configuration.items() if c},
        "profile_total": sum(sum(c.values()) for c in profile.values()),
        "configuration_total": sum(sum(c.values()) for c in configuration.values()),
        "locations": locations,
        "stale_dart": stale_dart,
    }


def audit_legacy_packages(files):
    counts = Counter()
    by_file = Counter()
    for _scope, path in files:
        if path.suffix != ".kt":
            continue
        text = path.read_text(encoding="utf-8", errors="replace")
        for package in LEGACY_PACKAGES:
            n = text.count(package)
            if n:
                counts[package] += n
                by_file[package] += 1
    return {"counts": dict(counts), "files": dict(by_file)}


def audit_selected_profile_id(files):
    total = 0
    in_code = 0
    by_file: Counter = Counter()
    for _scope, path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        for match in re.finditer(SELECTED_PROFILE_ID, text):
            total += 1
            by_file[rel(path)] += 1
    # Recount code occurrences with the same mask used for identifiers.
    for _scope, path in files:
        text = path.read_text(encoding="utf-8", errors="replace")
        mask = code_mask(text, path.suffix)
        for match in re.finditer(SELECTED_PROFILE_ID, text):
            if mask[match.start()]:
                in_code += 1
    return {
        "total": total,
        "in_code": in_code,
        "in_text_or_comment": total - in_code,
        "by_file": dict(by_file.most_common()),
    }


def audit_page_suffix():
    base = ROOT / "flutter" / "lib" / "pages"
    anomalies = []
    conforming = 0
    for path in sorted(base.rglob("*.dart")):
        text = path.read_text(encoding="utf-8", errors="replace")
        mask = code_mask(text, ".dart")
        classes = [
            m.group(1) for m in PAGE_CLASS.finditer(text) if mask[m.start()]
        ]
        has_suffix = path.name.endswith("_page.dart")
        if has_suffix and classes:
            conforming += 1
        elif not has_suffix and classes:
            anomalies.append({
                "file": rel(path), "pages": classes,
                "kind": "known aggregate (deferred)" if path.name in DEFERRED_AGGREGATES else "unexpected",
            })
        elif has_suffix and not classes:
            anomalies.append({
                "file": rel(path), "pages": [], "kind": "unexpected",
            })
    return {
        "conforming": conforming,
        "anomalies": anomalies,
        "unexpected": [a for a in anomalies if a["kind"] == "unexpected"],
    }


def audit():
    files = list(source_files())
    return {
        "root": str(ROOT),
        "files_scanned": len(files),
        "symbols": audit_symbols(files),
        "legacy_packages": audit_legacy_packages(files),
        "selected_profile_id": audit_selected_profile_id(files),
        "page_suffix": audit_page_suffix(),
    }


def _counter_lines(counter: Counter, limit: int) -> list[str]:
    lines = []
    for word, count in counter.most_common(limit):
        lines.append(f"    {word}: {count}")
    return lines


def format_report(data: dict, limit: int = 15) -> str:
    s = data["symbols"]
    out = [
        "Naming audit (read-only)",
        f"root: {data['root']}",
        f"source files scanned: {data['files_scanned']}",
        "",
        "1) UpperCamel vocabulary: Profile* vs Configuration* (code only)",
        f"   Profile*      : {s['profile_total']} occurrences",
        f"   Configuration*: {s['configuration_total']} occurrences",
    ]
    for scope in SCOPES:
        pc = Counter(s["profile_by_scope"].get(scope, {}))
        cc = Counter(s["configuration_by_scope"].get(scope, {}))
        if pc or cc:
            out.append(f"   {scope:<16} Profile={sum(pc.values()):4}  Configuration={sum(cc.values()):4}")
    out.append("   Top Profile* symbols:")
    all_profile = Counter()
    for c in s["profile_by_scope"].values():
        all_profile.update(c)
    out += _counter_lines(all_profile, limit)
    out.append(f"   Boundary/allowed share: "
               f"{sum(n for w, n in all_profile.items() if is_boundary(w))}/{sum(all_profile.values())}")
    kotlin_legacy = Counter()
    for scope, counter in s["profile_by_scope"].items():
        if scope.startswith("kotlin/"):
            kotlin_legacy.update({w: n for w, n in counter.items() if not is_boundary(w)})
    if kotlin_legacy:
        out.append("   Kotlin domain names still pending migration:")
        out += _counter_lines(kotlin_legacy, 8)
    if s["stale_dart"]:
        out.append(f"   Stale UpperCamel Profile* in Dart code: {len(s['stale_dart'])}")
        for item in s["stale_dart"][:limit]:
            out.append(f"     {item['file']}:{item['line']} {item['symbol']}")
    else:
        out.append("   Stale UpperCamel Profile* in Dart code: 0")

    lp = data["legacy_packages"]
    out += [
        "", "2) Legacy Kotlin packages (kept for compatibility)",
        f"   {LEGACY_PACKAGES[0]}: {lp['counts'].get(LEGACY_PACKAGES[0], 0)} refs in "
        f"{lp['files'].get(LEGACY_PACKAGES[0], 0)} files",
        f"   {LEGACY_PACKAGES[1]}: {lp['counts'].get(LEGACY_PACKAGES[1], 0)} refs in "
        f"{lp['files'].get(LEGACY_PACKAGES[1], 0)} files",
    ]

    sp = data["selected_profile_id"]
    out += [
        "", "3) selectedProfileId (boundary key, two different meanings)",
        f"   total={sp['total']}  code={sp['in_code']}  string/comment={sp['in_text_or_comment']}",
        "   dashboard wire = configuration id; profile_selection document = member id.",
    ]
    for name, count in list(sp["by_file"].items())[:limit]:
        out.append(f"     {name}: {count}")
    if len(sp["by_file"]) > limit:
        out.append(f"     ... {len(sp['by_file']) - limit} more files")

    ps = data["page_suffix"]
    out += [
        "", "4) Page file suffix (_page.dart)",
        f"   conforming files: {ps['conforming']}",
        f"   anomalies: {len(ps['anomalies'])} "
        f"(unexpected: {len(ps['unexpected'])})",
    ]
    for item in ps["anomalies"]:
        pages = ", ".join(item["pages"]) or "no *Page class"
        out.append(f"     [{item['kind']}] {item['file']}: {pages}")
    return "\n".join(out)


def self_test() -> bool:
    sample = (
        "// ProfileComment and 'ProfileInString'\n"
        "class ProfilePanel { final ProfilesDocument doc; }\n"
        "final key = 'selectedProfileId';\n"
        "final id = selectedProfileId;\n"
        "/* RouteProfile */ class ConfigurationCard {}\n"
    )
    mask = code_mask(sample, ".dart")
    checks = [
        ("ProfileComment" not in "".join(c for c, ok in zip(sample, mask) if ok)),
        ("ProfileInString" not in "".join(c for c, ok in zip(sample, mask) if ok)),
        ("class ProfilePanel" in "".join(c for c, ok in zip(sample, mask) if ok)),
        ("ProfilesDocument" in "".join(c for c, ok in zip(sample, mask) if ok)),
        ("RouteProfile" not in "".join(c for c, ok in zip(sample, mask) if ok)),
        ("ConfigurationCard" in "".join(c for c, ok in zip(sample, mask) if ok)),
        (is_boundary("ProfilesDocument") and is_boundary("RouteProfileEditor")),
        (not is_boundary("ProfilePanel")),
    ]
    return all(checks)


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--strict", action="store_true",
                        help="exit 1 on stale Dart Profile* symbols or unexpected page suffixes")
    parser.add_argument("--json", action="store_true", help="emit the report as JSON")
    parser.add_argument("--limit", type=int, default=15, help="rows per top-N list")
    parser.add_argument("--self-test", action="store_true", help="verify the masking rules")
    args = parser.parse_args()

    if args.self_test:
        ok = self_test()
        print("naming_audit self-test: " + ("ok" if ok else "FAILED"))
        return 0 if ok else 1

    for base, _suffix in SCOPES.values():
        if not base.exists():
            print(f"naming_audit: missing source root {base}", file=sys.stderr)
            return 2

    data = audit()
    if args.json:
        print(json.dumps(data, indent=2, ensure_ascii=False))
    else:
        print(format_report(data, args.limit))

    stale = len(data["symbols"]["stale_dart"])
    bad_pages = len(data["page_suffix"]["unexpected"])
    if args.strict and (stale or bad_pages):
        print(f"naming_audit: {stale} stale Dart symbol(s), "
              f"{bad_pages} unexpected page suffix(es)", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
