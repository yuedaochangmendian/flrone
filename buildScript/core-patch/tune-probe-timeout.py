#!/usr/bin/env python3
"""Raise the speedtest server-list fetch timeout in a Throne core checkout.

`core/internal/probe/probe.go` fetches the speedtest.net server list through the
box's own dialer, so the request crosses the proxy. Upstream allows 8 seconds.
Through a proxy that is often not enough for the list, and the failure is
misleading: the probe dialer closes its tracked connections asynchronously, so an
expired fetch context surfaces as

    Get "https://www.speedtest.net/api/js/servers": read tcp ...: use of closed
    network connection

rather than a deadline. The user sees a broken connection instead of a slow one.

This raises the allowance to 30 seconds. It is a one-constant edit in a
Throne-owned file, done here rather than by overlaying the whole file so a future
upstream change to that file is not shadowed.

Idempotent: an already-patched checkout is a no-op. Verifies after the edit.

Usage:
    python3 buildScript/core-patch/tune-probe-timeout.py <throne-checkout>
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

OLD = "const FetchServersTimeout = 8 * time.Second"
NEW = "const FetchServersTimeout = 30 * time.Second"


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: tune-probe-timeout.py <throne-checkout>", file=sys.stderr)
        return 2
    path = Path(sys.argv[1]) / "core" / "internal" / "probe" / "probe.go"
    if not path.is_file():
        print(f"tune-probe-timeout: {path} is missing", file=sys.stderr)
        return 1
    text = path.read_text(encoding="utf-8")
    if NEW in text:
        print("tune-probe-timeout: already 30s")
        return 0
    if OLD not in text:
        # Upstream moved or renamed the constant: refuse rather than guess, so a
        # pin bump surfaces here instead of silently losing the fix.
        found = re.search(r"const FetchServersTimeout = .*", text)
        print(
            "tune-probe-timeout: the expected 8s constant is gone; found: "
            + (found.group(0) if found else "nothing"),
            file=sys.stderr,
        )
        return 1
    path.write_text(text.replace(OLD, NEW, 1), encoding="utf-8", newline="\n")
    if NEW not in path.read_text(encoding="utf-8"):
        print("tune-probe-timeout: the edit did not land", file=sys.stderr)
        return 1
    print("tune-probe-timeout: FetchServersTimeout 8s -> 30s")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
