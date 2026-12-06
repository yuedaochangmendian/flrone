#!/usr/bin/env python3
"""
Generate the MiChongs/sbextend kernel configuration schema asset.

Why this exists
---------------
The Flrone Flutter editor loads one JSON schema asset
(flutter/lib/ui/json/engine/schema_store.dart -> assets/schema/sing-box.json).
That asset is the *ext* kernel (throneproj/Throne) schema. The michongs kernel
fork (github.com/yuedaochangmendian/sbextend, throneproj alpha.16 base + ported
reality/xhttp/vless-encryption + juicity + kcp, keeping systemdns/warpmasque)
needs its own schema. We must NOT touch the default ext asset, so the michongs
side carries a separate asset: sing-box.michongs.json.

How the michongs schema is produced
-----------------------------------
1. Base: the schema the sbextend fork's own generator emits
   (`make schema` == `go run --tags <DEFAULT_BUILD_TAGS_OTHERS> ./cmd/sing-box schema`).
   That base already contains everything the fork implements that the generator
   CAN express, including juicity (in+out, JuicityUser), reality
   (Inbound/OutboundRealityOptions with key_share/mldsa65/version/fallback) and
   vless encryption (out) / decryption (in).
2. Two transport families are missing from EVERY generated schema because
   option.V2RayTransportOptions.DescribeSchema hard-codes only the 5 classic
   variants (http/ws/quic/grpc/httpupgrade) and never consults the KCP options
   or the plugin transport registry. The fork nevertheless implements both, so
   we inject them here from the authoritative Go structs:
     * xhttp  (option/v2rayxhttp.go): 32 top-level fields + xmux(6) + download_settings.
     * kcp/mkcp (option/v2ray_transport.go V2RayKCPOptions): 9 fields; the fork
       accepts both the canonical type "mkcp" and the alias "kcp", so both
       union variants are added.
3. The generator asserts that every field the fork promises is present, and
   asserts the fork-unimplemented protocols (anyx/quicx/nowhere/smart*/easytier)
   stay ABSENT so the asset can never over-claim. Missing required reality/vless
   fields are repaired from the Go types (FALLBACK_*); anything unrepairable fails
   loudly so CI never ships a mismatched schema.

Usage
-----
    python tools/gen_michongs_schema.py \
        --base E:/hu/Temp/kernel-port/sbextend-schema.json \
        --out  flutter/assets/schema/sing-box.michongs.json \
        --mirror app/src/main/assets/schema/sing-box.michongs.json \
        --report flutter/assets/schema/sing-box.michongs.report.json

NOTE: app/src/main/assets/schema/ is gitignored (.gitignore), so the --mirror
output is a local build artifact, not version-controlled. The committed asset is
the flutter one. The default ext asset (flutter/assets/schema/sing-box.json) is
never read or written here.
"""

import argparse
import copy
import json
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def repo_relative(path):
    """Repo-relative POSIX path for the committed report.

    The report is checked in, so an absolute, machine-specific path would re-dirty
    it on every regeneration and publish a local directory layout. Fall back to the
    resolved path only when it is outside the repository.
    """
    resolved = Path(path).resolve()
    try:
        return resolved.relative_to(ROOT).as_posix()
    except ValueError:
        return str(resolved)


UINT32 = {"type": "integer", "minimum": 0, "maximum": 4294967295}

# ---- XHTTP (option/v2rayxhttp.go) ---------------------------------------
XHTTP_RANGE_SCHEMA = {
    "anyOf": [
        {"type": "integer"},
        {"type": "string", "pattern": "^-?[0-9]+(-[0-9]+)?$"},
    ]
}
XHTTP_PROPERTIES = [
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
XMUX_PROPERTIES = [
    ("max_concurrency", {"$ref": "#/$defs/XHTTPRange"}),
    ("max_connections", {"$ref": "#/$defs/XHTTPRange"}),
    ("c_max_reuse_times", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_max_request_times", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_max_reusable_secs", {"$ref": "#/$defs/XHTTPRange"}),
    ("h_keep_alive_period", {"type": "integer"}),
]

# ---- KCP (option/v2ray_transport.go V2RayKCPOptions) --------------------
KCP_PROPERTIES = [
    ("mtu", copy.deepcopy(UINT32)),
    ("tti", copy.deepcopy(UINT32)),
    ("uplink_capacity", copy.deepcopy(UINT32)),
    ("downlink_capacity", copy.deepcopy(UINT32)),
    ("congestion", {"type": "boolean"}),
    ("read_buffer_size", copy.deepcopy(UINT32)),
    ("write_buffer_size", copy.deepcopy(UINT32)),
    ("header_type", {"type": "string"}),
    ("seed", {"type": "string"}),
]
KCP_TRANSPORT_TYPES = ["mkcp", "kcp"]

# ---- Required fields the fork promises (repaired if a base drifts) -------
FALLBACK_DEFS = {
    "InboundRealityFallbackOptions": {
        "type": "object",
        "properties": {
            "enabled": {"type": "boolean"},
            "server": {"type": "string"},
            "server_port": {"type": "integer", "minimum": 0, "maximum": 65535},
            "timeout": {"$ref": "#/$defs/Duration"},
            "qos": {"type": "string"},
            "max_conn": {"type": "string"},
        },
        "additionalProperties": False,
    },
}
REQUIRED_DEF_PROPERTIES = {
    "OutboundRealityOptions": {
        "key_share": {"type": "string", "enum": ["hybrid", "classical"]},
        "mldsa65_verify": {"type": "string"},
        "version": {"type": "string"},
    },
    "InboundRealityOptions": {
        "mldsa65_seed": {"type": "string"},
        "key_share": {"type": "string", "enum": ["hybrid", "classical"]},
        "fallback": {"$ref": "#/$defs/InboundRealityFallbackOptions"},
    },
    "InboundRealityFallbackOptions": {
        "enabled": {"type": "boolean"},
        "server": {"type": "string"},
        "server_port": {"type": "integer", "minimum": 0, "maximum": 65535},
        "timeout": {"$ref": "#/$defs/Duration"},
        "qos": {"type": "string"},
        "max_conn": {"type": "string"},
    },
}
REQUIRED_VARIANT_PROPERTIES = {
    "Outbound": {"vless": {"encryption": {"type": "string"}}},
    "Inbound": {"vless": {"decryption": {"type": "string"}}},
}
REQUIRED_VARIANTS = [("Outbound", "juicity"), ("Inbound", "juicity")]
REQUIRED_DEFS = ["JuicityUser"]
# Protocols the fork does NOT implement; they must never appear (no over-claim).
UNIMPLEMENTED = ["anyx", "quicx", "nowhere", "easytier", "smart", "smart-loadbalance", "smart-region"]
CONTAINERS = ["Outbound", "Inbound", "Endpoint"]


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


def find_variant(container, const):
    if not isinstance(container, dict):
        return None
    for branch in container.get("oneOf", []) or container.get("anyOf", []):
        if branch.get("properties", {}).get("type", {}).get("const") == const:
            return branch
    return None


def type_consts(container):
    result = []
    for branch in (container or {}).get("oneOf", []) or (container or {}).get("anyOf", []):
        const = branch.get("properties", {}).get("type", {}).get("const")
        if const:
            result.append(const)
    return result


def ensure_def(defs, name, schema):
    if name in defs:
        return False
    defs[name] = copy.deepcopy(schema)
    return True


def ensure_def_properties(defs, name, properties, patched):
    if name not in defs:
        raise SystemExit("base schema is missing $defs/%s; cannot patch" % name)
    target = defs[name].setdefault("properties", {})
    for prop, schema in properties.items():
        if prop not in target:
            target[prop] = copy.deepcopy(schema)
            patched.append("$defs/%s.%s" % (name, prop))


def ensure_variant_properties(defs, def_name, const, properties, patched):
    variant = find_variant(defs.get(def_name), const)
    if variant is None:
        raise SystemExit("base schema is missing %s variant type=%s" % (def_name, const))
    target = variant.setdefault("properties", {})
    for prop, schema in properties.items():
        if prop not in target:
            target[prop] = copy.deepcopy(schema)
            patched.append("$defs/%s[type=%s].%s" % (def_name, const, prop))


def build_xhttp_defs(defs):
    xhttp_props = {name: copy.deepcopy(schema) for name, schema in XHTTP_PROPERTIES}
    xmux = {
        "type": "object",
        "properties": {name: copy.deepcopy(schema) for name, schema in XMUX_PROPERTIES},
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
        "XHTTPRange": copy.deepcopy(XHTTP_RANGE_SCHEMA),
        "V2RayXHTTPXmuxOptions": xmux,
        "V2RayXHTTPOptions": {
            "type": "object",
            "properties": {name: copy.deepcopy(schema) for name, schema in xhttp_props.items()},
            "additionalProperties": False,
        },
        "V2RayXHTTPDownloadOptions": {
            "type": "object",
            "properties": dl,
            "additionalProperties": False,
        },
    }
    return new_defs, xhttp_props


def inject_xhttp(defs):
    changes = []
    new_defs, xhttp_props = build_xhttp_defs(defs)
    for name, schema in new_defs.items():
        if ensure_def(defs, name, schema):
            changes.append("$defs/%s (new)" % name)
    transport = defs.get("V2RayTransport")
    if transport is None:
        raise SystemExit("base schema has no $defs/V2RayTransport")
    if find_variant(transport, "xhttp") is not None:
        return changes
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


def inject_kcp(defs):
    changes = []
    kcp_props = {name: copy.deepcopy(schema) for name, schema in KCP_PROPERTIES}
    if ensure_def(defs, "V2RayKCPOptions", {
        "type": "object",
        "properties": {name: copy.deepcopy(schema) for name, schema in kcp_props.items()},
        "additionalProperties": False,
    }):
        changes.append("$defs/V2RayKCPOptions (new)")
    transport = defs.get("V2RayTransport")
    if transport is None:
        raise SystemExit("base schema has no $defs/V2RayTransport")
    for transport_type in KCP_TRANSPORT_TYPES:
        if find_variant(transport, transport_type) is not None:
            continue
        variant_props = {"type": {"const": transport_type}}
        for name, schema in kcp_props.items():
            variant_props[name] = copy.deepcopy(schema)
        transport.setdefault("oneOf", []).append({
            "type": "object",
            "properties": variant_props,
            "required": ["type"],
            "additionalProperties": False,
        })
        changes.append("$defs/V2RayTransport.oneOf += {type: %s}" % transport_type)
    return changes


def relax_additional_properties(node, policy, stats):
    """Apply the unknown-field policy across the whole schema tree.

    policy='allow' (default): every boolean ``additionalProperties: false`` and
    ``unevaluatedProperties: false`` becomes ``true``, so configuration that carries
    a field the schema does not model is *allowed* instead of rejected. The type,
    enum, pattern, minimum/maximum and required checks for modeled fields stay intact;
    only the closed-set 'no unknown keys' rule is dropped. This keeps the editor from
    rejecting newer/upstream kernel fields the schema has not caught up with yet.
    policy='strict': leave the generated closed sets untouched.
    """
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


def verify(schema):
    problems = []
    defs = schema.get("$defs", {})
    # xhttp
    if find_variant(defs.get("V2RayTransport"), "xhttp") is None:
        problems.append("V2RayTransport has no xhttp variant")
    xhttp = defs.get("V2RayXHTTPOptions")
    if xhttp is None:
        problems.append("missing $defs/V2RayXHTTPOptions")
    else:
        for name, _ in XHTTP_PROPERTIES:
            if name not in xhttp.get("properties", {}):
                problems.append("missing $defs/V2RayXHTTPOptions.%s" % name)
    if "XHTTPRange" not in defs:
        problems.append("missing $defs/XHTTPRange")
    xmux = defs.get("V2RayXHTTPXmuxOptions")
    if xmux is None:
        problems.append("missing $defs/V2RayXHTTPXmuxOptions")
    else:
        for name, _ in XMUX_PROPERTIES:
            if name not in xmux.get("properties", {}):
                problems.append("missing $defs/V2RayXHTTPXmuxOptions.%s" % name)
    dl = defs.get("V2RayXHTTPDownloadOptions")
    if dl is None:
        problems.append("missing $defs/V2RayXHTTPDownloadOptions")
    # kcp
    kcp = defs.get("V2RayKCPOptions")
    if kcp is None:
        problems.append("missing $defs/V2RayKCPOptions")
    else:
        for name, _ in KCP_PROPERTIES:
            if name not in kcp.get("properties", {}):
                problems.append("missing $defs/V2RayKCPOptions.%s" % name)
    for transport_type in KCP_TRANSPORT_TYPES:
        if find_variant(defs.get("V2RayTransport"), transport_type) is None:
            problems.append("V2RayTransport has no %s variant" % transport_type)
    # juicity
    for def_name, const in REQUIRED_VARIANTS:
        if find_variant(defs.get(def_name), const) is None:
            problems.append("missing %s variant type=%s" % (def_name, const))
    for def_name in REQUIRED_DEFS:
        if def_name not in defs:
            problems.append("missing $defs/%s" % def_name)
    # reality / vless
    for name, props in REQUIRED_DEF_PROPERTIES.items():
        node = defs.get(name)
        if node is None:
            problems.append("missing $defs/%s" % name)
            continue
        for prop in props:
            if prop not in node.get("properties", {}):
                problems.append("missing $defs/%s.%s" % (name, prop))
    for name, variants in REQUIRED_VARIANT_PROPERTIES.items():
        for const, props in variants.items():
            variant = find_variant(defs.get(name), const)
            if variant is None:
                problems.append("missing %s variant type=%s" % (name, const))
                continue
            for prop in props:
                if prop not in variant.get("properties", {}):
                    problems.append("missing %s[type=%s].%s" % (name, const, prop))
    # no over-claim
    for container in CONTAINERS:
        present = set(type_consts(defs.get(container)))
        for name in UNIMPLEMENTED:
            if name in present:
                problems.append("unexpected protocol %s in %s (fork does not implement it)" % (name, container))
    return problems


def main(argv):
    parser = argparse.ArgumentParser(description="Generate the michongs schema asset")
    parser.add_argument("--base", required=True, help="sbextend fork docs/schema.json")
    parser.add_argument("--out", required=True, help="output michongs schema asset")
    parser.add_argument("--mirror", action="append", default=[], help="extra copy destination(s)")
    parser.add_argument("--report", default=None, help="write a JSON generation report here")
    parser.add_argument(
        "--additional-properties",
        choices=["allow", "strict"],
        default="allow",
        help="unknown-field policy: allow (default) drops additionalProperties:false so unmodeled kernel fields are accepted; strict keeps closed sets",
    )
    args = parser.parse_args(argv)
    base = load_json(args.base)
    defs = base.get("$defs", {})
    if not defs:
        raise SystemExit("base schema has no $defs: " + args.base)
    patched = []
    for name, schema in FALLBACK_DEFS.items():
        if ensure_def(defs, name, schema):
            patched.append("$defs/%s (new)" % name)
    for name, props in REQUIRED_DEF_PROPERTIES.items():
        ensure_def_properties(defs, name, props, patched)
    for name, variants in REQUIRED_VARIANT_PROPERTIES.items():
        for const, props in variants.items():
            ensure_variant_properties(defs, name, const, props, patched)
    xhttp_changes = inject_xhttp(defs)
    kcp_changes = inject_kcp(defs)
    ap_stats = {}
    relax_additional_properties(base, args.additional_properties, ap_stats)
    # After an allow pass nothing may stay closed; strict is allowed to keep closed sets.
    remaining_ap = count_closed_objects(base, "additionalProperties")
    remaining_unev = count_closed_objects(base, "unevaluatedProperties")
    if args.additional_properties == "allow" and (remaining_ap or remaining_unev):
        sys.stderr.write("relax pass incomplete: %d additionalProperties:false / %d unevaluatedProperties:false remain\n" % (remaining_ap, remaining_unev))
        return 1
    problems = verify(base)
    if problems:
        sys.stderr.write("SCHEMA VERIFICATION FAILED:\n")
        for problem in problems:
            sys.stderr.write("  - " + problem + "\n")
        return 1
    save_json(args.out, base)
    outs = [args.out]
    for mirror in args.mirror:
        save_json(mirror, base)
        outs.append(mirror)
    report = {
        "base": repo_relative(args.base),
        "outputs": [repo_relative(p) for p in outs],
        "defs_count": len(defs),
        "transport_variants": type_consts(defs.get("V2RayTransport")),
        "xhttp_top_level_fields": len(XHTTP_PROPERTIES),
        "xhttp_xmux_fields": len(XMUX_PROPERTIES),
        "kcp_fields": len(KCP_PROPERTIES),
        "xhttp_changes": xhttp_changes,
        "kcp_changes": kcp_changes,
        "additional_properties_policy": args.additional_properties,
        "additional_properties_relaxed": ap_stats,
        "closed_objects_remaining": {"additionalProperties": remaining_ap, "unevaluatedProperties": remaining_unev},
        "fallback_patches": patched,
        "verified": True,
    }
    if args.report:
        save_json(args.report, report)
    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))