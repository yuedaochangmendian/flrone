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

PINNED_SHA = "a" * 40
PINNED_URL = f"https://raw.githubusercontent.com/owner/repo/{PINNED_SHA}/rule.srs"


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


class MergeEntriesTest(unittest.TestCase):
    def test_bett_wins_and_compat_fills_only_missing_names(self) -> None:
        bett = {"geoip-cn": "https://bett.test/cn.srs"}
        compat = {
            "geoip-cn": "https://old.test/cn.srs",
            "geosite-ru": "https://old.test/ru.srs",
        }
        merged = module.merge_entries(bett, compat)
        self.assertEqual(merged["geoip-cn"], "https://bett.test/cn.srs")
        self.assertEqual(merged["geosite-ru"], "https://old.test/ru.srs")


class CompatFileTest(unittest.TestCase):
    def write(self, payload: object) -> Path:
        handle = tempfile.NamedTemporaryFile("w", suffix=".json", delete=False, encoding="utf-8")
        with handle:
            json.dump(payload, handle)
        self.addCleanup(Path(handle.name).unlink, missing_ok=True)
        return Path(handle.name)

    def test_reads_entries(self) -> None:
        path = self.write({"entries": [{"name": "geosite-cn", "url": PINNED_URL}]})
        self.assertEqual(module.load_compat(path), {"geosite-cn": PINNED_URL})

    def test_rejects_a_missing_entries_array(self) -> None:
        with self.assertRaises(module.CatalogError):
            module.load_compat(self.write({"note": "nope"}))

    def test_rejects_duplicate_names(self) -> None:
        path = self.write(
            {
                "entries": [
                    {"name": "geosite-cn", "url": PINNED_URL},
                    {"name": "geosite-cn", "url": PINNED_URL},
                ]
            }
        )
        with self.assertRaises(module.CatalogError):
            module.load_compat(path)

    def test_rejects_empty_values(self) -> None:
        path = self.write({"entries": [{"name": "", "url": PINNED_URL}]})
        with self.assertRaises(module.CatalogError):
            module.load_compat(path)

    def test_rejects_a_branch_url(self) -> None:
        path = self.write(
            {
                "entries": [
                    {
                        "name": "geosite-cn",
                        "url": "https://raw.githubusercontent.com/owner/repo/sing/cn.srs",
                    }
                ]
            }
        )
        with self.assertRaises(module.CatalogError):
            module.load_compat(path)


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


class CatalogCheckTest(unittest.TestCase):
    def catalog_text(self, total: int = check.EXPECTED_CATALOG_ENTRIES) -> str:
        bett = min(total, check.EXPECTED_BETT_ENTRIES)
        lines = [
            f'{{"geoip-{index:04d}", "{check.BETT_PREFIX}sha/geo/geoip/{index:04d}.srs"}}'
            for index in range(bett)
        ]
        lines.extend(
            f'{{"compat-{index:04d}", '
            f'"https://raw.githubusercontent.com/owner/repo/{PINNED_SHA}/compat-{index:04d}.srs"}}'
            for index in range(total - bett)
        )
        return "\n".join(lines)

    def catalog_file(self, total: int = check.EXPECTED_CATALOG_ENTRIES) -> Path:
        handle = tempfile.NamedTemporaryFile("w", suffix=".h", delete=False, encoding="utf-8")
        with handle:
            handle.write(self.catalog_text(total))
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
                self.assertEqual(check.main(["--assets", str(root)]), 0)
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
                check.main(["--assets", str(root)])


if __name__ == "__main__":
    unittest.main()
