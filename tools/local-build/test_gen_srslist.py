#!/usr/bin/env python3
"""Unit tests for gen_srslist.py; no network access is required."""

from __future__ import annotations

import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).with_name("gen_srslist.py")
SPEC = importlib.util.spec_from_file_location("gen_srslist", MODULE_PATH)
module = importlib.util.module_from_spec(SPEC)
assert SPEC.loader is not None
SPEC.loader.exec_module(module)

CHECK_PATH = Path(__file__).with_name("check_routeprofiles.py")
CHECK_SPEC = importlib.util.spec_from_file_location("check_routeprofiles", CHECK_PATH)
check = importlib.util.module_from_spec(CHECK_SPEC)
assert CHECK_SPEC.loader is not None
CHECK_SPEC.loader.exec_module(check)


class RenderCatalogTest(unittest.TestCase):
    def test_sorted_by_key_and_counted(self) -> None:
        rendered = module.render_catalog(
            {
                "geosite-z": "https://example.test/z.srs",
                "geoip-a": "https://example.test/a.srs",
            }
        )
        self.assertIn(", 2>", rendered)
        self.assertLess(rendered.index("geoip-a"), rendered.index("geosite-z"))
        self.assertIn('{"geoip-a", "https://example.test/a.srs"}', rendered)

    def test_refuses_an_empty_catalog(self) -> None:
        with self.assertRaises(module.CatalogError):
            module.render_catalog({})

    def test_refuses_values_that_break_the_c_literal(self) -> None:
        for value in ('bad"name', "bad\\name", "bad\nname"):
            with self.subTest(value=value):
                with self.assertRaises(module.CatalogError):
                    module.render_catalog({value: "https://example.test/a.srs"})


class PinTest(unittest.TestCase):
    def test_accepts_a_full_commit(self) -> None:
        commit = "6c94c585ffd997c9748508fad991c39377c6e333"
        self.assertEqual(module.pinned_commit(commit), commit)

    def test_rejects_a_branch_or_short_sha(self) -> None:
        for ref in ("sing", "6c94c58", "6c94c585ffd997c9748508fad991c39377c6e33"):
            with self.subTest(ref=ref):
                with self.assertRaises(module.CatalogError):
                    module.pinned_commit(ref)


class TreeParseTest(unittest.TestCase):
    commit = "a" * 40

    def test_extracts_only_geosite_and_geoip_srs(self) -> None:
        entries = module._parse_tree_paths(
            [
                "geo/geosite/cn.srs",
                "geo/geoip/cn.srs",
                "geo/geosite/foo@bar.srs",
                "geo/geosite/cn.json",
                "geo/other/x.srs",
                "asn/AS1.srs",
            ],
            self.commit,
        )
        self.assertEqual(set(entries), {"geosite-cn", "geoip-cn", "geosite-foo@bar"})
        self.assertEqual(
            entries["geosite-cn"],
            f"https://raw.githubusercontent.com/appshubcc/bett-rules/{self.commit}/geo/geosite/cn.srs",
        )

    def test_rejects_an_empty_tree(self) -> None:
        with self.assertRaises(module.CatalogError):
            module._parse_tree_paths(["geo/geosite/cn.json"], self.commit)

    def test_rejects_duplicates(self) -> None:
        with self.assertRaises(module.CatalogError):
            module._parse_tree_paths(["geo/geosite/cn.srs", "geo/geosite/cn.srs"], self.commit)


TEST_REF = "a" * 40


class CatalogCheckTest(unittest.TestCase):
    def catalog_text(self, count: int = check.EXPECTED_CATALOG_ENTRIES) -> str:
        return "\n".join(
            f'{{"geoip-{index:04d}", '
            f'"{check.BETT_PREFIX}{TEST_REF}/geo/geoip/{index:04d}.srs"}}'
            for index in range(count)
        )

    def catalog_file(self, count: int = check.EXPECTED_CATALOG_ENTRIES) -> Path:
        handle = tempfile.NamedTemporaryFile("w", suffix=".h", delete=False, encoding="utf-8")
        with handle:
            handle.write(self.catalog_text(count))
        path = Path(handle.name)
        self.addCleanup(path.unlink, missing_ok=True)
        return path

    def test_reads_a_full_catalog(self) -> None:
        self.assertEqual(
            len(check.load_catalog(self.catalog_file())), check.EXPECTED_CATALOG_ENTRIES
        )

    def test_rejects_a_short_catalog(self) -> None:
        with self.assertRaises(SystemExit):
            check.load_catalog(self.catalog_file(check.EXPECTED_CATALOG_ENTRIES - 1))

    def test_rejects_a_non_bett_url(self) -> None:
        lines = self.catalog_text().splitlines()
        lines[0] = '{"geoip-cn", "https://example.test/cn.srs"}'
        handle = tempfile.NamedTemporaryFile("w", suffix=".h", delete=False, encoding="utf-8")
        with handle:
            handle.write("\n".join(lines))
        path = Path(handle.name)
        self.addCleanup(path.unlink, missing_ok=True)
        with self.assertRaises(SystemExit):
            check.load_catalog(path)

    def test_accepts_the_pinned_ref(self) -> None:
        self.assertEqual(
            len(check.load_catalog(self.catalog_file(), TEST_REF)),
            check.EXPECTED_CATALOG_ENTRIES,
        )

    def test_rejects_a_wrong_commit(self) -> None:
        with self.assertRaises(SystemExit):
            check.load_catalog(self.catalog_file(), "b" * 40)

    def test_rejects_duplicate_names(self) -> None:
        handle = tempfile.NamedTemporaryFile("w", suffix=".h", delete=False, encoding="utf-8")
        with handle:
            handle.write(
                '{"geoip-cn", "https://example.test/a.srs"}\n'
                '{"geoip-cn", "https://example.test/b.srs"}'
            )
        path = Path(handle.name)
        self.addCleanup(path.unlink, missing_ok=True)
        with self.assertRaises(SystemExit):
            check.load_catalog(path)

    def test_collects_nested_tags(self) -> None:
        tags: set[str] = set()
        check.collect_tags(
            {"rules": [{"rule_set": ["geosite-cn", {"tag": "geoip-cn"}]}, {"rule_set": "direct"}]},
            tags,
        )
        self.assertEqual(tags, {"geosite-cn", "geoip-cn", "direct"})

    def test_profile_tags_reads_each_json(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "A.json").write_text(
                json.dumps([{"rule_set": ["geosite-cn", "https://example.test/x.srs"]}]),
                encoding="utf-8",
            )
            (root / "B.json").write_text(
                json.dumps([{"rule_set": {"tag": "geoip-cn"}}]), encoding="utf-8"
            )
            tags = check.profile_tags(root)
        self.assertEqual(tags["A.json"], {"geosite-cn", "https://example.test/x.srs"})
        self.assertEqual(tags["B.json"], {"geoip-cn"})

    def test_main_accepts_every_profile_tag(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "srslist.h").write_text(self.catalog_text(), encoding="utf-8")
            profile = root / "profile"
            profile.mkdir()
            (profile / "A.json").write_text(
                json.dumps([{"rule_set": ["geoip-0000"]}]), encoding="utf-8"
            )
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                self.assertEqual(
                    check.main(["--assets", str(root), "--ref", TEST_REF]), 0
                )
        self.assertIn("routeprofiles ok", output.getvalue())

    def test_main_rejects_a_missing_tag(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "srslist.h").write_text(self.catalog_text(), encoding="utf-8")
            profile = root / "profile"
            profile.mkdir()
            (profile / "A.json").write_text(
                json.dumps([{"rule_set": ["geosite-missing"]}]), encoding="utf-8"
            )
            with self.assertRaises(SystemExit):
                check.main(["--assets", str(root), "--ref", TEST_REF])

    def test_main_rejects_a_wrong_commit(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "srslist.h").write_text(self.catalog_text(), encoding="utf-8")
            profile = root / "profile"
            profile.mkdir()
            (profile / "A.json").write_text(
                json.dumps([{"rule_set": ["geoip-0000"]}]), encoding="utf-8"
            )
            with self.assertRaises(SystemExit):
                check.main(["--assets", str(root), "--ref", "b" * 40])


if __name__ == "__main__":
    unittest.main()
