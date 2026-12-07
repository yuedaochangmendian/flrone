#!/usr/bin/env python3
"""Regression tests for the go.mod rewriting in buildScript/apply-core-patch.sh.

There is one kernel: the patched sbextend ref based on MiChongs xiaobaf14g.2. The script
rewrites core/go.mod in place, so these tests pin the replace set that makes the
checkout buildable: the fork itself, the in-tree uTLS source, and the three
reF1nd modules no proxy serves (sing, sing-tun, tailscale), which are shipped as
source under core-patch/localmods and replaced by filesystem path.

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
SING_BOX = "replace github.com/sagernet/sing-box => github.com/yuedaochangmendian/sbextend v1.15.0-alpha.16-xiaobaf14g.2-flrone.1"
UTLS = "replace github.com/metacubex/utls => ./utls"
LOCALMODS = (
    ("github.com/sagernet/sing", "./localmods/sing"),
    ("github.com/sagernet/sing-tun", "./localmods/sing-tun"),
    ("github.com/sagernet/tailscale", "./localmods/tailscale"),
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

    def test_pins_the_fork_and_its_in_tree_modules(self) -> None:
        text = self.apply()
        self.assertIn(SING_BOX, text)
        self.assertIn(UTLS, text)
        for module, target in LOCALMODS:
            self.assertIn(f"replace {module} => {target}", text)
        # Every fork replace the MiChongs/sing-box go.mod declares must be
        # repeated in core/go.mod (a replace inside a dependency is ignored).
        for module, target in (
            ("github.com/sagernet/quic-go", "github.com/MiChongs/quic-go"),
            ("github.com/metacubex/wazero", "github.com/MiChongs/wazero"),
            ("github.com/sagernet/wireguard-go", "github.com/reF1nd/wireguard-go"),
            ("github.com/easytier/easytier/easytier-go", "github.com/MiChongs/easytier-go"),
            ("github.com/sagernet/cronet-go/all", "github.com/MiChongs/cronet-go/all"),
        ):
            self.assertIn(f"replace {module} => {target}", text)

    def test_ships_the_unservable_modules_as_source(self) -> None:
        self.apply()
        for name in ("sing", "sing-tun", "tailscale"):
            go_mod = self.tree / "core" / "localmods" / name / "go.mod"
            self.assertTrue(go_mod.is_file(), msg=str(go_mod))
        self.assertTrue((self.tree / "core" / "utls" / "go.mod").is_file())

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
        self.assertNotIn("reF1nd/sing ", script)


if __name__ == "__main__":
    unittest.main()
