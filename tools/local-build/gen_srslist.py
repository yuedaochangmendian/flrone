#!/usr/bin/env python3
"""Generate the routeprofiles ``srslist.h`` catalog from appshubcc/bett-rules.

Flrone does not bundle the rule-set binaries: ``srslist.h`` is the name -> URL
map that the rule editor, the Dart picker and the Go config builder resolve
``rule_set`` tags through. bett-rules publishes the ``.srs`` files but not a
routeprofiles-style catalog, so this script walks the pinned ``sing`` commit's
``geo/geosite`` and ``geo/geoip`` trees and emits the same header shape.

The tree is read with a blob-less partial ``git`` clone of the pinned commit
(no GitHub API and no token, so shared CI/F-Droid egress addresses cannot hit a
rate limit). The clone downloads commit/tree objects only; the 93k-file ASN
directory contributes no blobs.

Tags that bett-rules does not publish (the Iran/Russia extras and a few
service-specific sets) are read from the checked-in compatibility file and keep
their original source, so existing profiles and user-authored rules keep
resolving instead of failing with "Unknown rule-set". Compat URLs must pin a
full 40-hex commit: a branch there would make the catalog non-deterministic.

The output is deterministic: the commit SHA is part of every URL, entries are
sorted by key, and no timestamp is written. ``--ref`` must be a full 40-hex
commit (never a branch name); pin it in
``.github/actions/routeprofiles/action.yml``.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = "appshubcc/bett-rules"
REPO_URL = f"https://github.com/{REPO}.git"
RAW = "https://raw.githubusercontent.com"
SHA_RE = re.compile(r"^[0-9a-f]{40}$")
NAME_RE = re.compile(r"^[A-Za-z0-9._@!+~-]+$")
COMPAT_URL_RE = re.compile(r"^https://raw\.githubusercontent\.com/[^/]+/[^/]+/[0-9a-f]{40}/.+$")
GIT_TIMEOUT = 180


class CatalogError(RuntimeError):
    pass


def pinned_commit(ref: str) -> str:
    """Only a full commit SHA is accepted; a branch would move under the build."""
    if not SHA_RE.fullmatch(ref):
        raise CatalogError("--ref must be a full 40-character commit SHA, not a branch or tag")
    return ref


def _git(args: list[str], timeout: int = GIT_TIMEOUT) -> subprocess.CompletedProcess[str]:
    env = os.environ.copy()
    # A missing credential must fail, not block a CI/F-Droid build on a prompt.
    env["GIT_TERMINAL_PROMPT"] = "0"
    try:
        return subprocess.run(
            ["git", *args],
            check=True,
            capture_output=True,
            text=True,
            timeout=timeout,
            env=env,
        )
    except FileNotFoundError as error:
        raise CatalogError("git is required to read the pinned bett-rules tree") from error
    except subprocess.TimeoutExpired as error:
        raise CatalogError(f"git {' '.join(args)} timed out after {timeout}s") from error
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or error.stdout or "").strip()[-500:]
        raise CatalogError(f"git {' '.join(args)} failed: {detail}") from error


def _tree_paths(commit: str) -> list[str]:
    """List the pinned commit's geo/geosite and geo/geoip paths without fetching blobs."""
    with tempfile.TemporaryDirectory(prefix="flrone-bett-") as directory:
        repo = Path(directory) / "repo.git"
        _git(["init", "--bare", "--quiet", str(repo)])
        _git(["-C", str(repo), "remote", "add", "origin", REPO_URL])
        _git([
            "-C", str(repo), "fetch", "--quiet", "--depth", "1", "--filter=blob:none",
            "--no-tags", "origin", commit,
        ])
        result = _git([
            "-C", str(repo), "ls-tree", "-r", "--name-only", "FETCH_HEAD",
            "--", "geo/geosite", "geo/geoip",
        ])
        return result.stdout.splitlines()


def _url(commit: str, group: str, name: str) -> str:
    if not NAME_RE.fullmatch(name):
        raise CatalogError(f"refusing a rule-set file name with URL-hostile characters: {name!r}")
    return f"{RAW}/{REPO}/{commit}/geo/{group}/{name}"


def _parse_tree_paths(paths: list[str], commit: str) -> dict[str, str]:
    entries: dict[str, str] = {}
    for path in paths:
        parts = path.strip().split("/")
        if len(parts) != 3 or parts[0] != "geo":
            continue
        group, filename = parts[1], parts[2]
        if group not in ("geosite", "geoip") or not filename.endswith(".srs"):
            continue
        key = f"{group}-{filename[:-len('.srs')]}"
        if key in entries:
            raise CatalogError(f"duplicate rule-set name {key!r}")
        entries[key] = _url(commit, group, filename)
    if not entries:
        raise CatalogError("the pinned commit has no geo/geosite or geo/geoip .srs files")
    return entries


def bett_entries(commit: str) -> dict[str, str]:
    """Return the bett-rules name -> URL map for the pinned commit."""
    return _parse_tree_paths(_tree_paths(commit), commit)


def load_compat(path: Path) -> dict[str, str]:
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except OSError as error:
        raise CatalogError(f"cannot read the compatibility file {path}: {error}") from error
    except json.JSONDecodeError as error:
        raise CatalogError(f"{path} is not valid JSON: {error}") from error
    entries = data.get("entries")
    if not isinstance(entries, list):
        raise CatalogError(f"{path} must contain an 'entries' array")
    result: dict[str, str] = {}
    for index, entry in enumerate(entries):
        if not isinstance(entry, dict):
            raise CatalogError(f"{path}: entries[{index}] is not an object")
        name = entry.get("name")
        url = entry.get("url")
        if not isinstance(name, str) or not name:
            raise CatalogError(f"{path}: entries[{index}].name is missing")
        if not isinstance(url, str) or not url:
            raise CatalogError(f"{path}: entries[{index}].url is missing")
        if not COMPAT_URL_RE.fullmatch(url):
            raise CatalogError(
                f"{path}: entries[{index}].url must pin a full 40-hex commit: {url}"
            )
        if name in result:
            raise CatalogError(f"{path}: duplicate compatibility entry {name!r}")
        result[name] = url
    return result


def merge_entries(bett: dict[str, str], compat: dict[str, str]) -> dict[str, str]:
    """bett-rules wins; compatibility entries only fill names it does not publish."""
    merged = dict(bett)
    for name, url in compat.items():
        merged.setdefault(name, url)
    return merged


def _literal(value: str) -> str:
    if any(character in value for character in ('"', "\\", "\n", "\r")):
        raise CatalogError(f"refusing a value that cannot be a C++ string literal: {value!r}")
    return f'"{value}"'


def render_catalog(entries: dict[str, str]) -> str:
    """Render the sorted C++ header. Pure, so the unit tests do not need a network."""
    ordered = sorted(entries.items(), key=lambda item: item[0].encode("utf-8"))
    if not ordered:
        raise CatalogError("refusing to write an empty catalog")
    lines = [
        "#pragma once",
        "",
        "#include <array>",
        "#include <string_view>",
        "#include <utility>",
        "",
        "// Generated by tools/local-build/gen_srslist.py from",
        f"// https://github.com/{REPO} at the pinned sing commit.",
        "// Do not edit by hand. Sorted by key (byte order); one constant-",
        "// initialized copy in read-only data (no heap, no static init).",
        f"inline constexpr std::array<std::pair<std::string_view, std::string_view>, {len(ordered)}>",
        "    ruleSetList = {{",
    ]
    lines.extend(f"    {{{_literal(name)}, {_literal(url)}}}," for name, url in ordered)
    lines.extend(("}};", ""))
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ref", required=True, help="bett-rules sing commit SHA (40 hex)")
    parser.add_argument("--out", required=True, type=Path, help="srslist.h to write")
    parser.add_argument("--compat", type=Path, help="checked-in JSON with tags bett-rules does not publish")
    parser.add_argument("--check", action="store_true", help="compare instead of writing")
    args = parser.parse_args(argv)

    try:
        commit = pinned_commit(args.ref)
        bett = bett_entries(commit)
        compat = load_compat(args.compat) if args.compat else {}
        catalog = merge_entries(bett, compat)
        rendered = render_catalog(catalog)
    except CatalogError as error:
        print(f"error: {error}", file=sys.stderr)
        return 2

    if args.check:
        try:
            current = args.out.read_text(encoding="utf-8")
        except OSError:
            current = None
        if current == rendered:
            print(f"{args.out} is current ({len(catalog)} entries)")
            return 0
        print(f"{args.out} differs from bett-rules {commit}; regenerate it", file=sys.stderr)
        return 1

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(rendered, encoding="utf-8", newline="\n")
    print(
        f"wrote {args.out}: {len(bett)} bett-rules + "
        f"{len(catalog) - len(bett)} compatibility = {len(catalog)} entries at {commit}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
