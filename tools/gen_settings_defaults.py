#!/usr/bin/env python3
"""Generate the shared Go settings table from SettingsRegistry.kt.

The Go config builder reads a subset of the settings document rows. Its table
(`generatedConfigSettingDefinitions` in settings_defaults_table.go) is the
single-source counterpart of the Kotlin SettingsRegistry entries the builder
consumes: kind, default and validator all come from Kotlin, so the two sides
cannot silently carry different defaults. Android-only rows (keys that are not
SettingsRegistry members) stay hand-written in settings_defaults.go.

The key subset is listed in SHARED_SETTING_KEYS below: it is the settings the
config builder actually reads, not every registry key. A key listed here must
exist in SettingsRegistry.kt; an unrecognized default or validator fails the
generator instead of emitting a different table.

Usage:
    python tools/gen_settings_defaults.py           # write settings_defaults_table.go
    python tools/gen_settings_defaults.py --check   # verify the generated file matches
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
REGISTRY = ROOT / "app/src/main/java/io/nekohasekai/sagernet/database/SettingsRegistry.kt"
OUTPUT = ROOT / "buildScript/core-patch/core/mobile/settings_defaults_table.go"

# The SettingsRegistry rows configBuild reads, in the table order the hand-written
# slice used before the table moved to this generated file. Keep this list in sync
# with the rows `settings_defaults.go`'s value helpers request.
SHARED_SETTING_KEYS = [
    "log_level", "enable_ntp", "ntp_server_address", "ntp_server_port", "ntp_interval",
    "ntp_outbound", "skip_cert", "use_mozilla_certs", "inbound_address", "inbound_socks_port",
    "disable_mixed_inbound", "random_inbound_port", "inbound_auth", "inbound_user", "inbound_pass",
    "vpn_mtu", "vpn_ipv6", "vpn_tun_ipv4_cidr", "vpn_tun_ipv6_cidr",
    "disable_private_range_bypass", "vpn_private_ranges", "enable_tun_routing", "enable_warp",
    "mux_default_on", "remote_dns", "remote_dns_disable_ipv6", "direct_dns",
    "direct_dns_disable_ipv6", "core_box_underlying_dns", "dns_final_out", "enable_dns_routing",
    "fakedns", "fakeip_disable_ipv6", "dns_use_hosts", "dns_predefined_enable",
    "dns_predefined_rules", "dns_cache_capacity", "dns_query_timeout", "dns_optimistic",
    "dns_optimistic_timeout", "dns_disable_cache", "dns_disable_expire", "dns_persist_cache",
    "dns_reverse_mapping", "use_dns_object", "dns_object", "test_url", "direct_test_url",
    "outbound_domain_strategy", "domain_strategy", "ruleset_mirror", "adblock_enable",
    "current_route_id", "route_auto_update", "tls_spoof", "tls_spoof_method",
    "tls_spoof_default_on", "mux_protocol", "mux_mode", "mux_concurrency", "mux_max_connections",
    "mux_min_streams", "mux_padding", "mux_brutal", "mux_brutal_up_mbps", "mux_brutal_down_mbps",
    "fragment_default_on", "fragment_implementation", "fragment_size", "fragment_sleep",
    "tls_tricks_default_on", "utls_fingerprint", "h2_idle_timeout", "h2_keep_alive_period",
    "h2_stream_receive_window", "h2_connection_receive_window", "h2_max_concurrent_streams",
    "quic_initial_packet_size", "quic_disable_path_mtu_discovery", "warp_mode", "warp_ep",
    "warp_private_key", "warp_public_key", "warp_ifc_addrs", "warp_reserved",
    "warp_amnezia_packets", "core_box_api_port", "core_box_api_secret", "core_box_clash_api",
    "core_box_clash_listen_addr", "core_box_clash_api_secret", "core_dns_in_port", "current_group",
]


def strip_comments(text: str) -> str:
    out: list[str] = []
    i = 0
    n = len(text)
    in_str: str | None = None
    while i < n:
        c = text[i]
        if in_str is not None:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == in_str:
                in_str = None
            i += 1
            continue
        if c in ('"', "'"):
            in_str = c
            out.append(c)
            i += 1
            continue
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
            continue
        if text.startswith("/*", i):
            j = text.find("*/", i + 2)
            i = n if j < 0 else j + 2
            continue
        out.append(c)
        i += 1
    return "".join(out)


def decode_kotlin_string(raw: str) -> str:
    try:
        return json.loads('"' + raw + '"')
    except ValueError:
        return raw


def parse_constants(source: str) -> tuple[dict[str, str], dict[str, list[str]]]:
    strings: dict[str, str] = {}
    for m in re.finditer(
        r'\bval\s+([A-Z0-9_]+)\s*(?::\s*String)?\s*=\s*"((?:[^"\\]|\\.)*)"', source
    ):
        strings[m.group(1)] = decode_kotlin_string(m.group(2))
    lists: dict[str, list[str]] = {}
    for m in re.finditer(
        r'\bval\s+([A-Z0-9_]+)\s*=\s*listOf\((.*?)\)', source, re.S
    ):
        body = m.group(2)
        lists[m.group(1)] = [
            decode_kotlin_string(x.group(1))
            for x in re.finditer(r'"((?:[^"\\]|\\.)*)"', body)
        ]
    return strings, lists


def scan_balanced(text: str, start: int, open_ch: str, close_ch: str) -> int:
    depth = 0
    i = start
    in_str: str | None = None
    while i < len(text):
        c = text[i]
        if in_str is not None:
            if c == "\\":
                i += 2
                continue
            if c == in_str:
                in_str = None
            i += 1
            continue
        if c in ('"', "'"):
            in_str = c
            i += 1
            continue
        if c == open_ch:
            depth += 1
        elif c == close_ch:
            depth -= 1
            if depth == 0:
                return i
        i += 1
    raise ValueError(f"unbalanced {open_ch}{close_ch} from offset {start}")


def split_args(body: str) -> list[str]:
    parts: list[str] = []
    depth = 0
    in_str: str | None = None
    cur: list[str] = []
    i = 0
    while i < len(body):
        c = body[i]
        if in_str is not None:
            cur.append(c)
            if c == "\\" and i + 1 < len(body):
                cur.append(body[i + 1])
                i += 2
                continue
            if c == in_str:
                in_str = None
        else:
            if c in ('"', "'"):
                in_str = c
                cur.append(c)
            elif c in "([{":
                depth += 1
                cur.append(c)
            elif c in ")]}":
                depth -= 1
                cur.append(c)
            elif c == "," and depth == 0:
                parts.append("".join(cur).strip())
                cur = []
                i += 1
                continue
            else:
                cur.append(c)
        i += 1
    if "".join(cur).strip():
        parts.append("".join(cur).strip())
    return parts


KOTLIN_KIND = {
    "bool": "Bool",
    "int": "Int",
    "long": "Long",
    "string": "String",
    "oneOf": "String",
    "stringList": "StringList",
}
GO_CALL = {
    "bool": "configBoolSetting",
    "int": "configIntSetting",
    "long": "configLongSetting",
    "string": "configStringSetting",
    "oneOf": "configStringSetting",
    "stringList": "configStringListSetting",
}


def parse_default(kind: str, expr: str, strings: dict[str, str], lists: dict[str, list[str]]):
    expr = expr.strip()
    if kind == "bool":
        if expr in ("true", "false"):
            return expr == "true"
        raise ValueError(f"bool default {expr!r}")
    if kind in ("int", "long"):
        if re.fullmatch(r"-?\d+L?", expr):
            return int(expr.rstrip("L"))
        raise ValueError(f"integer default {expr!r}")
    if kind in ("string", "oneOf"):
        if expr.startswith('"') and expr.endswith('"'):
            return decode_kotlin_string(expr[1:-1])
        if expr in strings:
            return strings[expr]
        raise ValueError(f"string default {expr!r}")
    if kind == "stringList":
        if expr == "emptyList()":
            return []
        if expr in lists:
            return lists[expr]
        if expr.startswith("listOf(") and expr.endswith(")"):
            return [
                decode_kotlin_string(x.group(1))
                for x in re.finditer(r'"((?:[^"\\]|\\.)*)"', expr)
            ]
        raise ValueError(f"list default {expr!r}")
    raise ValueError(f"unknown kind {kind!r}")


def go_quote(value: str) -> str:
    return json.dumps(value, ensure_ascii=False)


def validator_go(kind: str, key: str, args: list[str], trailing: str,
                 lists: dict[str, list[str]]) -> str | None:
    if kind == "bool":
        if len(args) > 2 or trailing:
            raise ValueError(f"{key}: bool entries take no validator")
        return None
    if kind == "oneOf":
        if len(args) < 3:
            raise ValueError(f"{key}: oneOf needs a values constant")
        name = args[2].strip()
        if name not in lists:
            raise ValueError(f"{key}: unknown oneOf list {name!r}")
        return "configOneOf(" + ", ".join(go_quote(v) for v in lists[name]) + ")"
    if kind == "stringList":
        if len(args) > 2:
            raise ValueError(f"{key}: unexpected third argument {args[2]!r}")
        norm = re.sub(r"\s+", " ", trailing.strip())
        if not norm:
            return None
        if norm == "SettingValidators.isPredefinedDns(it)":
            return "configPredefinedDNS"
        if norm == "ranges -> ranges.all { SettingValidators.isPrivateRange(it) }":
            return "configAllPrivateRanges"
        raise ValueError(f"{key}: unsupported list validator {norm!r}")
    # int / long / string: a validator is the third argument or a trailing lambda.
    validator = args[2].strip() if len(args) > 2 else ""
    lam = re.sub(r"\s+", " ", trailing.strip())
    if validator and lam:
        raise ValueError(f"{key}: both third argument and trailing lambda")
    if validator:
        if validator == "SettingValidators::isPort":
            return "configPort"
        if validator == "SettingValidators::isDurationOrEmpty":
            return "configDurationOrEmpty"
        if validator == "SettingValidators::isRangeOrEmpty":
            return "configRangeOrEmpty"
        raise ValueError(f"{key}: unsupported validator reference {validator!r}")
    if not lam:
        return None
    if kind == "string":
        if lam == "it.isNotBlank()":
            return "configNonBlank"
        m = re.fullmatch(r"SettingValidators\.isCidr\(it, ipv6 = (false|true)\)", lam)
        if m:
            return f"configCIDR({m.group(1)})"
        raise ValueError(f"{key}: unsupported string validator {lam!r}")
    go_type = "int" if kind == "int" else "int64"
    m = re.fullmatch(r"it >= (-?\d+)", lam)
    if m:
        return f"func(value {go_type}) bool {{ return value >= {m.group(1)} }}"
    m = re.fullmatch(r"it in (-?\d+)\.\.(-?\d+)", lam)
    if m:
        return (
            f"func(value {go_type}) bool {{ return value >= {m.group(1)} && "
            f"value <= {m.group(2)} }}"
        )
    raise ValueError(f"{key}: unsupported {kind} validator {lam!r}")


def default_go(kind: str, value) -> str:
    if kind == "bool":
        return "true" if value else "false"
    if kind in ("int", "long"):
        return str(value)
    if kind in ("string", "oneOf"):
        return go_quote(value)
    if kind == "stringList":
        return "[]string{" + ", ".join(go_quote(v) for v in value) + "}"
    raise ValueError(kind)


def generate() -> str:
    source = strip_comments(REGISTRY.read_text(encoding="utf-8"))
    strings, lists = parse_constants(source)
    entries: list[str] = []
    for key in SHARED_SETTING_KEYS:
        m = re.search(
            r'(?<![A-Za-z0-9_])(bool|int|long|string|oneOf|stringList)\s*\(\s*"'
            + re.escape(key) + r'"',
            source,
        )
        if not m:
            raise SystemExit(f"settings key {key!r} is not declared in SettingsRegistry.kt")
        kind = m.group(1)
        open_paren = source.find("(", m.start())
        close_paren = scan_balanced(source, open_paren, "(", ")")
        args = split_args(source[open_paren + 1:close_paren])
        if not args or args[0].strip() != f'"{key}"':
            raise SystemExit(f"{key}: unexpected helper arguments {args!r}")
        rest = source[close_paren + 1:]
        trailing = ""
        stripped = rest.lstrip()
        if stripped.startswith("{"):
            brace = close_paren + 1 + (len(rest) - len(stripped))
            brace_end = scan_balanced(source, brace, "{", "}")
            trailing = source[brace + 1:brace_end]
        elif stripped.startswith(","):
            # An argument after the closing paren is not a Kotlin call shape; fail.
            raise SystemExit(f"{key}: trailing comma after call is unsupported")
        default = parse_default(kind, args[1], strings, lists)
        validator = validator_go(kind, key, args, trailing, lists)
        call = GO_CALL[kind]
        pieces = [go_quote(key), default_go(kind, default)]
        if validator is not None or kind not in ("bool",):
            pieces.append(validator if validator is not None else "nil")
        entries.append(f"\t{call}({', '.join(pieces)}),")

    lines = [
        "// Code generated by tools/gen_settings_defaults.py. DO NOT EDIT.",
        "//",
        "// The Go config-builder settings table for the SettingsRegistry rows the",
        "// builder reads: kind, default and validator all mirror SettingsRegistry.kt.",
        "// The Android-only rows that are not SettingsRegistry members stay",
        "// hand-written in settings_defaults.go. Regenerate after editing the registry",
        "// with: python tools/gen_settings_defaults.py",
        "package mobile",
        "",
        "var generatedConfigSettingDefinitions = []configSettingDefinition{",
        *entries,
        "}",
        "",
    ]
    return "\n".join(lines)


def main() -> int:
    expected = generate()
    if "--check" in sys.argv:
        actual = OUTPUT.read_text(encoding="utf-8") if OUTPUT.is_file() else ""
        if actual != expected:
            print(f"{OUTPUT} is stale: run python tools/gen_settings_defaults.py", file=sys.stderr)
            return 1
        print(f"OK: {OUTPUT.name} matches SettingsRegistry.kt ({len(SHARED_SETTING_KEYS)} entries)")
        return 0
    OUTPUT.write_bytes(expected.encode("utf-8"))
    print(f"wrote {OUTPUT} ({len(SHARED_SETTING_KEYS)} entries)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
