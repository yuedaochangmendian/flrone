#!/usr/bin/env python3
"""Regression tests for buildScript/core-patch/sync-overlay.py.

The overlay must be authoritative: a file it drops has to disappear from the
target. cp -R could only add, so a retired action file kept its registered
handler alive in an incremental checkout and the built core answered an action
the source no longer declared. A hand-maintained retirement list fixed one name
at a time and missed the next one.

Run: python buildScript/test_sync_overlay.py
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SCRIPT = ROOT / "buildScript" / "core-patch" / "sync-overlay.py"


class OverlaySyncTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = Path(tempfile.mkdtemp(prefix="overlay-sync-"))
        self.overlay = self.tmp / "overlay"
        self.target = self.tmp / "target"
        (self.overlay / "mobile").mkdir(parents=True)
        (self.target / "mobile").mkdir(parents=True)
        self.manifest = self.tmp / "manifest"

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def write(self, base: Path, name: str, body: str = "package mobile\n") -> None:
        (base / "mobile" / name).write_text(body, encoding="utf-8", newline="\n")

    def sync(self) -> str:
        done = subprocess.run(
            [sys.executable, str(SCRIPT), str(self.overlay), str(self.target), str(self.manifest)],
            capture_output=True,
            text=True,
            check=True,
        )
        return done.stdout

    def test_a_dropped_file_is_pruned_and_upstream_files_survive(self) -> None:
        self.write(self.overlay, "keep.go")
        self.write(self.overlay, "drop.go")
        # A file the upstream checkout owns, never installed by the overlay.
        self.write(self.target, "upstream.go", "package mobile // upstream\n")
        self.sync()
        self.assertTrue((self.target / "mobile" / "drop.go").is_file())

        (self.overlay / "mobile" / "drop.go").unlink()
        report = self.sync()
        self.assertIn("retired mobile/drop.go", report)
        self.assertFalse((self.target / "mobile" / "drop.go").exists())
        self.assertTrue((self.target / "mobile" / "keep.go").is_file())
        self.assertTrue((self.target / "mobile" / "upstream.go").is_file())

    def test_an_unchanged_file_keeps_its_mtime(self) -> None:
        self.write(self.overlay, "keep.go")
        self.sync()
        target = self.target / "mobile" / "keep.go"
        before = target.stat().st_mtime_ns
        self.sync()
        self.assertEqual(target.stat().st_mtime_ns, before)

    def test_a_file_the_overlay_never_installed_is_not_pruned(self) -> None:
        self.write(self.overlay, "keep.go")
        self.sync()
        # A stray file with no manifest record must be left alone.
        self.write(self.target, "stray.go")
        self.sync()
        self.assertTrue((self.target / "mobile" / "stray.go").is_file())


if __name__ == "__main__":
    unittest.main()
