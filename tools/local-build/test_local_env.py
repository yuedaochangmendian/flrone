#!/usr/bin/env python3
"""Regression test: tools/local-build/local-env.sh must source under `set -u`.

local-inputs.sh, local-release.sh and local-stable.sh all run `set -euo pipefail`
before sourcing local-env.sh. The optional toolchain paths it normalizes (GOPATH,
GOMODCACHE, GOCACHE, PUB_CACHE, ANDROID_USER_HOME, RUSTUP_HOME, CARGO_HOME,
BACKUP_TEST_SQLITE) are preset on the maintainer machine but not on a fresh one,
and expanding them unset aborted the source with "GOPATH: unbound variable".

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


def _stub(directory: Path, name: str, body: str) -> str:
    path = directory / name
    path.write_text("#!/bin/sh\n" + body, encoding="utf-8")
    path.chmod(0o755)
    return path.as_posix()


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


if __name__ == "__main__":
    unittest.main()