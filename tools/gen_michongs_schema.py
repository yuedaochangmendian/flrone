#!/usr/bin/env python3
"""Generate the Flrone MiChongs/xiaoba kernel configuration schema asset.

The Flrone JSON editor loads assets/schema/sing-box.json (see
flutter/lib/ui/json/engine/schema_store.dart); that single asset must describe
the kernel Flrone ships: github.com/MiChongs/sing-box
v1.15.0-alpha.16-xiaobaf14g.2 (throneproj alpha.16 base + MiChongs REALITY /
XHTTP / VLESS-encryption, with anyx/quicx/nowhere/smart/easytier and the
masque/openvpn/openconnect/tailscale/wireguard endpoints).

Base
----
`make schema` in the fork runs:

    go run --tags "$(cat release/DEFAULT_BUILD_TAGS_OTHERS)" \
        ./cmd/sing-box schema -o docs/schema.json

Pass that document as --base. Every container variant the script writes comes
from the kernel registry walk; the script never invents a protocol. Two
generator gaps are compensated:

  * xhttp - option.V2RayTransportOptions.DescribeSchema hard-codes the five
    classic variants and ignores option.RegisterV2RayTransportOptions, so the
    generated schema never contains xhttp even with with_xhttp. The variant and
    its V2RayXHTTPOptions / XHTTPRange / V2RayXHTTPXmuxOptions /
    V2RayXHTTPDownloadOptions $defs are added from option/v2rayxhttp.go.
  * auto-selector - the fork port adds option.AutoSelectorOutboundOptions but
    its include/registry.go registration is pending (t16). Generate the base
    with that one line applied (a go build -overlay) and the registry walk
    emits the variant itself; this script refuses a base without it unless
    --allow-missing-auto-selector is passed, so a stale base cannot ship.

mKCP is NOT compensated: the fork has no V2RayKCPOptions / mkcp transport (its
README claim is stale), so kcp/mkcp must stay absent and is asserted absent.

Future-only contract: the sbextend kernel is retired. juicity, mieru and
trusttunnel must not appear anywhere, and wireguard/masque/openvpn/openconnect
must not appear as outbounds (they are endpoints in this kernel: wireguard,
tailscale, easytier, masque-client/server, openvpn-client/server, openconnect).
CHANGELOG release history is intentionally not touched.

The MiChongs docs-site examples 01-minimal .. 08-chain are validated against
the generated asset with a built-in JSON-Schema subset validator (no
third-party dependency).

Usage:

    python tools/gen_michongs_schema.py \
        --base build/schema/xiaoba-schema.json \
        --examples E:/hu/Temp/kernel-port/michongs-xiaoba/docs-site/src/examples \
        --out flutter/assets/schema/sing-box.michongs.json \
        --runtime flutter/assets/schema/sing-box.json \
        --mirror app/src/main/assets/schema/sing-box.michongs.json \
        --report flutter/assets/schema/sing-box.michongs.report.json

The base is the kernel checkout's docs/schema.json copied to the gitignored local
base path build/schema/xiaoba-schema.json (the same pattern the retired sbextend
base used), so the committed report names a repo-stable path.

app/src/main/assets/ is gitignored; flutter/assets/schema/ is tracked and ships
inside the Flutter AAR, so the tracked michongs asset and the runtime copy are
written with identical bytes.
"""

import argparse
import copy
import json
import os
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

UINT32 = {"type": "integer", "minimum": 0, "maximum": 4294967295}
XHTTP_RANGE = {"anyOf": [{"type": "integer"}, {"type": "string", "pattern": "^-?[0-9]+(-[0-9]+)?$"}]}
XHTTP_FIELDS = [
    ("host", {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}]}),
    ("path", {"type": "string"}),
    ("mode", {"type": "string", "enum": ["auto", "packet-up", "stream-up", "stream-one"]}),
    ("headers", {"$ref": "#/$defs/HTTPHeader"}),
    ("x_padding_bytes", {"$ref": "#/$defs/XHTTPRange"}),
    ("x_padding_obfs_mode", {"type": "boolean"}),
    ("x_padding_key", {"type": "string"}),
    ("x_padding_header", {"type": "string"}),
    ("x_padding_placement", {"type": "string"}),
    ("x_padding_method", {"type": "string"}),
    ("uplink_http_method", {"type": "string"}),
    ("session_placement", {"type": "string"}),
    ("session_key", {"type": "string"}),
    ("session_id_table", {"type": "string"}),
    ("session_id_length", {"$ref": "#/$defs/XHTTPRange"}),
    ("seq_placement", {"type": "string"}),
    ("seq_key", {"type": "string"}),
    ("uplink_data_placement", {"type": "string"}),
    ("uplink_data_key", {"type": "string"}),
    ("uplink_chunk_size", {"$ref": "#/$defs/XHTTPRange"}),
    ("no_grpc_header", {"type": "boolean"}),
    ("no_sse_header", {"type": "boolean"}),
    ("sc_max_each_post_bytes", {"$ref": "#/$defs/XHTTPRange"}),
    ("sc_min_posts_interval_ms", {"$ref": "#/$defs/XHTTPRange"}),
    ("sc_max_buffered_posts", {"type": "integer"}),
    ("sc_stream_up_server_secs", {"$ref": "#/$defs/XHTTPRange"}),
    ("server_max_header_bytes", {"type": "integer"}),
    ("xmux", {"$ref": "#/$defs/V2RayXHTTPXmuxOptions"}),
    ("download_settings", {"$ref": "#/$defs/V2RayXHTTPDownloadOptions"}),
    ("user_agent", {"type": "string"}),
    ("quic_congestion", {"type": "string"}),
    ("quic_up", {"type": "integer", "minimum": 0}),
]
XMUX_FIELDS = [
    ("max_concurrency", {"$ref": "#/$defs/XHTTPRange"}),
    ("max_connections", {"$ref": "#/$defs/XHTTPRange"}),
    ("c_max_reuse_times", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_max_request_times", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_max_reusable_secs", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_keep_alive_period", {"type": "integer"}),
]

TOP_LEVEL = [
    "log", "dns", "ntp", "certificate", "certificate_providers",
    "http_clients", "network_namespaces", "endpoints", "inbounds",
    "outbounds", "providers", "route", "services", "experimental",
]
OUTBOUNDS = [
    "anytls", "anyx", "auto-selector", "block", "bridge", "direct", "http",
    "hysteria", "hysteria2", "loadbalance", "naive", "nested", "nowhere", "pass",
    "quicx", "selector", "shadowsocks", "shadowtls", "smart", "smart-loadbalance",
    "smart-region", "snell", "socks", "ssh", "tailcat", "tor", "trojan", "tuic",
    "urltest", "vless", "vmess",
]
INBOUNDS = [
    "anytls", "anyx", "cloudflared", "direct", "ebpf", "http", "hysteria",
    "hysteria2", "mixed", "naive", "nowhere", "nowhere-egress", "quicx",
    "redirect", "shadowsocks", "shadowtls", "snell", "socks", "tailcat", "tproxy",
    "trojan", "tuic", "tun", "vless", "vmess",
]
ENDPOINTS = [
    "easytier", "masque-client", "masque-server", "openconnect",
    "openvpn-client", "openvpn-server", "tailscale", "wireguard",
]
SERVICES = [
    "api", "ccm", "derp", "hysteria-realm", "ocm", "oom-killer",
    "resolved", "ssm-api", "usbip-client", "usbip-server",
]
DNS_SERVERS = [
    "dhcp", "easytier", "fakeip", "group", "h3", "hosts", "https", "local",
    "mdns", "openconnect", "openvpn", "quic", "resolved", "tailscale", "tcp",
    "tls", "udp",
]
FORBIDDEN_OUTBOUNDS = ["juicity", "mieru", "trusttunnel", "wireguard", "masque", "openvpn", "openconnect"]
FORBIDDEN_EVERYWHERE = ["juicity", "mieru", "trusttunnel"]
REQUIRED_TRANSPORTS = ["http", "ws", "quic", "grpc", "httpupgrade", "xhttp"]
BASE_NOTE = (
    "go run --tags <release/DEFAULT_BUILD_TAGS_OTHERS> ./cmd/sing-box schema "
    "inside the published module github.com/yuedaochangmendian/sbextend "
    "v1.15.0-alpha.16-xiaobaf14g.2-flrone.1 (t16; tree e0721650 + "
    "group.RegisterAutoSelector), so the auto-selector variant comes from the "
    "registry walk and no overlay is involved"
)
FORBIDDEN_TRANSPORTS = ["mkcp", "kcp"]
REQUIRED_DEFS = [
    "AutoSelectorPassiveOptions", "AutoSelectorWarmEntry", "SmartOptions",
    "SmartBalanceOptions", "SmartLightGBMOptions", "SmartCollectorOptions",
    "SmartRegionOptions", "EasyTierProxyNetworkOptions", "AnyXEncryptionOptions",
    "OpenVPNRemoteOptions", "OpenConnectTLSOptions", "WireGuardPeer", "Rule",
    "DNSRule", "RouteOptions", "DNS", "ExperimentalOptions", "Provider",
    "Service", "Endpoint", "Outbound", "Inbound", "V2RayTransport",
    "V2RayXHTTPOptions", "V2RayXHTTPXmuxOptions", "V2RayXHTTPDownloadOptions",
    "XHTTPRange", "HTTPHeader",
]
REQUIRED_DEF_PROPS = {
    "OutboundRealityOptions": ["key_share", "mldsa65_verify", "version"],
    "InboundRealityOptions": ["mldsa65_seed", "key_share", "fallback"],
    "InboundRealityFallbackOptions": ["enabled", "server", "server_port"],
}
REQUIRED_VARIANT_PROPS = {
    "Outbound": {"vless": ["encryption"]},
    "Inbound": {"vless": ["decryption"]},
}


def repo_relative(path):
    resolved = Path(path).resolve()
    try:
        return resolved.relative_to(ROOT).as_posix()
    except ValueError:
        return str(resolved)


def load_json(path):
    with open(path, "r", encoding="utf-8") as handle:
        return json.load(handle)


def save_json(path, data):
    directory = os.path.dirname(os.path.abspath(path))
    if directory and not os.path.isdir(directory):
        os.makedirs(directory, exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as handle:
        json.dump(data, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


def type_consts(container):
    result = []

    def walk(node):
        for branch in (node or {}).get("oneOf", []) or (node or {}).get("anyOf", []):
            const = branch.get("properties", {}).get("type", {}).get("const")
            if const:
                if const not in result:
                    result.append(const)
            else:
                walk(branch)

    walk(container)
    return result


def find_variant(container, const):
    for branch in (container or {}).get("oneOf", []) or (container or {}).get("anyOf", []):
        if branch.get("properties", {}).get("type", {}).get("const") == const:
            return branch
        nested = find_variant(branch, const)
        if nested is not None:
            return nested
    return None


def build_xhttp_defs(defs):
    xhttp_props = {name: copy.deepcopy(schema) for name, schema in XHTTP_FIELDS}
    xmux = {
        "type": "object",
        "properties": {name: copy.deepcopy(schema) for name, schema in XMUX_FIELDS},
        "additionalProperties": False,
    }
    server_options = defs.get("ServerOptions", {}).get("properties", {})
    if "server" not in server_options or "server_port" not in server_options:
        raise SystemExit("base schema lacks ServerOptions.server/server_port")
    dl = {"enabled": {"type": "boolean"}}
    for key in ("server", "server_port"):
        dl[key] = copy.deepcopy(server_options[key])
    dl["tls"] = {"$ref": "#/$defs/OutboundTLSOptions"}
    for name, schema in defs.get("DialerOptions", {}).get("properties", {}).items():
        dl.setdefault(name, copy.deepcopy(schema))
    for name, schema in xhttp_props.items():
        dl.setdefault(name, copy.deepcopy(schema))
    new_defs = {
        "XHTTPRange": copy.deepcopy(XHTTP_RANGE),
        "V2RayXHTTPXmuxOptions": xmux,
        "V2RayXHTTPOptions": {
            "type": "object",
            "properties": {name: copy.deepcopy(schema) for name, schema in xhttp_props.items()},
            "additionalProperties": False,
        },
        "V2RayXHTTPDownloadOptions": {"type": "object", "properties": dl, "additionalProperties": False},
    }
    return new_defs, xhttp_props


def inject_xhttp(defs):
    changes = []
    new_defs, xhttp_props = build_xhttp_defs(defs)
    for name, schema in new_defs.items():
        if name in defs:
            raise SystemExit("base schema already has $defs/" + name + "; the kernel generator now emits it - remove the injection")
        defs[name] = copy.deepcopy(schema)
        changes.append("$defs/" + name + " (new)")
    transport = defs.get("V2RayTransport")
    if transport is None:
        raise SystemExit("base schema has no $defs/V2RayTransport")
    if find_variant(transport, "xhttp") is not None:
        raise SystemExit("base schema already has the xhttp transport variant; remove the injection")
    variant_props = {"type": {"const": "xhttp"}}
    for name, schema in xhttp_props.items():
        variant_props[name] = copy.deepcopy(schema)
    transport.setdefault("oneOf", []).append({
        "type": "object",
        "properties": variant_props,
        "required": ["type"],
        "additionalProperties": False,
    })
    changes.append("$defs/V2RayTransport.oneOf += {type: xhttp}")
    return changes


def relax_additional_properties(node, policy, stats):
    if policy != "allow":
        return
    if isinstance(node, dict):
        if node.get("additionalProperties") is False:
            node["additionalProperties"] = True
            stats["additionalProperties"] = stats.get("additionalProperties", 0) + 1
        if node.get("unevaluatedProperties") is False:
            node["unevaluatedProperties"] = True
            stats["unevaluatedProperties"] = stats.get("unevaluatedProperties", 0) + 1
        for value in list(node.values()):
            relax_additional_properties(value, policy, stats)
    elif isinstance(node, list):
        for value in node:
            relax_additional_properties(value, policy, stats)


def count_closed_objects(node, key):
    total = 0
    if isinstance(node, dict):
        if node.get(key) is False:
            total += 1
        for value in list(node.values()):
            total += count_closed_objects(value, key)
    elif isinstance(node, list):
        for value in node:
            total += count_closed_objects(value, key)
    return total


def resolve_ref(root, ref):
    if not ref.startswith("#/"):
        raise ValueError("unsupported reference " + ref)
    node = root
    for part in ref[2:].split("/"):
        part = part.replace("~1", "/").replace("~0", "~")
        node = node[part]
    return node


def type_ok(value, expected):
    if expected == "object":
        return isinstance(value, dict)
    if expected == "array":
        return isinstance(value, list)
    if expected == "string":
        return isinstance(value, str)
    if expected == "boolean":
        return isinstance(value, bool)
    if expected == "integer":
        return isinstance(value, int) and not isinstance(value, bool)
    if expected == "number":
        return isinstance(value, (int, float)) and not isinstance(value, bool)
    if expected == "null":
        return value is None
    return True


def validate(root, node, value, path, errors):
    if node is True or node is None:
        return True
    if node is False:
        errors.append(path + ": rejected by false schema")
        return False
    if not isinstance(node, dict):
        return True
    if "$ref" in node:
        try:
            target = resolve_ref(root, node["$ref"])
        except Exception:
            errors.append(path + ": dangling $ref " + str(node["$ref"]))
            return False
        ok = validate(root, target, value, path, errors)
        rest = {key: item for key, item in node.items() if key != "$ref"}
        if rest:
            ok = validate(root, rest, value, path, errors) and ok
        return ok
    ok = True
    if "const" in node and value != node["const"]:
        errors.append(path + ": expected " + json.dumps(node["const"]) + ", got " + json.dumps(value)[:80])
        ok = False
    if "enum" in node and value not in node["enum"]:
        errors.append(path + ": value is not in the enum")
        ok = False
    expected = node.get("type")
    if expected is not None:
        types = expected if isinstance(expected, list) else [expected]
        if not any(type_ok(value, item) for item in types):
            errors.append(path + ": expected type " + str(expected))
            return False
    if "anyOf" in node:
        if sum(1 for branch in node["anyOf"] if validate(root, branch, value, path, [])) < 1:
            errors.append(path + ": matches no anyOf branch")
            ok = False
    if "oneOf" in node:
        if sum(1 for branch in node["oneOf"] if validate(root, branch, value, path, [])) != 1:
            errors.append(path + ": does not match exactly one oneOf branch")
            ok = False
    if "allOf" in node:
        for branch in node["allOf"]:
            ok = validate(root, branch, value, path, errors) and ok
    if isinstance(value, dict):
        for name in node.get("required", []):
            if name not in value:
                errors.append(path + ": missing required key " + name)
                ok = False
        properties = node.get("properties", {})
        additional = node.get("additionalProperties", True)
        for name, item in value.items():
            if name in properties:
                ok = validate(root, properties[name], item, path + "." + name, errors) and ok
            elif additional is False:
                errors.append(path + ": unknown key " + name)
                ok = False
            elif isinstance(additional, dict):
                ok = validate(root, additional, item, path + "." + name, errors) and ok
        property_names = node.get("propertyNames")
        if isinstance(property_names, dict):
            for name in value:
                ok = validate(root, property_names, name, path + ".<key>", errors) and ok
    elif isinstance(value, list):
        items = node.get("items")
        if isinstance(items, dict):
            for index, item in enumerate(value):
                ok = validate(root, items, item, path + "[" + str(index) + "]", errors) and ok
        elif isinstance(items, list):
            for index, item in enumerate(value[:len(items)]):
                ok = validate(root, items[index], item, path + "[" + str(index) + "]", errors) and ok
    elif isinstance(value, str):
        pattern = node.get("pattern")
        if isinstance(pattern, str) and re.search(pattern, value) is None:
            errors.append(path + ": does not match pattern " + pattern)
            ok = False
    elif isinstance(value, (int, float)) and not isinstance(value, bool):
        minimum = node.get("minimum")
        if minimum is not None and value < minimum:
            errors.append(path + ": below minimum " + str(minimum))
            ok = False
        maximum = node.get("maximum")
        if maximum is not None and value > maximum:
            errors.append(path + ": above maximum " + str(maximum))
            ok = False
    return ok


def check_refs(node, root, problems, path="#"):
    if isinstance(node, dict):
        ref = node.get("$ref")
        if isinstance(ref, str):
            try:
                resolve_ref(root, ref)
            except Exception:
                problems.append("dangling $ref " + ref + " at " + path)
        for key, item in node.items():
            check_refs(item, root, problems, path + "/" + str(key))
    elif isinstance(node, list):
        for index, item in enumerate(node):
            check_refs(item, root, problems, path + "[" + str(index) + "]")


def validate_examples(schema, directory):
    results = {}
    problems = []
    documents = sorted(Path(directory).glob("*.json"))
    for document_path in documents:
        name = document_path.name
        try:
            document = load_json(document_path)
        except Exception as error:
            results[name] = "invalid"
            problems.append(name + ": not valid JSON: " + str(error))
            continue
        errors = []
        validate(schema, schema, document, "$", errors)
        if errors:
            results[name] = "invalid"
            problems.append(name + ": " + errors[0])
        else:
            results[name] = "ok"
    if not documents:
        problems.append("no example documents under " + str(directory))
    return results, problems


def verify(schema, require_auto_selector):
    problems = []
    defs = schema.get("$defs", {})
    properties = schema.get("properties", {})
    for name in TOP_LEVEL:
        if name not in properties:
            problems.append("top-level property missing: " + name)
    required_outbounds = OUTBOUNDS
    required_defs = REQUIRED_DEFS
    if not require_auto_selector:
        required_outbounds = [name for name in OUTBOUNDS if name != "auto-selector"]
        required_defs = [name for name in REQUIRED_DEFS if not name.startswith("AutoSelector")]
    expected = {
        "Outbound": required_outbounds,
        "Inbound": INBOUNDS,
        "Endpoint": ENDPOINTS,
        "Service": SERVICES,
        "DNSServer": DNS_SERVERS,
    }
    for container, required in expected.items():
        present = type_consts(defs.get(container))
        if not present:
            problems.append("missing or empty $defs/" + container)
            continue
        for name in required:
            if name not in present:
                problems.append(name + " is missing from " + container)
    outbound = set(type_consts(defs.get("Outbound")))
    for name in FORBIDDEN_OUTBOUNDS:
        if name in outbound:
            problems.append("retired outbound type present: " + name)
    for container in expected:
        present = set(type_consts(defs.get(container)))
        for name in FORBIDDEN_EVERYWHERE:
            if name in present:
                problems.append("retired protocol present in " + container + ": " + name)
    transports = type_consts(defs.get("V2RayTransport"))
    for name in REQUIRED_TRANSPORTS:
        if name not in transports:
            problems.append("transport variant missing: " + name)
    for name in FORBIDDEN_TRANSPORTS:
        if name in transports:
            problems.append("transport must stay absent: " + name)
    for name in required_defs:
        if name not in defs:
            problems.append("missing $defs/" + name)
    for name, fields in REQUIRED_DEF_PROPS.items():
        node = defs.get(name)
        if node is None:
            problems.append("missing $defs/" + name)
            continue
        for field in fields:
            if field not in node.get("properties", {}):
                problems.append("missing $defs/" + name + "." + field)
    for container, variants in REQUIRED_VARIANT_PROPS.items():
        for const, fields in variants.items():
            variant = find_variant(defs.get(container), const)
            if variant is None:
                problems.append("missing " + container + " variant type=" + const)
                continue
            for field in fields:
                if field not in variant.get("properties", {}):
                    problems.append("missing " + container + "[type=" + const + "]." + field)
    if require_auto_selector and "auto-selector" not in outbound:
        problems.append("auto-selector is missing; generate the base with the fork include registration applied (see the docstring) or pass --allow-missing-auto-selector")
    return problems


def main(argv):
    parser = argparse.ArgumentParser(description="Generate the MiChongs xiaoba schema asset")
    parser.add_argument("--base", required=True, help="kernel docs/schema.json produced by make schema")
    parser.add_argument("--out", required=True, help="committed michongs schema asset")
    parser.add_argument("--runtime", default=None, help="tracked runtime copy (assets/schema/sing-box.json)")
    parser.add_argument("--mirror", action="append", default=[], help="extra copy destination")
    parser.add_argument("--report", default=None, help="write the JSON generation report here")
    parser.add_argument("--examples", default=None, help="docs-site/src/examples directory")
    parser.add_argument("--additional-properties", choices=["allow", "strict"], default="allow")
    parser.add_argument("--allow-missing-auto-selector", action="store_true")
    args = parser.parse_args(argv)
    base = load_json(args.base)
    defs = base.get("$defs", {})
    if not defs:
        raise SystemExit("base schema has no $defs: " + args.base)
    changes = inject_xhttp(defs)
    stats = {}
    relax_additional_properties(base, args.additional_properties, stats)
    remaining_ap = count_closed_objects(base, "additionalProperties")
    remaining_unev = count_closed_objects(base, "unevaluatedProperties")
    problems = verify(base, not args.allow_missing_auto_selector)
    check_refs(base, base, problems)
    examples = {}
    if args.examples:
        examples, example_problems = validate_examples(base, args.examples)
        problems.extend(example_problems)
        documents = sorted(Path(args.examples).glob("*.json"))
        if documents:
            sample = load_json(documents[0])
            outbounds = sample.get("outbounds") if isinstance(sample, dict) else None
            if isinstance(outbounds, list) and outbounds and isinstance(outbounds[0], dict):
                negative = copy.deepcopy(sample)
                negative["outbounds"][0]["type"] = "definitely-not-a-kernel-type"
                negative_errors = []
                validate(base, base, negative, "$", negative_errors)
                if not negative_errors:
                    problems.append("negative control: the validator accepted an unknown outbound type")
    if args.additional_properties == "allow" and (remaining_ap or remaining_unev):
        problems.append("relax pass incomplete: %d additionalProperties:false / %d unevaluatedProperties:false" % (remaining_ap, remaining_unev))
    if problems:
        sys.stderr.write("SCHEMA VERIFICATION FAILED:\n")
        for problem in problems:
            sys.stderr.write("  - " + problem + "\n")
        return 1
    targets = [args.out]
    if args.runtime:
        targets.append(args.runtime)
    targets.extend(args.mirror)
    for target in targets:
        save_json(target, base)
    report = {
        "base": repo_relative(args.base),
        "base_note": BASE_NOTE,
        "kernel_schema_id": base.get("$id", ""),
        "outputs": [repo_relative(target) for target in targets],
        "defs_count": len(defs),
        "top_level_properties": sorted(base.get("properties", {}).keys()),
        "containers": {name: type_consts(defs.get(name)) for name in ("Outbound", "Inbound", "Endpoint", "Service", "DNSServer")},
        "transport_variants": type_consts(defs.get("V2RayTransport")),
        "xhttp_fields": len(XHTTP_FIELDS),
        "xhttp_xmux_fields": len(XMUX_FIELDS),
        "kcp_absent": not any(name in type_consts(defs.get("V2RayTransport")) for name in FORBIDDEN_TRANSPORTS),
        "auto_selector": "auto-selector" in type_consts(defs.get("Outbound")),
        "examples": examples,
        "additional_properties_policy": args.additional_properties,
        "additional_properties_relaxed": stats,
        "closed_objects_remaining": {"additionalProperties": remaining_ap, "unevaluatedProperties": remaining_unev},
        "fallback_patches": changes,
        "verified": True,
    }
    if args.report:
        save_json(args.report, report)
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
