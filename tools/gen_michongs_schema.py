#!/usr/bin/env python3
"""
Generate the MiChongs-specific sing-box configuration schema.

Why this exists
---------------
The Flrone Flutter app ships one JSON schema asset for its config editor
(flutter/lib/ui/json/engine/schema_store.dart -> assets/schema/sing-box.json).
That asset is the *ext* (throneproj/Throne) kernel schema. The MiChongs kernel
fork adds reality / xhttp / vless-encryption and extra protocols that the ext
schema cannot express. We must NOT touch the default ext asset, so the
michongs build carries a separate asset: sing-box.michongs.json.

How the michongs schema is produced
-----------------------------------
1. Base: the schema emitted by the MiChongs branch's own generator
   (`make schema` = `go run --tags <DEFAULT_BUILD_TAGS_OTHERS> ./cmd/sing-box schema`).
   That generator already emits the reality key_share/mldsa65_verify/version and
   mldsa65_seed/fallback options, VLESS encryption/decryption/proxy_protocol,
   TLS phantom / server_names / reject_unknown_sni / certificate_pin_sha256 /
   certificate_server_name and the new dialer fields (tcp_keep_alive_count,
   udp_gso, resolve_on_detour, tcp_concurrent).
2. The one thing the generator cannot emit is the *plugin* transport `xhttp`
   (option.V2RayXHTTPOptions): V2RayTransport.DescribeSchema hard-codes the 5
   built-in transports and never consults option.V2RayTransportPluginTypes().
   This script injects it from the authoritative Go struct option/v2rayxhttp.go
   (32 top-level XHTTP fields + xmux + download_settings).
3. Every field the fork promises is asserted to exist in the base. If a future
   base drifts, the script repairs the missing property from the authoritative
   Go type captured below (FALLBACK_* tables); anything it cannot repair is a
   hard error so CI never ships an incomplete schema.

Usage
-----
    python tools/gen_michongs_schema.py \
        --base E:/hu/Temp/michongs-sb/docs/schema.json \
        --out  flutter/assets/schema/sing-box.michongs.json \
        --mirror app/src/main/assets/schema/sing-box.michongs.json \
        --report flutter/assets/schema/sing-box.michongs.report.json

The default ext asset (flutter/assets/schema/sing-box.json) is never read or
written here.
"""

import argparse
import copy
import json
import os
import sys


# ---------------------------------------------------------------------------
# Authoritative XHTTP definitions, transcribed from option/v2rayxhttp.go.
# XHTTPRange accepts an integer (1000) or a "from-to" string ("100-1000").
# ---------------------------------------------------------------------------
XHTTP_RANGE_SCHEMA = {
    "anyOf": [
        {"type": "integer"},
        {"type": "string", "pattern": "^-?[0-9]+(-[0-9]+)?$"},
    ]
}

# Ordered top-level fields of option.V2RayXHTTPOptions (32 fields).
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


# ---------------------------------------------------------------------------
# Fallback patches: exact schemas from the Go source, used only if a future
# base loses a promised field. Keys mirror generated $defs names.
# ---------------------------------------------------------------------------
FALLBACK_DEF_PROPERTIES = {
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
    "OutboundTLSOptions": {
        "certificate_pin_sha256": {"type": "string"},
        "certificate_server_name": {"type": "string"},
        "phantom": {"$ref": "#/$defs/OutboundPTLSOptions"},
    },
    "InboundTLSOptions": {
        "server_names": {"anyOf": [{"type": "string"}, {"type": "array", "items": {"type": "string"}}]},
        "reject_unknown_sni": {"type": "boolean"},
        "phantom": {"$ref": "#/$defs/InboundPTLSOptions"},
    },
    "DialerOptions": {
        "tcp_keep_alive_count": {"type": "integer"},
        "udp_gso": {"type": "boolean"},
        "resolve_on_detour": {"type": "boolean"},
        "tcp_concurrent": {"type": "boolean"},
    },
}

# Fields promised on a specific oneOf variant (by `type` const).
FALLBACK_VARIANT_PROPERTIES = {
    "Outbound": {"vless": {"encryption": {"type": "string"}}},
    "Inbound": {"vless": {
        "decryption": {"type": "string"},
        "proxy_protocol": {"type": "boolean"},
        "proxy_protocol_accept_no_header": {"type": "boolean"},
    }},
}

# Helper $defs that must exist for the fallbacks/xhttp references to resolve.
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
    "OutboundPTLSOptions": {
        "type": "object",
        "properties": {
            "enabled": {"type": "boolean"},
            "password": {"type": "string"},
            "handshake_timeout": {"$ref": "#/$defs/Duration"},
        },
        "additionalProperties": False,
    },
    "InboundPTLSOptions": {
        "type": "object",
        "properties": {
            "enabled": {"type": "boolean"},
            "handshake_timeout": {"$ref": "#/$defs/Duration"},
            "reject_unknown_sni": {"type": "boolean"},
        },
        "additionalProperties": False,
    },
}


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
    for branch in container.get("oneOf", []) or container.get("anyOf", []):
        if branch.get("properties", {}).get("type", {}).get("const") == const:
            return branch
    return None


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
    container = defs.get(def_name)
    if container is None:
        raise SystemExit("base schema is missing $defs/%s" % def_name)
    variant = find_variant(container, const)
    if variant is None:
        raise SystemExit("base schema is missing %s variant type=%s" % (def_name, const))
    target = variant.setdefault("properties", {})
    for prop, schema in properties.items():
        if prop not in target:
            target[prop] = copy.deepcopy(schema)
            patched.append("$defs/%s[type=%s].%s" % (def_name, const, prop))


def build_xhttp_defs(defs):
    """Return (new_defs, xhttp_properties) built from the Go struct."""
    xhttp_props = {name: copy.deepcopy(schema) for name, schema in XHTTP_PROPERTIES}
    xmux = {
        "type": "object",
        "properties": {name: copy.deepcopy(schema) for name, schema in XMUX_PROPERTIES},
        "additionalProperties": False,
    }
    download = {
        "type": "object",
        "properties": {},
        "additionalProperties": False,
    }
    dl = download["properties"]
    dl["enabled"] = {"type": "boolean"}
    server_options = defs.get("ServerOptions", {}).get("properties", {})
    if "server" not in server_options or "server_port" not in server_options:
        raise SystemExit("base schema lacks ServerOptions.server/server_port")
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
        "V2RayXHTTPDownloadOptions": download,
    }
    return new_defs, xhttp_props


def inject_xhttp(defs):
    """Add xhttp $defs and the V2RayTransport oneOf variant. Returns list of changes."""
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


def verify(schema):
    """Assert the finished schema contains everything the fork promises."""
    problems = []
    defs = schema.get("$defs", {})
    for name, props in FALLBACK_DEF_PROPERTIES.items():
        node = defs.get(name)
        if node is None:
            problems.append("missing $defs/%s" % name)
            continue
        have = node.get("properties", {})
        for prop in props:
            if prop not in have:
                problems.append("missing $defs/%s.%s" % (name, prop))
    for name, variants in FALLBACK_VARIANT_PROPERTIES.items():
        container = defs.get(name)
        if container is None:
            problems.append("missing $defs/%s" % name)
            continue
        for const, props in variants.items():
            variant = find_variant(container, const)
            if variant is None:
                problems.append("missing %s variant type=%s" % (name, const))
                continue
            have = variant.get("properties", {})
            for prop in props:
                if prop not in have:
                    problems.append("missing %s[type=%s].%s" % (name, const, prop))
    xhttp = defs.get("V2RayXHTTPOptions")
    if xhttp is None:
        problems.append("missing $defs/V2RayXHTTPOptions")
    else:
        hp = xhttp.get("properties", {})
        for name, _ in XHTTP_PROPERTIES:
            if name not in hp:
                problems.append("missing $defs/V2RayXHTTPOptions.%s" % name)
    if find_variant(defs.get("V2RayTransport", {}), "xhttp") is None:
        problems.append("V2RayTransport has no xhttp variant")
    if "XHTTPRange" not in defs:
        problems.append("missing $defs/XHTTPRange")
    return problems


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True, help="MiChongs docs/schema.json")
    parser.add_argument("--out", required=True, help="output michongs schema asset")
    parser.add_argument("--mirror", action="append", default=[], help="extra copy destination(s)")
    parser.add_argument("--report", default=None, help="write a JSON generation report here")
    args = parser.parse_args(argv)

    base = load_json(args.base)
    defs = base.get("$defs", {})
    if not defs:
        raise SystemExit("base schema has no $defs: " + args.base)

    patched = []
    for name, schema in FALLBACK_DEFS.items():
        if ensure_def(defs, name, schema):
            patched.append("$defs/%s (new)" % name)
    for name, props in FALLBACK_DEF_PROPERTIES.items():
        ensure_def_properties(defs, name, props, patched)
    for name, variants in FALLBACK_VARIANT_PROPERTIES.items():
        for const, props in variants.items():
            ensure_variant_properties(defs, name, const, props, patched)

    xhttp_changes = inject_xhttp(defs)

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
        "base": os.path.abspath(args.base),
        "outputs": [os.path.abspath(p) for p in outs],
        "defs_count": len(defs),
        "xhttp_top_level_fields": len(XHTTP_PROPERTIES),
        "xhttp_xmux_fields": len(XMUX_PROPERTIES),
        "xhttp_changes": xhttp_changes,
        "fallback_patches": patched,
        "verified": True,
    }
    if args.report:
        save_json(args.report, report)

    print(json.dumps(report, indent=2, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))