#!/usr/bin/env python3
"""Cross-language settings defaults contract.

`settings_contract.py` guards the generated bridge schema against
SettingsSchema.kt. It does not guard the table that actually supplies
configBuild defaults: `buildScript/core-patch/core/mobile/settings_defaults.go`.
This audit adds that missing gate:

  * SettingsRegistry.kt entry kind / default / validator category
  * settings_defaults.go + settings_defaults_table.go config*Setting definition
    kind / default / validator (the shared rows are generated from Kotlin)
  * settings_schema.go row mapping kind for direct-codec specs
  * every row the Go builder reads by literal name exists in that Go table

Only the intersection of the registry and Go defaults is compared: the Kotlin
registry intentionally carries UI-only and host-fact keys that Go never reads.
A key in both must agree on all three properties; a drift in either file fails.

Usage:
    python tools/diagnostics/settings_defaults_contract.py [--self-test]
Exit code 0 when every shared key agrees, 1 otherwise.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
REGISTRY = Path("app/src/main/java/io/nekohasekai/sagernet/database/SettingsRegistry.kt")
DEFAULTS = Path("buildScript/core-patch/core/mobile/settings_defaults.go")
GENERATED_TABLE = Path("buildScript/core-patch/core/mobile/settings_defaults_table.go")
GO_MOBILE_DIR = Path("buildScript/core-patch/core/mobile")
SCHEMA = Path("buildScript/core-patch/core/mobile/settings_schema.go")

CONST_RE = re.compile(
    r'(?m)^\s*(?:const val|@JvmField val)\s+([A-Z0-9_]+)\s*(?::\s*\w+)?\s*=\s*(.+)$')
PRIVATE_RANGES_RE = re.compile(r'val DEFAULT_PRIVATE_RANGES = listOf\((.*?)\)\n', re.S)
# One level of nested parentheses covers listOf(...), lambdas and validator
# calls; the outer call's closing paren ends the entry.
KT_ENTRY_RE = re.compile(
    r'(?m)^\s*(?:@JvmField\s+)?val\s+\w+\s*=\s*'
    r'(bool|int|long|string|oneOf|stringList)\(\s*"([A-Za-z0-9_]+)"\s*,\s*'
    r'((?:[^()]|\([^()]*\))*)\)', re.S)
GO_ENTRY_RE = re.compile(
    r'config(Bool|Int|Long|String|StringList)Setting\(\s*"([A-Za-z0-9_]+)"\s*,\s*'
    r'((?:[^()]|\([^()]*\))*)\)', re.S)
SCHEMA_SPEC_RE = re.compile(
    r'\{bridgeKey:\s*"([^"]+)",\s*kind:\s*kind(\w+),[\s\S]*?'
    r'codec:\s*codec(\w+),\s*rowKeys:\s*\[\]string\{([^}]*)\}\}', re.S)
KIND_TO_GO = {
    "bool": "Bool", "int": "Int", "long": "Long",
    "string": "String", "oneOf": "String", "stringList": "StringList",
}
SCHEMA_KIND_TO_GO = {
    "Bool": "Bool", "Int": "Int", "Text": "String", "List": "StringList",
    "Long": "Long",
}
GO_USE_RE = re.compile(
    r'configSetting(?:Bool|Int|Long|String|StringList)Value\(\s*\w+\s*,\s*"([A-Za-z0-9_]+)"'
)


def go_used_keys(root: Path) -> set[str]:
    directory = root / GO_MOBILE_DIR
    if not directory.is_dir():
        return set()
    used: set[str] = set()
    for path in sorted(directory.glob("*.go")):
        if path.name.endswith("_test.go"):
            continue
        used.update(GO_USE_RE.findall(path.read_text(encoding="utf-8")))
    return used


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def decode_string(raw: str) -> str:
    try:
        return json.loads('"' + raw + '"')
    except (ValueError, TypeError):
        return raw


def split_top_level(body: str) -> tuple[str, str]:
    """Split `default, validator` without cutting inside a nested call."""
    depth = 0
    in_string: str | None = None
    escaped = False
    for index, char in enumerate(body):
        if in_string:
            if escaped:
                escaped = False
            elif char == "\\":
                escaped = True
            elif char == in_string:
                in_string = None
            continue
        if char in "'\"":
            in_string = char
        elif char in "([{":
            depth += 1
        elif char in ")]}":
            depth -= 1
        elif char == "," and depth == 0:
            return body[:index].strip(), body[index + 1:].strip()
    return body.strip(), ""


def parse_list(expr: str) -> list[str] | None:
    expr = expr.strip()
    if expr.startswith("emptyList"):
        return []
    if expr.startswith("listOf(") and expr.endswith(")"):
        inner = expr[len("listOf("):-1]
    elif expr.startswith("[]string{") and expr.endswith("}"):
        inner = expr[len("[]string{"):-1]
    else:
        return None
    return [decode_string(m.group(1)) for m in
            re.finditer(r'"((?:[^"\\]|\\.)*)"', inner)]


def parse_default(expr: str, consts: dict[str, str]) -> object:
    expr = expr.strip()
    if expr.startswith('"""') and expr.endswith('"""'):
        return expr[3:-3]
    if expr.startswith("`") and expr.endswith("`"):
        return expr[1:-1]
    if expr.startswith('"') and expr.endswith('"'):
        return decode_string(expr[1:-1])
    if expr.startswith("listOf(") or expr.startswith("[]string{") or expr.startswith("emptyList"):
        return parse_list(expr)
    if expr in ("true", "false"):
        return expr == "true"
    if re.fullmatch(r"-?\d+L?", expr):
        return int(expr.rstrip("L"))
    if expr in consts:
        return parse_default(consts[expr], {})
    return "<" + expr + ">"


def validator_category(kind: str, rest: str) -> str:
    if kind in ("bool", "Bool"):
        return "none"
    if kind in ("oneOf",):
        return "oneOf"
    rest = rest.strip()
    if not rest or rest == "nil":
        return "none"
    if "configOneOf" in rest:
        return "oneOf"
    return "validated"


def parse_kotlin(text: str) -> dict[str, tuple[str, object, str]]:
    consts: dict[str, str] = {}
    for match in CONST_RE.finditer(text):
        consts[match.group(1)] = match.group(2).strip()
    private = PRIVATE_RANGES_RE.search(text)
    if private:
        consts["DEFAULT_PRIVATE_RANGES"] = "listOf(" + private.group(1) + ")"

    entries: dict[str, tuple[str, object, str]] = {}
    for match in KT_ENTRY_RE.finditer(text):
        kind, key, body = match.groups()
        default_expr, rest = split_top_level(body)
        # A trailing validation lambda sits after the call's closing paren
        # (`int("vpn_mtu", 9000) { ... }`); include it in the validator view.
        line_end = text.find("\n", match.end())
        tail = text[match.end():line_end if line_end >= 0 else len(text)]
        if tail.lstrip().startswith("{"):
            rest = (rest + " " + tail.lstrip()).strip()
        entries[key] = (kind, parse_default(default_expr, consts),
                        validator_category(kind, rest))
    return entries


def parse_go(text: str) -> dict[str, tuple[str, object, str]]:
    entries: dict[str, tuple[str, object, str]] = {}
    for match in GO_ENTRY_RE.finditer(text):
        kind, key, body = match.groups()
        default_expr, rest = split_top_level(body)
        entries[key] = (kind, parse_default(default_expr, {}),
                        validator_category(kind, rest))
    return entries


def schema_direct_kinds(text: str) -> dict[str, str]:
    kinds: dict[str, str] = {}
    for match in SCHEMA_SPEC_RE.finditer(text):
        _, schema_kind, codec, rows = match.groups()
        if codec not in ("Direct", "ListDefault"):
            continue
        go_kind = SCHEMA_KIND_TO_GO.get(schema_kind)
        if go_kind is None:
            continue
        for row in re.findall(r'"([^"]+)"', rows):
            kinds.setdefault(row, go_kind)
    return kinds


def audit(root: Path) -> tuple[list[str], dict[str, int]]:
    problems: list[str] = []
    paths = {name: root / rel for name, rel in
             (("registry", REGISTRY), ("defaults", DEFAULTS),
              ("generated", GENERATED_TABLE), ("schema", SCHEMA))}
    missing = [name for name, path in paths.items() if not path.is_file()]
    if missing:
        return [f"settings defaults contract inputs missing: {missing}"], {}

    registry = parse_kotlin(read(paths["registry"]))
    defaults = {
        **parse_go(read(paths["generated"])),
        **parse_go(read(paths["defaults"])),
    }
    schema_kinds = schema_direct_kinds(read(paths["schema"]))
    if not registry or not defaults or not schema_kinds:
        return ["one of registry/defaults/schema parsed empty; fix the parser, "
                "do not read this as a pass"], {}

    overlap = sorted(set(registry) & set(defaults))
    if not overlap:
        problems.append("SettingsRegistry and settings_defaults.go have no shared key")
    for key in overlap:
        kt_kind, kt_default, kt_validator = registry[key]
        go_kind, go_default, go_validator = defaults[key]
        if KIND_TO_GO[kt_kind] != go_kind:
            problems.append(
                f"{key}: kind {kt_kind} != settings_defaults.go {go_kind}")
        if kt_default != go_default:
            problems.append(
                f"{key}: default {kt_default!r} != settings_defaults.go {go_default!r}")
        if kt_validator != go_validator:
            problems.append(
                f"{key}: validator {kt_validator} != settings_defaults.go {go_validator}")

    used = go_used_keys(root)
    missing_definitions = sorted(used - set(defaults))
    if missing_definitions:
        problems.append(
            "Go reads settings rows missing from its defaults table: "
            + ", ".join(missing_definitions))

    schema_overlap = sorted(set(schema_kinds) & set(defaults))
    if not schema_overlap:
        problems.append("settings_schema.go direct rows have no settings_defaults.go counterpart")
    for key in schema_overlap:
        if schema_kinds[key] != defaults[key][0]:
            problems.append(
                f"{key}: settings_schema.go kind {schema_kinds[key]} != "
                f"settings_defaults.go {defaults[key][0]}")

    stats = {
        "registry": len(registry),
        "defaults": len(defaults),
        "overlap": len(overlap),
        "used": len(used),
        "schema_rows": len(schema_kinds),
        "schema_overlap": len(schema_overlap),
    }
    return problems, stats


def _self_test() -> int:
    """Fixture-driven proof that a default or schema kind drift is caught."""
    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix="flrone-settings-defaults-") as tmp:
        root = Path(tmp)
        registry_path = root / REGISTRY
        registry_path.parent.mkdir(parents=True, exist_ok=True)
        registry_path.write_text(
            "object SettingsRegistry {\n"
            "  const val LOOPBACK_ADDRESS = \"127.0.0.1\"\n"
            "  @JvmField val A = bool(\"a_enabled\", false)\n"
            "  @JvmField val B = int(\"b_port\", 7890) { it in 1..9999 }\n"
            "  @JvmField val C = string(\"c_addr\", LOOPBACK_ADDRESS) { it.isNotBlank() }\n"
            "}\n", encoding="utf-8")
        defaults_path = root / DEFAULTS
        defaults_path.parent.mkdir(parents=True, exist_ok=True)
        defaults_path.write_text(
            "var androidOnlyConfigSettingDefinitions = []configSettingDefinition{\n"
            "  configBoolSetting(\"a_enabled\", false),\n"
            "  configIntSetting(\"b_port\", 7890, func(value int) bool { return value > 0 }),\n"
            "  configStringSetting(\"c_addr\", \"127.0.0.1\", configNonBlank),\n"
            "}\n", encoding="utf-8")
        generated_path = root / GENERATED_TABLE
        generated_path.write_text(
            "var generatedConfigSettingDefinitions = []configSettingDefinition{}\n",
            encoding="utf-8")
        schema_path = root / SCHEMA
        schema_path.parent.mkdir(parents=True, exist_ok=True)
        schema_path.write_text(
            "var settingSpecs = []settingSpec{\n"
            "  {bridgeKey: \"aEnabled\", kind: kindBool, apply: 1, autoRestartable: true, "
            "codec: codecDirect, rowKeys: []string{\"a_enabled\"}},\n"
            "  {bridgeKey: \"bPort\", kind: kindInt, apply: 1, autoRestartable: true, "
            "codec: codecDirect, rowKeys: []string{\"b_port\"}},\n"
            "}\n", encoding="utf-8")

        problems, stats = audit(root)
        if problems or stats.get("overlap") != 3:
            failures.append(f"valid fixture failed: {problems} stats={stats}")

        go_text = defaults_path.read_text(encoding="utf-8")
        defaults_path.write_text(go_text.replace('"a_enabled", false', '"a_enabled", true'), encoding="utf-8")
        problems, _ = audit(root)
        if not any("a_enabled" in p and "default" in p for p in problems):
            failures.append("Go default drift was not detected")
        defaults_path.write_text(go_text, encoding="utf-8")

        schema_text = schema_path.read_text(encoding="utf-8")
        schema_path.write_text(schema_text.replace("kind: kindBool", "kind: kindText"), encoding="utf-8")
        problems, _ = audit(root)
        if not any("settings_schema.go kind" in p for p in problems):
            failures.append("schema kind drift was not detected")
        schema_path.write_text(schema_text, encoding="utf-8")

        registry_path.write_text(
            "object SettingsRegistry {\n"
            "  const val LOOPBACK_ADDRESS = \"127.0.0.1\"\n"
            "}\n", encoding="utf-8")
        problems, _ = audit(root)
        if not any("no shared key" in p or "parsed empty" in p for p in problems):
            failures.append("empty registry intersection was not detected")

        # A missing generated table must fail closed, not look like a clean tree.
        generated_path.unlink()
        problems, _ = audit(root)
        if not any("generated" in p and "missing" in p for p in problems):
            failures.append("missing generated table was not rejected")

    if failures:
        for failure in failures:
            print(f"FAIL: settings_defaults_contract self-test: {failure}", file=sys.stderr)
        return 1
    print("settings_defaults_contract self-test: kind/default/validator and schema kind drift detected")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--self-test", action="store_true",
                        help="run fixture drift checks and exit")
    args = parser.parse_args()
    if args.self_test:
        return _self_test()

    problems, stats = audit(ROOT)
    if stats:
        print(
            f"registry entries: {stats['registry']}   Go defaults: {stats['defaults']}   "
            f"shared keys: {stats['overlap']}   "
            f"schema direct rows: {stats['schema_rows']} / matched {stats['schema_overlap']}"
        )
    if problems:
        for problem in problems:
            print(f"::error::{problem}")
        return 1
    print("settings defaults contract OK: shared registry/Go defaults and schema rows agree")
    return 0


if __name__ == "__main__":
    sys.exit(main())
