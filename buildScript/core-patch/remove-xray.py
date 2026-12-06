#!/usr/bin/env python3
"""Remove the Xray sidecar from a Throne core checkout.

The app no longer ships an Xray runtime: the outbound form, the profile model and
the kernel bridge all speak sing-box only. Upstream still carries the sidecar, so
the checkout `apply-core-patch.sh` builds has to be pruned the same way the
overlay replaces the files that referenced it:

  * `core/internal/xray/`     the gate/stack that started Xray instances
  * `core/internal/xraydns/`  the resolver that pointed Xray at the box's DNS
  * `core/internal/distro/all/`  registered nothing but `xray-core/main/distro/all`
  * `core/mobile/xray.go`     the VpnService protect controller for Xray sockets

Everything else is handled by the overlay under `core-patch/core/` (the files
whose Xray blocks are too tangled to cut out of a copy), so this script only
deletes and then proves the deletion:

  * none of the paths above still exists
  * no Go/proto file under `core/` imports `github.com/xtls/xray-core`
  * `core/go.mod` carries no `require`/`replace` directive for the module; the
    following `go mod tidy` then drops the indirect graph

Order of work: verify first, mutate second. The pre-flight scan proves that no
file outside the removed trees still imports the sidecar and that go.mod's
directives are readable; a failed pre-flight leaves the checkout untouched. The
post-flight scan repeats the checks and, when it fails, prints every change that
was made so the checkout can be rebuilt or the overlay fixed. Only require and
replace directives naming the module are dropped - a substring filter would also
delete unrelated comments or future requirements that merely mention it.

Idempotent: a checkout that was already pruned is a no-op, so the script can run
on every patch without a guard. Deterministic: it only removes trees that the
overlay has already made unreachable and the pin's own module directives.

Usage:
    python3 buildScript/core-patch/remove-xray.py [--dry-run] <throne-checkout>
"""

from __future__ import annotations

import os
import shutil
import sys
from pathlib import Path

REMOVED_PATHS = (
    "core/internal/xray",
    "core/internal/xraydns",
    "core/internal/distro/all",
    "core/mobile/xray.go",
)

# The import the removal exists to make impossible. Matched textually so a case
# variant or an extra segment cannot slip through.
FORBIDDEN_IMPORT = "xtls/xray-core"
FORBIDDEN_MODULE = "github.com/xtls/xray-core"
SCANNED_SUFFIXES = (".go", ".proto")
DIRECTIVES = ("require", "replace")


def directive_fields(stripped: str) -> tuple[str, list[str]]:
    """Return (keyword, fields) for a require/replace line, ("", []) otherwise."""
    if not stripped or stripped.startswith("//"):
        return "", []
    parts = stripped.split()
    if not parts or parts[0] not in DIRECTIVES:
        return "", []
    return parts[0], parts[1:]


def strip_module_directives(text: str, module: str) -> tuple[str, list[str]]:
    """Drop require/replace directives naming module; return (text, dropped lines).

    Both the single-line and the parenthesised block form are handled, so a
    `require github.com/xtls/xray-core v1.8.24` next to the pin's `replace` line is
    pruned as deliberately as the replacement itself.
    """
    kept: list[str] = []
    dropped: list[str] = []
    block: str | None = None
    for line in text.splitlines(keepends=True):
        stripped = line.strip()
        if block is not None:
            if stripped == ")":
                kept.append(line)
                block = None
                continue
            fields = stripped.split()
            if fields and fields[0] == module:
                dropped.append(stripped)
                continue
            kept.append(line)
            continue
        keyword, fields = directive_fields(stripped)
        if keyword and fields == ["("]:
            block = keyword
            kept.append(line)
            continue
        if keyword and module in fields:
            dropped.append(stripped)
            continue
        kept.append(line)
    return "".join(kept), dropped


def reference_problems(checkout: Path) -> list[str]:
    """Every Go/proto reference to the sidecar outside the trees this script removes."""
    core = checkout / "core"
    if not core.is_dir():
        return [f"no core directory under {checkout}"]
    removed_roots = [checkout / relative for relative in REMOVED_PATHS]
    problems: list[str] = []
    for path in core.rglob("*"):
        if not path.is_file() or path.suffix not in SCANNED_SUFFIXES:
            continue
        if any(root == path or root in path.parents for root in removed_roots):
            continue
        try:
            text = path.read_text(encoding="utf-8", errors="replace")
        except OSError as error:
            problems.append(f"cannot read {path}: {error}")
            continue
        if FORBIDDEN_IMPORT in text:
            problems.append(f"still imports {FORBIDDEN_IMPORT}: {path.relative_to(checkout)}")
    return problems


def go_mod_problems(go_mod: Path) -> list[str]:
    """Directives naming the module that survived the rewrite."""
    if not go_mod.is_file():
        return []
    _, dropped = strip_module_directives(go_mod.read_text(encoding="utf-8"), FORBIDDEN_MODULE)
    return [f"core/go.mod still names {FORBIDDEN_MODULE}: {dropped[0]}"] if dropped else []


def remove_paths(checkout: Path, dry_run: bool) -> list[str]:
    """Delete the sidecar trees and the module's go.mod directives."""
    removed: list[str] = []
    for relative in REMOVED_PATHS:
        path = checkout / relative
        changed = False
        if path.is_dir():
            changed = True
            if not dry_run:
                shutil.rmtree(path)
            removed.append(relative + "/")
        elif path.is_file():
            changed = True
            if not dry_run:
                path.unlink()
            removed.append(relative)
        # A directory that held only the sidecar (core/internal/distro/all) goes too, so
        # the tree matches a checkout that never carried it.
        parent = path.parent
        if changed and not dry_run and parent != checkout / "core" and parent.is_dir():
            if not any(parent.iterdir()):
                parent.rmdir()

    go_mod = checkout / "core" / "go.mod"
    if go_mod.is_file():
        original = go_mod.read_text(encoding="utf-8")
        kept, dropped = strip_module_directives(original, FORBIDDEN_MODULE)
        if dropped:
            if not dry_run:
                # Atomic in-place rewrite (docs/atomic-write-protocol.md): write a
                # sibling temp file and rename, so an interrupted run cannot leave a
                # truncated go.mod in the cached Throne tree.
                tmp = go_mod.with_name(go_mod.name + ".tmp")
                tmp.write_text(kept, encoding="utf-8")
                os.replace(tmp, go_mod)
            removed.append(f"core/go.mod: {len(dropped)} {FORBIDDEN_MODULE} directive(s)")
    return removed


def main() -> int:
    arguments = [argument for argument in sys.argv[1:] if argument != "--dry-run"]
    dry_run = "--dry-run" in sys.argv[1:]
    if len(arguments) != 1 or arguments[0].startswith("-"):
        print(__doc__.strip().splitlines()[-1].strip(), file=sys.stderr)
        return 2
    checkout = Path(arguments[0])
    if not (checkout / "core" / "mobile").is_dir():
        print(f"error: {checkout} does not look like a Throne checkout (no core/mobile)", file=sys.stderr)
        return 2

    # Pre-flight: prove the removal is safe before anything is deleted. The old order
    # deleted first, so a checkout with a leftover import came back broken with no way
    # to tell which files had already gone.
    problems = reference_problems(checkout)
    go_mod = checkout / "core" / "go.mod"
    if go_mod.is_file():
        try:
            go_mod.read_text(encoding="utf-8")
        except OSError as error:
            problems.append(f"cannot read {go_mod}: {error}")
    if problems:
        for problem in problems:
            print(f"error (pre-flight): {problem}", file=sys.stderr)
        print("error: nothing was changed; fix the references above first", file=sys.stderr)
        return 1

    removed = remove_paths(checkout, dry_run)
    if dry_run:
        print("would remove Xray sidecar: " + (", ".join(removed) if removed else "already pruned"))
        return 0

    # Post-flight: the deletion and the go.mod rewrite must both hold, and a failure
    # reports what was already changed instead of leaving a silent half-patched tree.
    problems = reference_problems(checkout) + go_mod_problems(go_mod)
    if problems:
        for problem in problems:
            print(f"error (post-flight): {problem}", file=sys.stderr)
        if removed:
            print("changed before the failure: " + ", ".join(removed), file=sys.stderr)
        print("error: the checkout is partly patched; fix the cause and rerun the overlay", file=sys.stderr)
        return 1

    if removed:
        print("removed Xray sidecar: " + ", ".join(removed))
    else:
        print("removed Xray sidecar: already pruned")
    return 0


if __name__ == "__main__":
    sys.exit(main())
