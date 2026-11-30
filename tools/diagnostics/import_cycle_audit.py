#!/usr/bin/env python3
"""Fail on import cycles between first-party Flutter libraries.

The app has no build-time cycle check; an import cycle compiles fine and only
shows up as an untestable knot later. This script builds the library graph
(import/export directives, `part` files folded into their owning library),
runs Tarjan's SCC algorithm and fails when any unit outside the vendored
`flutter/lib/ui/` Prism layer is a cycle.

Usage:
    python tools/diagnostics/import_cycle_audit.py
    python tools/diagnostics/import_cycle_audit.py --self-test
"""

from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent.parent
LIB = ROOT / "flutter/lib"
VENDORED = "ui/"

DIRECTIVE = re.compile(r"^\s*(?:import|export)\s+['\"]([^'\"]+)['\"]", re.M)
PART = re.compile(r"^\s*part\s+['\"]([^'\"]+)['\"]", re.M)


def dart_files() -> list[str]:
    files: list[str] = []
    for dirpath, _, names in os.walk(LIB):
        for name in names:
            if name.endswith(".dart"):
                rel = os.path.relpath(os.path.join(dirpath, name), LIB)
                files.append(rel.replace("\\", "/"))
    return sorted(files)


def owning_units(files: list[str]) -> dict[str, str]:
    """Maps every file to the library that owns it (its part owner)."""
    units = {name: name for name in files}
    for name in files:
        text = (LIB / name).read_text(encoding="utf-8")
        for target in PART.findall(text):
            resolved = os.path.normpath(
                os.path.join(os.path.dirname(name), target)
            ).replace("\\", "/")
            if resolved in units:
                units[resolved] = name
    return units


def resolve(unit: str, uri: str, files: set[str]) -> str | None:
    if uri.startswith("package:flrone/"):
        target = uri[len("package:flrone/"):]
        return target if target in files else None
    if uri.startswith("package:") or uri.startswith("dart:"):
        return None
    target = os.path.normpath(os.path.join(os.path.dirname(unit), uri))
    return target.replace("\\", "/") if target.replace("\\", "/") in files else None


def graph() -> tuple[dict[str, set[str]], dict[str, str]]:
    files = dart_files()
    units = owning_units(files)
    known = set(files)
    edges: dict[str, set[str]] = {}
    for name in files:
        unit = units[name]
        if unit.startswith(VENDORED):
            continue
        text = (LIB / name).read_text(encoding="utf-8")
        for uri in DIRECTIVE.findall(text):
            target = resolve(name, uri, known)
            if target is None or target == name:
                continue
            target_unit = units[target]
            if target_unit.startswith(VENDORED) or target_unit == unit:
                continue
            edges.setdefault(unit, set()).add(target_unit)
    return edges, units


def strongly_connected(edges: dict[str, set[str]]) -> list[list[str]]:
    index = 0
    indices: dict[str, int] = {}
    low: dict[str, int] = {}
    stack: list[str] = []
    on_stack: set[str] = set()
    components: list[list[str]] = []

    def visit(node: str) -> None:
        nonlocal index
        indices[node] = low[node] = index
        index += 1
        stack.append(node)
        on_stack.add(node)
        for neighbour in edges.get(node, ()):
            if neighbour not in indices:
                visit(neighbour)
                low[node] = min(low[node], low[neighbour])
            elif neighbour in on_stack:
                low[node] = min(low[node], indices[neighbour])
        if low[node] == indices[node]:
            component: list[str] = []
            while True:
                member = stack.pop()
                on_stack.discard(member)
                component.append(member)
                if member == node:
                    break
            if len(component) > 1:
                components.append(sorted(component))

    for node in sorted(edges):
        if node not in indices:
            visit(node)
    return sorted(components, key=lambda item: (-len(item), item))


def self_test() -> int:
    two = {"a.dart": {"b.dart"}, "b.dart": {"a.dart"}}
    assert strongly_connected(two) == [["a.dart", "b.dart"]]
    acyclic = {"a.dart": {"b.dart"}, "b.dart": {"c.dart"}}
    assert strongly_connected(acyclic) == []
    assert resolve("pages/a.dart", "../box.dart", {"box.dart"}) == "box.dart"
    assert resolve("pages/a.dart", "package:flrone/box.dart", {"box.dart"}) == "box.dart"
    print("self-test OK")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        return self_test()

    edges, _ = graph()
    cycles = strongly_connected(edges)
    if cycles:
        print(f"import cycle audit: {len(cycles)} first-party cycle(s)", file=sys.stderr)
        for component in cycles:
            print("  " + " <-> ".join(component), file=sys.stderr)
        print(
            "  (the vendored flutter/lib/ui layer is excluded; break the cycle by "
            "extracting the shared symbol into a neutral library)",
            file=sys.stderr,
        )
        return 1
    print(f"import cycle audit OK: {len(edges)} first-party libraries, no cycles")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
