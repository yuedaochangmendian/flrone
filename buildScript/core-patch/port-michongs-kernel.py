#!/usr/bin/env python3
"""Bring Throne's own files over to the published MiChongs kernel's interfaces.

`apply-core-patch.sh` pins the kernel to github.com/MiChongs/sing-box
v1.15.0-beta.3-xiaobaf14g.1 and uses it as published. The Throne checkout
carries a handful of files that were written against the kernel this app used
to pin and that the published kernel's interfaces have since changed or
dropped:

  * `internal/warp/api.go`        - `tlsfragment.NewConn` takes one
    `option.TLSFragment` method and returns an error.
  * `internal/probe/probe.go`     - the per-protocol `adapter.OpenVPN*` /
    `adapter.OpenConnect*` endpoints became the unified `adapter.VPNEndpoint`.
  * `mobile/command.go`           - the per-outbound traffic counter
    (`trafficcontrol.Manager.TotalOutbound`) no longer exists.
  * `mobile/service.go`           - `adapter.PlatformInterface` gained
    `UnderAppStore`.
  * `mobile/autoselector.go` and the two actions on it - they are built on
    `group.AutoSelectorGroup`, which the published kernel does not have.

Those files are patched in place, each by an exact text match, so a pin bump
that changes them fails here instead of silently losing the port. The desktop
RPC package (`internal/rpc`, `ThroneCore/gen`) is not part of the mobile
library and is not touched; it is the desktop's own surface.

Idempotent: an already-ported checkout is a no-op. Verifies after each edit.

Usage:
    python3 buildScript/core-patch/port-michongs-kernel.py <throne-checkout>
"""

from __future__ import annotations

import sys
from pathlib import Path


def read(path: Path) -> str:
    # open(), not Path.read_text(newline=...): that argument needs Python 3.13.
    with open(path, encoding="utf-8", newline="") as handle:
        return handle.read()


def write(path: Path, text: str) -> None:
    with open(path, "w", encoding="utf-8", newline="") as handle:
        handle.write(text)


def edit(path: Path, old: str, new: str) -> str:
    """Replace `old` with `new` exactly once. Returns a one-line report."""
    if not path.is_file():
        raise SystemExit(f"port-michongs-kernel: {path} is missing")
    text = read(path)
    # "Already ported" is checked first. Where the new text contains the old one
    # (UnderAppStore is appended right after UnderNetworkExtension), a ported
    # file still matches `old`, and applying the edit again would declare the
    # method twice.
    if new in text:
        return "already ported"
    count = text.count(old)
    if count != 1:
        raise SystemExit(
            f"port-michongs-kernel: {path} does not carry the expected text "
            f"exactly once (found {count}); refusing to guess"
        )
    write(path, text.replace(old, new, 1))
    if new not in read(path):
        raise SystemExit(f"port-michongs-kernel: the edit to {path} did not land")
    return "ported"


WARP_IMPORT_OLD = (
    '\ttf "github.com/sagernet/sing-box/common/tlsfragment"\n'
    '\tC "github.com/sagernet/sing-box/constant"\n'
    '\tE "github.com/sagernet/sing/common/exceptions"\n'
)
WARP_IMPORT_NEW = (
    '\ttf "github.com/sagernet/sing-box/common/tlsfragment"\n'
    '\tC "github.com/sagernet/sing-box/constant"\n'
    '\t"github.com/sagernet/sing-box/option"\n'
    '\tE "github.com/sagernet/sing/common/exceptions"\n'
)

WARP_CALL_OLD = (
    "\t\t\t// ctx only bounds the ClientHello's ACK wait, and the transport's TLS handshake runs under this same dial ctx.\n"
    "\t\t\treturn tf.NewConn(conn, ctx, fragment.Fragment, fragment.RecordFragment, fallbackDelay), nil\n"
)
WARP_CALL_NEW = (
    "\t\t\t// ctx only bounds the ClientHello's ACK wait, and the transport's TLS handshake runs under this same dial ctx.\n"
    "\t\t\t// One method per connection: the record split carries the segment split inside it,\n"
    "\t\t\t// and NewConn only fails when a disorder needs a direct TCP connection.\n"
    "\t\t\tmethod := option.TLSFragment(C.TLSFragmentSegment)\n"
    "\t\t\tif fragment.RecordFragment {\n"
    "\t\t\t\tmethod = C.TLSFragmentRecord\n"
    "\t\t\t}\n"
    "\t\t\treturn tf.NewConn(conn, ctx, method, fallbackDelay)\n"
)

PROBE_HANDSHAKE_OLD = (
    "// OpenVPN and OpenConnect refuse dials until their handshake completes; other tunnels hold them instead.\n"
    "func handshakeOf(endpoint adapter.Endpoint) *tunnelHandshake {\n"
    "\tswitch typed := endpoint.(type) {\n"
    "\tcase adapter.OpenVPNEndpoint:\n"
    "\t\treturn &tunnelHandshake{\n"
    "\t\t\tupdated: typed.StatusUpdated,\n"
    "\t\t\tsnapshot: func() (string, string) {\n"
    "\t\t\t\tstatus := typed.OpenVPNStatus()\n"
    "\t\t\t\treturn status.State, status.Error\n"
    "\t\t\t},\n"
    "\t\t}\n"
    "\tcase adapter.OpenConnectEndpoint:\n"
    "\t\treturn &tunnelHandshake{\n"
    "\t\t\tupdated: typed.StatusUpdated,\n"
    "\t\t\tsnapshot: func() (string, string) {\n"
    "\t\t\t\tstatus := typed.OpenConnectStatus()\n"
    "\t\t\t\treturn status.State, status.Error\n"
    "\t\t\t},\n"
    "\t\t}\n"
    "\t}\n"
    "\treturn nil\n"
    "}\n"
)
PROBE_HANDSHAKE_NEW = (
    "// A VPN endpoint (OpenVPN, OpenConnect) refuses dials until its handshake completes; other tunnels hold them instead.\n"
    "func handshakeOf(endpoint adapter.Endpoint) *tunnelHandshake {\n"
    "\ttyped, isVPN := endpoint.(adapter.VPNEndpoint)\n"
    "\tif !isVPN {\n"
    "\t\treturn nil\n"
    "\t}\n"
    "\treturn &tunnelHandshake{\n"
    "\t\tupdated: typed.StatusUpdated,\n"
    "\t\tsnapshot: func() (string, string) {\n"
    "\t\t\tstatus := typed.VPNStatus()\n"
    "\t\t\treturn status.State(), status.Error\n"
    "\t\t},\n"
    "\t}\n"
    "}\n"
)

PROBE_AWAIT_OLD = (
    "// Both protocols spell their states the same way.\n"
    "func (h *tunnelHandshake) await(ctx context.Context) error {\n"
)
PROBE_AWAIT_NEW = (
    "// Every VPN protocol spells its states the same way.\n"
    "func (h *tunnelHandshake) await(ctx context.Context) error {\n"
)

PROBE_STATES_OLD = (
    "\t\tswitch state {\n"
    "\t\tcase adapter.OpenVPNStateConnected:\n"
    "\t\t\treturn nil\n"
    "\t\tcase adapter.OpenVPNStateError:\n"
    "\t\t\treturn errors.New(failure)\n"
    "\t\tcase adapter.OpenVPNStateAuthPending:\n"
)
PROBE_STATES_NEW = (
    "\t\tswitch state {\n"
    "\t\tcase adapter.VPNStateConnected:\n"
    "\t\t\treturn nil\n"
    "\t\tcase adapter.VPNStateError:\n"
    "\t\t\treturn errors.New(failure)\n"
    "\t\tcase adapter.VPNStateAuthPending:\n"
)

# command.go: the per-outbound counter block, from its first type to the
# function that follows it.
COMMAND_BLOCK_OLD_START = "type pendingTraffic struct {\n"
COMMAND_BLOCK_OLD_END = "func (i *Instance) Groups() OutboundGroupIterator {\n"
COMMAND_IMPORT_OLD = '\t"encoding/binary"\n\t"runtime"\n\t"strings"\n\t"time"\n'
COMMAND_IMPORT_NEW = '\t"runtime"\n\t"time"\n'

# The published kernel's adapter.PlatformInterface gained UnderAppStore(); the
# kernel asks it to refuse `loopback_address` in App Store builds, and this app
# is not distributed through one, so the wrapper answers false beside the other
# Apple-only flag it already answers itself.
SERVICE_APPSTORE_OLD = (
    "func (w *platformInterfaceWrapper) UnderNetworkExtension() bool {\n"
    "\treturn false\n"
    "}\n"
)
SERVICE_APPSTORE_NEW = (
    "func (w *platformInterfaceWrapper) UnderNetworkExtension() bool {\n"
    "\treturn false\n"
    "}\n"
    "\n"
    "func (w *platformInterfaceWrapper) UnderAppStore() bool {\n"
    "\treturn false\n"
    "}\n"
)

# The autoregistered desktop-style actions and the file they sit on.
AUTOSELECTOR_FILES = (
    "mobile/autoselector.go",
    "mobile/auto_selector_action.go",
    "mobile/auto_selector_status_action.go",
)
AUTOSELECTOR_TESTS = (
    "mobile/auto_selector_action_test.go",
    "mobile/auto_selector_build_mapping_test.go",
    "mobile/config_build_selector_test.go",
)


def port_command(path: Path) -> str:
    """Drop the per-outbound traffic block and the imports only it used."""
    if not path.is_file():
        raise SystemExit(f"port-michongs-kernel: {path} is missing")
    text = read(path)
    if COMMAND_BLOCK_OLD_START not in text and "QueryOutboundStats" not in text:
        if COMMAND_IMPORT_OLD not in text:
            return "already ported"
        text = text.replace(COMMAND_IMPORT_OLD, COMMAND_IMPORT_NEW, 1)
        write(path, text)
        return "ported (imports)"
    start = text.find(COMMAND_BLOCK_OLD_START)
    end = text.find(COMMAND_BLOCK_OLD_END)
    if start < 0 or end < 0 or end < start:
        raise SystemExit(
            f"port-michongs-kernel: {path} does not carry the per-outbound block "
            "where it was expected; refusing to guess"
        )
    text = text[:start] + text[end:]
    if text.count(COMMAND_IMPORT_OLD) != 1:
        raise SystemExit(
            f"port-michongs-kernel: {path} does not carry the expected import block"
        )
    text = text.replace(COMMAND_IMPORT_OLD, COMMAND_IMPORT_NEW, 1)
    write(path, text)
    if "TotalOutbound" in read(path) or "TrafficReader" in read(path):
        raise SystemExit(f"port-michongs-kernel: the edit to {path} did not land")
    return "ported"


def remove_autoselector(core: Path) -> list[str]:
    reports = []
    for rel in AUTOSELECTOR_FILES + AUTOSELECTOR_TESTS:
        path = core / rel
        if path.is_file():
            path.unlink()
            reports.append(f"removed {rel}")
    return reports


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: port-michongs-kernel.py <throne-checkout>", file=sys.stderr)
        return 2
    core = Path(sys.argv[1]) / "core"
    if not (core / "mobile").is_dir():
        print(f"port-michongs-kernel: {core} is not a Throne core directory", file=sys.stderr)
        return 1

    reports = [
        ("internal/warp/api.go imports", edit(core / "internal/warp/api.go", WARP_IMPORT_OLD, WARP_IMPORT_NEW)),
        ("internal/warp/api.go NewConn", edit(core / "internal/warp/api.go", WARP_CALL_OLD, WARP_CALL_NEW)),
        ("internal/probe/probe.go handshakeOf", edit(core / "internal/probe/probe.go", PROBE_HANDSHAKE_OLD, PROBE_HANDSHAKE_NEW)),
        ("internal/probe/probe.go await comment", edit(core / "internal/probe/probe.go", PROBE_AWAIT_OLD, PROBE_AWAIT_NEW)),
        ("internal/probe/probe.go await states", edit(core / "internal/probe/probe.go", PROBE_STATES_OLD, PROBE_STATES_NEW)),
        ("mobile/command.go per-outbound traffic", port_command(core / "mobile/command.go")),
        ("mobile/service.go UnderAppStore", edit(core / "mobile/service.go", SERVICE_APPSTORE_OLD, SERVICE_APPSTORE_NEW)),
    ]
    for label, result in reports:
        print(f"port-michongs-kernel: {label}: {result}")
    for line in remove_autoselector(core):
        print(f"port-michongs-kernel: {line}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
