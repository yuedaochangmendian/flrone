#!/usr/bin/env python3
"""Regression tests for tools/local-build/local-env.sh.

local-inputs.sh, local-release.sh and local-stable.sh all run `set -euo pipefail`
before sourcing local-env.sh. The optional toolchain paths it normalizes (GOPATH,
GOMODCACHE, GOCACHE, PUB_CACHE, ANDROID_USER_HOME, RUSTUP_HOME, CARGO_HOME,
BACKUP_TEST_SQLITE) are preset on the maintainer machine but not on a fresh one,
and expanding them unset aborted the source with "GOPATH: unbound variable".

The other tests pin the toolchain discovery: Go installs are extracted as
`go1.27.5/` (or `go-1.27.4/`), so the script must find a versioned Go under
LOCAL_TOOLCHAIN_ROOT instead of relying on a fixed directory name, and prefer the
exact CI pin when it is present.

Run: python tools/local-build/test_local_env.py
"""

from __future__ import annotations

import os
import shlex
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OPTIONAL = (
    "GOPATH",
    "GOMODCACHE",
    "GOCACHE",
    "PUB_CACHE",
    "ANDROID_USER_HOME",
    "RUSTUP_HOME",
    "CARGO_HOME",
    "BACKUP_TEST_SQLITE",
)
LOCATION_VARS = (
    "GO",
    "FLUTTER_BIN",
    "LOCAL_TOOLCHAIN_ROOT",
    "JAVA_HOME",
    "ANDROID_HOME",
    "ANDROID_SDK_ROOT",
    "ANDROID_NDK_HOME",
    "GRADLE_USER_HOME",
    "LOCAL_BUILD_CACHE",
)


def _stub(directory: Path, name: str, body: str) -> str:
    path = directory / name
    path.write_text("#!/bin/sh\n" + body, encoding="utf-8")
    path.chmod(0o755)
    return path.as_posix()


def _clean_env() -> dict[str, str]:
    env = {key: value for key, value in os.environ.items() if key not in OPTIONAL}
    for key in LOCATION_VARS:
        env.pop(key, None)
    return env


class LocalEnvSourceTest(unittest.TestCase):
    def test_sources_with_optional_variables_unset(self) -> None:
        with tempfile.TemporaryDirectory(prefix="local-env-") as tmp:
            tmpdir = Path(tmp)
            stubs = tmpdir / "stubs"
            stubs.mkdir()
            go = _stub(stubs, "go", "echo 'go version go1.99.0 test/amd64'\n")
            flutter = _stub(
                stubs,
                "flutter",
                "echo 'Flutter 3.50.0 • channel stable • https://example.invalid'\n",
            )
            env = {key: value for key, value in os.environ.items() if key not in OPTIONAL}
            env.update(
                GO=go,
                FLUTTER_BIN=flutter,
                JAVA_HOME=(tmpdir / "jdk").as_posix(),
                ANDROID_HOME=(tmpdir / "sdk").as_posix(),
                ANDROID_SDK_ROOT=(tmpdir / "sdk").as_posix(),
                ANDROID_NDK_HOME=(tmpdir / "sdk" / "ndk").as_posix(),
                GRADLE_USER_HOME=(tmpdir / "gradle").as_posix(),
                LOCAL_BUILD_CACHE=(tmpdir / "cache").as_posix(),
            )
            # A marker proves the shell reached the end of the sourced file even
            # if a host swallows the child's output.
            marker = tmpdir / "sourced"
            command = (
                "set -euo pipefail; source tools/local-build/local-env.sh; "
                f"printf 'ok' > {shlex.quote(marker.as_posix())}"
            )
            result = subprocess.run(
                ["bash", "-c", command],
                cwd=str(ROOT),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            output = (result.stdout or "") + (result.stderr or "")
            self.assertEqual(result.returncode, 0, msg=output)
            self.assertTrue(marker.exists(), msg="local-env.sh did not finish: " + output)

    def test_discovers_versioned_go_and_flutter_under_toolchain_root(self) -> None:
        with tempfile.TemporaryDirectory(prefix="local-env-toolchain-") as tmp:
            tmpdir = Path(tmp)
            root = tmpdir / "toolchain"
            (root / "go1.27.5" / "bin").mkdir(parents=True)
            _stub(root / "go1.27.5" / "bin", "go", "echo 'go version go1.27.5 windows/amd64'\n")
            (root / "flutter-3.50.0" / "bin").mkdir(parents=True)
            _stub(
                root / "flutter-3.50.0" / "bin",
                "flutter",
                "echo 'Flutter 3.50.0 • channel stable • https://example.invalid'\n",
            )
            env = _clean_env()
            env["LOCAL_TOOLCHAIN_ROOT"] = root.as_posix()
            marker = tmpdir / "resolved"
            command = (
                "set -euo pipefail; source tools/local-build/local-env.sh; "
                f"printf '%s\\n%s\\n' \"$GO\" \"$FLUTTER_BIN\" > {shlex.quote(marker.as_posix())}"
            )
            result = subprocess.run(
                ["bash", "-c", command],
                cwd=str(ROOT),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            output = (result.stdout or "") + (result.stderr or "")
            self.assertEqual(result.returncode, 0, msg=output)
            go_bin, flutter_bin = marker.read_text(encoding="utf-8").splitlines()
            self.assertTrue(
                go_bin.replace("\\", "/").endswith("/toolchain/go1.27.5/bin/go"),
                msg=go_bin,
            )
            self.assertTrue(
                flutter_bin.replace("\\", "/").endswith("/toolchain/flutter-3.50.0/bin/flutter"),
                msg=flutter_bin,
            )
            self.assertIn("local Go is not the CI pin", output)

    def test_check_mode_fails_when_java_is_missing(self) -> None:
        with tempfile.TemporaryDirectory(prefix="local-env-check-") as tmp:
            tmpdir = Path(tmp)
            root = tmpdir / "toolchain"
            (root / "go1.27.5" / "bin").mkdir(parents=True)
            _stub(root / "go1.27.5" / "bin", "go", "echo 'go version go1.27.5 windows/amd64'\n")
            (root / "flutter-3.50.0" / "bin").mkdir(parents=True)
            _stub(
                root / "flutter-3.50.0" / "bin",
                "flutter",
                "echo 'Flutter 3.50.0 • channel stable • https://example.invalid'\n",
            )
            env = _clean_env()
            env["LOCAL_TOOLCHAIN_ROOT"] = root.as_posix()
            result = subprocess.run(
                ["bash", "tools/local-build/local-env.sh", "--check"],
                cwd=str(ROOT),
                env=env,
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
                errors="replace",
            )
            output = (result.stdout or "") + (result.stderr or "")
            self.assertNotEqual(result.returncode, 0, msg=output)
            self.assertIn("MISSING", output)
            self.assertIn("java", output)


if __name__ == "__main__":
    unittest.main()
