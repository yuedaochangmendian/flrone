#!/usr/bin/env python3
"""Regression tests for the go.mod rewriting in buildScript/apply-core-patch.sh.

The script rewrites core/go.mod in place, so a checkout patched for one kernel
carries that kernel's fork replaces. The selected kernel's own lines are
rewritten by set_replace; drop_replace removes a leftover fork pin that only the
other kernel declares (michongs pins utls to MiChongs/utls). Before that,
switching back to ext silently built the ext kernel against the MiChongs utls
fork while every input stamp still described the ext kernel.

Run: python buildScript/test_apply_core_patch.py
"""

from __future__ import annotations

import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "buildScript" / "apply-core-patch.sh"
EXT_SING_BOX = "replace github.com/sagernet/sing-box => github.com/yuedaochangmendian/sing-box-ext"
MICHONGS_UTLS = "replace github.com/metacubex/utls => github.com/yuedaochangmendian/utls"
UPSTREAM_REPLACE = "replace github.com/sagernet/wireguard-go => github.com/throneproj/wireguard-go"
GO_MOD = """module ThroneCore

go 1.27

require github.com/metacubex/utls v1.9.0-alpha.1

replace github.com/sagernet/wireguard-go => github.com/throneproj/wireguard-go v0.0.0-20261126125753-d7dafa30c13f
"""


class KernelSwitchTest(unittest.TestCase):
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

    def apply(self, kernel: str) -> str:
        env = dict(os.environ)
        env["PATH"] = str(self.stubs) + os.pathsep + env.get("PATH", "")
        # remove-xray.py only deletes the Xray sidecar; this test owns go.mod.
        env["PYTHON"] = "true"
        env["THRONE_KERNEL"] = kernel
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

    def test_fresh_ext_keeps_upstream_replaces(self) -> None:
        text = self.apply("ext")
        self.assertIn(EXT_SING_BOX, text)
        self.assertIn(UPSTREAM_REPLACE, text)
        self.assertNotIn("github.com/metacubex/utls =>", text)

    def test_switch_back_to_ext_drops_the_michongs_utls_pin(self) -> None:
        michongs = self.apply("michongs")
        self.assertIn(MICHONGS_UTLS, michongs)
        ext = self.apply("ext")
        self.assertIn(EXT_SING_BOX, ext)
        self.assertNotIn("github.com/metacubex/utls =>", ext)
        self.assertIn(UPSTREAM_REPLACE, ext)

    def test_reapplying_ext_is_byte_identical(self) -> None:
        first = self.apply("ext")
        second = self.apply("ext")
        self.assertEqual(first, second)


if __name__ == "__main__":
    unittest.main()