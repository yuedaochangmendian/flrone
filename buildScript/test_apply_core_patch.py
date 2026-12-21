#!/usr/bin/env python3
"""Regression tests for the go.mod rewriting in buildScript/apply-core-patch.sh.

There is one kernel: github.com/MiChongs/sing-box at v1.15.0-beta.3-xiaobaf14g.1,
used as published. The script rewrites core/go.mod in place, so these tests pin
the replace set that makes the checkout buildable: the fork itself plus every
replace the fork's own go.mod declares (a replace inside a dependency is ignored,
so each one is repeated in the main module). None is shipped as source any more.

Run: python buildScript/test_apply_core_patch.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "buildScript" / "apply-core-patch.sh"
SING_BOX = "replace github.com/sagernet/sing-box => github.com/MiChongs/sing-box v1.15.0-beta.3-xiaobaf14g.1"
# Modules the fork's go.mod replaces, with the owner they are replaced by.
FORK_OWNERS = (
    ("github.com/easytier/easytier/easytier-go", "github.com/MiChongs/easytier-go"),
    ("github.com/metacubex/utls", "github.com/MiChongs/utls"),
    ("github.com/metacubex/wazero", "github.com/MiChongs/wazero"),
    ("github.com/sagernet/quic-go", "github.com/MiChongs/quic-go"),
    ("github.com/sagernet/sing", "github.com/MiChongs/sing"),
    ("github.com/sagernet/sing-anytls", "github.com/reF1nd/sing-anytls"),
    ("github.com/sagernet/sing-quic", "github.com/MiChongs/sing-quic"),
    ("github.com/sagernet/sing-snell", "github.com/reF1nd/sing-snell"),
    ("github.com/sagernet/sing-tun", "github.com/MiChongs/sing-tun"),
    ("github.com/sagernet/tailscale", "github.com/reF1nd/tailscale"),
    ("github.com/sagernet/wireguard-go", "github.com/MiChongs/wireguard-go"),
    ("github.com/sagernet/cronet-go", "github.com/MiChongs/cronet-go"),
    ("github.com/sagernet/cronet-go/all", "github.com/MiChongs/cronet-go/all"),
    ("github.com/sagernet/cronet-go/lib/android_arm64", "github.com/MiChongs/cronet-go/lib/android_arm64"),
    ("github.com/sagernet/cronet-go/lib/windows_arm64", "github.com/MiChongs/cronet-go/lib/windows_arm64"),
)
GO_MOD = """module ThroneCore

go 1.27

require github.com/metacubex/utls v1.9.0-alpha.1

replace github.com/sagernet/wireguard-go => github.com/throneproj/wireguard-go v0.0.0-20261126125753-d7dafa30c13f
"""


class KernelPatchTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="apply-core-patch-"))
        self.tree = self.tmp / "throne"
        (self.tree / "core" / "mobile").mkdir(parents=True)
        (self.tree / "script").mkdir()
        (self.tree / "core" / "go.mod").write_text(GO_MOD, encoding="utf-8", newline="\n")
        (self.tree / "core" / "go.sum").write_text("", encoding="utf-8")
        self.stubs = self.tmp / "stubs"
        self.stubs.mkdir()
        go = self.stubs / "go"
        go.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        go.chmod(0o755)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def apply(self) -> str:
        env = dict(os.environ)
        env["PATH"] = str(self.stubs) + os.pathsep + env.get("PATH", "")
        # remove-xray.py only deletes the Xray sidecar; this test owns go.mod.
        env["PYTHON"] = "true"
        result = subprocess.run(
            ["bash", str(SCRIPT), str(self.tree)],
            cwd=str(ROOT),
            env=env,
            capture_output=True,
            text=True,
            errors="replace",
        )
        self.assertEqual(result.returncode, 0, msg=result.stdout + result.stderr)
        return (self.tree / "core" / "go.mod").read_text(encoding="utf-8")

    def test_pins_the_fork_and_every_replace_it_declares(self) -> None:
        text = self.apply()
        self.assertIn(SING_BOX, text)
        for module, target in FORK_OWNERS:
            self.assertIn(f"replace {module} => {target} ", text)
        # A filesystem path would mean a module is still shipped as source.
        self.assertNotIn("=> ./", text)

    def test_ships_no_module_source(self) -> None:
        self.apply()
        self.assertFalse((self.tree / "core" / "localmods").exists())
        self.assertFalse((self.tree / "core" / "utls").exists())

    def test_reapplying_is_byte_identical(self) -> None:
        first = self.apply()
        second = self.apply()
        self.assertEqual(first, second)

    def test_the_script_has_one_kernel(self) -> None:
        script = SCRIPT.read_text(encoding="utf-8")
        # The comment may name the removed selection; no assignment may remain.
        self.assertNotIn('THRONE_KERNEL="', script)
        self.assertNotIn("THRONE_KERNEL=${", script)
        self.assertNotIn("sing-box-ext", script)
        self.assertNotIn("yuedaochangmendian/sbextend", script)


if __name__ == "__main__":
    unittest.main()
