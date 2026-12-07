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

The catalog is bett-rules only: there is no compatibility merge from other
sources. Tags bett-rules does not publish are not part of the catalog, and the
bundled route-profile templates are restricted to tags it does publish.

The output is deterministic: the commit SHA is part of every URL, entries are
sorted by key, and no timestamp is written. ``--ref`` must be a full 40-hex
commit (never a branch name); pin it in
``.github/actions/routeprofiles/action.yml``.
"""

from __future__ import annotations

import argparse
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


def _tar_paths(commit: str) -> list[str]:
    """Fallback tree listing through the commit tarball.

    Some networks reach codeload.github.com but not github.com:443, which makes the
    partial clone fail. The tarball is the same pinned commit and needs no git.
    """
    import io
    import tarfile
    import urllib.request

    url = f"https://codeload.github.com/{REPO}/tar.gz/{commit}"
    try:
        with urllib.request.urlopen(url, timeout=GIT_TIMEOUT) as response:
            payload = response.read()
    except OSError as error:
        raise CatalogError(f"codeload tarball for {commit} failed: {error}") from error
    paths: list[str] = []
    with tarfile.open(fileobj=io.BytesIO(payload), mode="r:gz") as archive:
        for name in archive.getnames():
            _, _, relative = name.partition("/")
            if relative.startswith(("geo/geosite/", "geo/geoip/")):
                paths.append(relative)
    return paths


def _tree_paths(commit: str) -> list[str]:
    """List the pinned commit's geo/geosite and geo/geoip paths without fetching blobs."""
    try:
        return _git_tree_paths(commit)
    except CatalogError as error:
        try:
            return _tar_paths(commit)
        except CatalogError as fallback:
            raise CatalogError(f"{error}; {fallback}") from fallback


def _git_tree_paths(commit: str) -> list[str]:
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
    parser.add_argument("--check", action="store_true", help="compare instead of writing")
    args = parser.parse_args(argv)

    try:
        commit = pinned_commit(args.ref)
        catalog = bett_entries(commit)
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
    print(f"wrote {args.out}: {len(catalog)} bett-rules entries at {commit}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
