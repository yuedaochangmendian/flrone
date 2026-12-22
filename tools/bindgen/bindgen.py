#!/usr/bin/env python3
"""Regenerate the self-owned kernel surface: C ABI + Go `//export` bodies + Dart FFI bindings.

The core's public surface is fixed by `tools/bindgen/surface.json` (a readable JSON
snapshot of the P3-era gomobile Java classes for `ThroneCore/mobile`). This tool reads
that frozen surface and emits the three halves of a binding layer the repository owns:

* `bridge_symbols.h` — the C ABI contract: one prototype per crossing, plus the callback
  table the Android JNI shim fills in and the Dart port plumbing.
* `bridge_calls.go`  — the Go `//export` implementations (package `mobile`, patched into
  the core tree) with real method bodies.
* `throne_ffi.dart`  — Dart `dart:ffi` bindings: raw lookups plus typed wrappers.

Architecture (dart:ffi direct, no method channel for kernel control):

    Dart ──dart:ffi──▶ C ABI (throne_*) ──▶ Go mobile package ──▶ sing-box core
      ▲                                      │
      └── ReceivePort ◀── Dart_PostCObject ──┘   (events: logs, test results)
    Kotlin ──JNI──▶ libcore.so (core.cpp) ──▶ same C ABI   (Android duties: startTun,
                                                             protect, resolverProcess)

Everything that is not a primitive or a string crosses as an `int64_t` handle (the role
`go.Seq`'s refnum played). Strings return as `char *` allocated by Go and released with
`throne_free`. Interfaces implemented by the platform (PlatformInterface, LocalDNSTransport)
cross through `throne_callbacks_t`, a table of C function pointers filled by `JNI_OnLoad` —
the bettbox pattern. The DNS cancel path is folded into `platform_request` (no object slot).
Interfaces implemented by Go (iterators, TunOptions,
InterfaceUpdateListener) are plain C ABI calls on handles. Test handlers and the log sink
cross as Dart ports.

    python3 tools/bindgen/bindgen.py --emit manifest --go-src ../throne-go/core_mobile
    python3 tools/bindgen/bindgen.py --emit all --out build/bindgen --go-src ../throne-go/core_mobile

Everything this emits is generated; edit the generator (or the templates it owns), never
the output.
"""
from __future__ import annotations

import argparse
import json
import re
import shutil
import subprocess
import sys
from dataclasses import dataclass, field, asdict
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[2]
# Frozen snapshot of the gomobile-era Java surface (P3), captured verbatim from
# gobind's generated sources into a readable JSON file; only the generator reads
# it (the runtime has no gomobile). Checked in so the idempotence gate runs
# without rebuilding gomobile.
SURFACE_JSON = REPO_ROOT / "tools" / "bindgen" / "surface.json"
JAVA_PKG = "io.throneproj.mobile"

# ---------------------------------------------------------------------------
# Who implements each bound interface decides which way the methods cross.
# ---------------------------------------------------------------------------

# Implemented in Go (newIterator wrappers, tunOptions, the interface monitor).
# Their methods are ordinary C ABI calls on handles — Dart/JNI invoke them.
GO_IMPL_INTERFACES = {
    "StringIterator", "Int32Iterator", "RoutePrefixIterator", "NetworkInterfaceIterator",
    "OutboundGroupIterator", "OutboundGroupItemIterator", "AutoSelectorMemberIterator",
    "AutoSelectorStatusIterator", "ResolvedDomainIterator", "TunOptions",
    "InterfaceUpdateListener",
}

# Implemented on the platform side and reached through the JNI callback table.
JNI_INTERFACES = {"PlatformInterface", "LocalDNSTransport"}

# Implemented on the platform side but delivered as Dart port events instead of
# synchronous callbacks (the bettbox message-port pattern).
PORT_INTERFACES = {"LogSink", "URLTestHandler", "IPTestHandler", "SpeedTestHandler"}

# Parameters that change shape on the C ABI.
DROP_PARAMS = {
    "PlatformInterface": "platform is the global bridge (throne_register_callbacks)",
    "LogSink": "logs always stream to the attached message port",
    "Func": "cancel token is rebuilt from the ExchangeContext ctx (P2b)",
}
PORT_PARAMS = {"URLTestHandler", "IPTestHandler", "SpeedTestHandler"}  # -> int64 port
# Func is dropped from the C ABI: ExchangeContext.onCancel carries only the ctx
# handle, and Go rebuilds the adapter from that handle (P2b 4-slot callback table).
JSON_PARAMS = {"StringIterator"}  # -> char * json array (Go wraps newIterator)
JNI_PTR_PARAMS: set[str] = set()  # the former Func -> void * object slot is retired (P2b)

# Runtime / lifecycle exports layered on top of the 340+25 surface.
EXTRA_EXPORTS = [
    ("throne_init_dart_api", "void", [("void *", "api")],
     "Dart_InitializeApiDL — pass NativeApi.initializeApiDLData once at startup."),
    ("throne_attach_message_port", "void", [("int64_t", "port")],
     "Receives unsolicited events (logs, ...) as JSON strings via Dart_PostCObject."),
    ("throne_detach_message_port", "int32_t", [("int64_t", "port")],
     "Detach the port passed to throne_attach_message_port: 1 when it was the "
     "attached one, 0 when a newer engine already replaced it. After a detach no "
     "event is posted until the next attach (CORE-19)."),
    ("throne_free", "void", [("char *", "p")],
     "Release a string returned by any throne_* export."),
    ("throne_last_error", "char *", [],
     "Error of the last failing throne_* call (thread-safe); empty when none. "
     "Read and clear after calls whose Java form declares `throws`."),
    ("throne_handle_release", "void", [("int64_t", "h")],
     "Drop a handle returned by a constructor or an object-returning call."),
    ("throne_handle_stats", "char *", [],
     "Live/created/released handle counters as JSON: FFI lifetime diagnostics."),
    ("throne_status_snapshot", "char *", [("int64_t", "handle")],
     'All status fields in one JSON object; creates no handle and pushes a "status" event.'),
    ("throne_invoke_action", "void", [("char *", "actionJson"), ("int64_t", "replyPort")],
     "Bettbox-style JSON action bus: unmarshal Action{id,method,data}, dispatch "
     "asynchronously and post ActionResult{id,data,code} to replyPort. "
     "The typed throne_* exports remain the handlers' implementation."),
    ("throne_run_action", "char *", [("char *", "actionJson")],
     "Synchronous action dispatch for the Kotlin host: returns an encoded "
     "ActionResult (free with throne_free). Call off the main thread."),
    ("throne_host_call", "char *", [("char *", "requestJson")],
     "JSON host bridge for stateless kernel helpers: request {\"method\",\"params\"} "
     "-> {\"ok\",\"data\"|\"error\"} (free with throne_free)."),
    # Hand-written in bridge_calls.go / throne_ffi.dart (outside gomobile's surface):
    # the heartbeat's cheap liveness probe. Declared here so prune/symbol audits
    # still see the C ABI, but the C declaration is emitted with the java_to_go
    # block (see emit_symbols) to keep the header's Instance grouping intact.
    ("throne_Instance_alive", "int32_t", [("int64_t", "handle")],
     "1 while the box behind this handle is started and not closed: the heartbeat's cheap liveness probe."),
    ("throne_start_tun", "int32_t", [("int32_t", "fd"), ("void *", "tun")],
     "Feed the VpnService fd and the TunInterface token to the kernel before Start."),
    ("throne_stop_tun", "void", [], "Stop the tun started by throne_start_tun."),
    ("throne_register_callbacks", "void", [("throne_callbacks_t *", "table")],
     "Filled by JNI_OnLoad in core.cpp; Go calls the platform through these."),
    ("throne_getAndroidVpnOptions", "char *", [("char *", "coreConfig")],
     "Tun inbound section of the core config as JSON, for VpnService.Builder "
     "(establish() → fd → throne_start_tun)."),
    ("throne_TunOptions_toJSON", "char *", [("int64_t", "options")],
     "A TunOptions handle as JSON {mtu,inet4Address[],autoRoute,dnsMode,...} — "
     "the open_tun callback reads the fields it needs to build "
     "VpnService.Builder without the gobind TunOptions type."),
]

# The Go->platform callback table (filled by the JNI shim). All object graphs cross as
# JSON so the table stays primitive/string-shaped like bettbox's.
CALLBACKS = [
    # (c name, c return, [(c type, name)], doc)
    ("protect", "void", [("void *", "tun"), ("int32_t", "fd")],
     "TunInterface.protect — VpnService.protect(fd)."),
    ("resolver_process", "const char *",
     [("void *", "tun"), ("int32_t", "protocol"), ("const char *", "source"),
      ("const char *", "target"), ("int32_t", "uid")],
     "TunInterface.resolverProcess — package name owning a connection; caller frees."),
    ("release_object", "void", [("void *", "obj")], "Release a JNI global ref."),
    # ADR 0004 P2: the single JSON duty facade. Every non-tun platform duty and
    # the local DNS transport go through it; protect/resolverProcess stay typed
    # because they are the hot tun-scoped callbacks.
    ("platform_request", "const char *",
     [("const char *", "method"), ("const char *", "payload_json")],
     "The single JSON duty facade (method + payload -> JSON string); caller frees.\n"
     "     * Every non-tun platform duty goes through here: open_tun, interface monitors,\n"
     "     * connection owner, packages, wifi, notifications, DNS."),
]


# ---------------------------------------------------------------------------
# Model
# ---------------------------------------------------------------------------


@dataclass
class Param:
    type: str
    name: str


@dataclass
class Method:
    """One member of the boundary. `native` methods cross Java -> Go; interface
    methods cross Go -> Java (a callback)."""

    name: str
    returns: str
    params: list[Param] = field(default_factory=list)
    throws: bool = False
    is_static: bool = False
    is_ctor: bool = False
    doc: str = ""


@dataclass
class Cls:
    name: str
    kind: str  # "proxy" | "interface" | "abstract"
    methods: list[Method] = field(default_factory=list)
    proxy_for: list[str] = field(default_factory=list)
    doc: str = ""


# ---------------------------------------------------------------------------
# The frozen surface snapshot (surface.json)
# ---------------------------------------------------------------------------


def load_surface() -> dict[str, Cls]:
    """Rebuild the bound classes from the frozen JSON snapshot (surface.json).

    The snapshot carries the gobind-era Java surface verbatim: same classes,
    same method/param order (gobind source order, which fixes the emission
    order of every artifact), same docs. Classes are stored name-sorted; the
    gobind runtime stubs (Seq/Universe/error) are kept for fidelity and
    dropped by classify().
    """
    data = json.loads(SURFACE_JSON.read_text(encoding="utf-8"))
    if data.get("schema") != 1:
        raise ValueError(f"unsupported surface.json schema: {data.get('schema')!r}")
    classes: dict[str, Cls] = {}
    for c in data["classes"]:
        classes[c["name"]] = Cls(
            name=c["name"],
            kind=c["kind"],
            proxy_for=list(c["proxy_for"]),
            doc=c["doc"],
            methods=[
                Method(
                    name=m["name"],
                    returns=m["returns"],
                    params=[Param(type=p["type"], name=p["name"]) for p in m["params"]],
                    throws=m["throws"],
                    is_static=m["is_static"],
                    is_ctor=m["is_ctor"],
                    doc=m["doc"],
                )
                for m in c["methods"]
            ],
        )
    return classes


# ---------------------------------------------------------------------------
# Go source index — resolves Java names to the real Go member (field vs method)
# ---------------------------------------------------------------------------


@dataclass
class GoType:
    fields: set[str] = field(default_factory=set)
    methods: set[str] = field(default_factory=set)


@dataclass
class GoIndex:
    types: dict[str, GoType] = field(default_factory=dict)
    funcs: set[str] = field(default_factory=set)


TYPE_RE = re.compile(r"^type (\w+) (struct|interface)", re.M)
FIELD_RE = re.compile(r"^\t(\w+)\s+[\w\[\]\*\.]+", re.M)
METHOD_RE_GO = re.compile(r"^func \(\w+ \*?(\w+)\) (\w+)\(", re.M)
FUNC_RE_GO = re.compile(r"^func ([A-Z]\w+)\(", re.M)


def index_go(go_src: Path) -> GoIndex:
    idx = GoIndex()
    for f in sorted(go_src.glob("*.go")):
        text = f.read_text(encoding="utf-8")
        # type bodies
        for tm in TYPE_RE.finditer(text):
            t = GoType()
            start = tm.end()
            depth = 1 if tm.group(2) == "struct" else 1
            i = text.find("{", start)
            j = i + 1
            while j < len(text) and depth:
                if text[j] == "{":
                    depth += 1
                elif text[j] == "}":
                    depth -= 1
                j += 1
            body = text[i:j]
            if tm.group(2) == "struct":
                for fm in FIELD_RE.finditer(body):
                    t.fields.add(fm.group(1))
            else:
                for fm in re.finditer(r"^\t(\w+)\(", body, re.M):
                    t.methods.add(fm.group(1))
            idx.types.setdefault(tm.group(1), GoType()).fields |= t.fields
            idx.types[tm.group(1)].methods |= t.methods
        for mm in METHOD_RE_GO.finditer(text):
            idx.types.setdefault(mm.group(1), GoType()).methods.add(mm.group(2))
        for fm in FUNC_RE_GO.finditer(text):
            idx.funcs.add(fm.group(1))
    return idx


def upper_first(s: str) -> str:
    return s[:1].upper() + s[1:] if s else s


def _ci_member(names: set[str], key: str) -> str | None:
    """Case-insensitive lookup for acronym-heavy Go names (URLTestGroup etc.)."""
    lowered = key.lower()
    for name in sorted(names):
        if name.lower() == lowered:
            return name
    return None


def resolve_member(idx: GoIndex, cls: str, java_name: str) -> tuple[str, str]:
    """Map a Java member name to ("func"|"method"|"field", goName).

    gobind names: Go method `Foo` -> Java `foo`; Go field `Foo` -> Java
    `getFoo`/`setFoo`/`isFoo`. Prefer an exact method match on the uncapitalised
    form, then fall back to the field-accessor shape, then to a
    case-insensitive match (gobind folds leading acronyms, so `URLTestGroup`
    arrives as `urlTestGroup` and must still resolve to the real Go name).
    """
    cand = upper_first(java_name)
    if cand in idx.funcs:
        return ("func", cand)
    t = idx.types.get(cls)
    if t:
        if cand in t.methods:
            return ("method", cand)
        for pref in ("get", "set", "is"):
            if java_name.startswith(pref) and len(java_name) > len(pref) \
                    and java_name[len(pref)].isupper():
                rest = java_name[len(pref):]
                if rest in t.fields:
                    return ("field", rest)
                if upper_first(rest) in t.methods:
                    return ("method", upper_first(rest))
    # Only reached when the exact spelling is absent; keep the real Go casing.
    ci = _ci_member(idx.funcs, cand)
    if ci:
        return ("func", ci)
    if t:
        ci = _ci_member(t.methods, cand)
        if ci:
            return ("method", ci)
        for pref in ("get", "set", "is"):
            if java_name.startswith(pref) and len(java_name) > len(pref) \
                    and java_name[len(pref)].isupper():
                rest = java_name[len(pref):]
                ci = _ci_member(t.fields, rest)
                if ci:
                    return ("field", ci)
                ci = _ci_member(t.methods, upper_first(rest))
                if ci:
                    return ("method", ci)
    return ("method", cand)


# ---------------------------------------------------------------------------
# Classification
# ---------------------------------------------------------------------------


def classify(classes: dict[str, Cls]) -> dict:
    classes = {n: c for n, c in classes.items() if n not in {"Seq", "Universe", "error"}}
    interfaces = {n for n, c in classes.items() if c.kind == "interface"}

    java_to_go = []
    go_to_java = []
    ctors = []
    for c in classes.values():
        for m in c.methods:
            if c.kind == "interface":
                go_to_java.append({"class": c.name, **asdict(m)})
            elif m.is_ctor or m.name.startswith("__"):
                ctors.append({"class": c.name, **asdict(m)})
            else:
                java_to_go.append({"class": c.name, **asdict(m)})

    # Split the Go->Java pool by implementer: Go-implemented interfaces come back
    # as ordinary calls on handles; the rest leave through callbacks or ports.
    call_dir, callbacks, ports = [], [], []
    for m in go_to_java:
        if m["class"] in GO_IMPL_INTERFACES:
            call_dir.append(m)
        elif m["class"] in PORT_INTERFACES:
            ports.append(m)
        else:
            callbacks.append(m)

    return {
        "package": JAVA_PKG,
        "classes": len(classes),
        "interfaces": sorted(interfaces),
        "counts": {
            "java_to_go": len(java_to_go),
            "constructors": len(ctors),
            "go_impl_calls": len(call_dir),
            "jni_callbacks": len(callbacks),
            "port_events": len(ports),
        },
        "java_to_go": java_to_go,
        "constructors": ctors,
        "go_impl_calls": call_dir,
        "jni_callbacks": callbacks,
        "port_events": ports,
    }


# ---------------------------------------------------------------------------
# Type mapping
# ---------------------------------------------------------------------------

PRIM_C = {"int": "int32_t", "long": "int64_t", "boolean": "int8_t"}


def c_type_of(java: str) -> str:
    if java == "void":
        return "void"
    if java in PRIM_C:
        return PRIM_C[java]
    # cgo exports *C.char/*C.uint8_t as mutable pointers. `const` here would
    # conflict with the declarations in cgo's generated export header.
    if java == "String":
        return "char *"
    if java == "byte[]":
        return "uint8_t *"
    return "int64_t"  # handle


def export_name(cls: str, java_name: str) -> str:
    safe = lambda s: re.sub(r"\W", "_", s)
    if java_name == "<init>":
        return f"throne_{safe(cls)}_new"
    return f"throne_{safe(cls)}_{safe(java_name)}"


class Signature:
    """A C ABI signature with the parameter adaptations applied."""

    def __init__(self, m: dict, classes: dict[str, Cls]):
        self.cls = m["class"]
        self.java_name = m["name"]
        self.is_ctor = m["name"] == "<init>"
        self.is_static = m.get("is_static", False)
        self.throws = m.get("throws", False)
        self.ret = m["returns"]
        self.symbol = export_name(self.cls, self.java_name)
        self.orig_params = list(m["params"])
        self.params: list[tuple[str, str, str]] = []  # (c type, name, java type)
        self.len_names: set[str] = set()  # synthesized byte[] length params
        self.dropped: list[str] = []
        for p in m["params"]:
            t, n = p["type"], p["name"]
            if t in DROP_PARAMS:
                self.dropped.append(t)
            elif t in PORT_PARAMS:
                self.params.append(("int64_t", n, t))
            elif t in JSON_PARAMS:
                self.params.append(("char *", n, t))
            elif t in JNI_PTR_PARAMS:
                self.params.append(("void *", n, t))
            elif t == "byte[]":
                self.params.append(("uint8_t *", n, t))
                self.params.append(("int32_t", n + "_len", "int"))
                self.len_names.add(n + "_len")
            else:
                self.params.append((c_type_of(t), n, t))

    def c_signature(self) -> str:
        ret = "int64_t" if self.is_ctor else (c_type_of(self.ret) or "void")
        params = []
        if not self.is_static and not self.is_ctor:
            params.append("int64_t handle")
        params += [f"{t} {n}" for t, n, _ in self.params]
        return f"{ret} {self.symbol}({', '.join(params) or 'void'})"


# ---------------------------------------------------------------------------
# Emitters
# ---------------------------------------------------------------------------


def emit_symbols(surface: dict) -> str:
    L = [
        "/* Code generated by tools/bindgen/bindgen.py. DO NOT EDIT. */",
        "#ifndef THRONE_BRIDGE_SYMBOLS_H",
        "#define THRONE_BRIDGE_SYMBOLS_H",
        "",
        "#include <stdint.h>",
        "",
        "#ifdef __cplusplus",
        'extern "C" {',
        "#endif",
        "",
        "/* Go->platform callback table: filled by JNI_OnLoad (core.cpp) and passed to",
        " * throne_register_callbacks. The `tun` token is the TunInterface global ref",
        " * handed to throne_start_tun. Strings returned here are freed by the Go caller. */",
        "typedef struct {",
    ]
    for name, ret, params, doc in CALLBACKS:
        if doc:
            L.append(f"    /* {doc} */")
        L.append(f"    {ret} (*{name})({', '.join(f'{t} {n}' for t, n in params) or 'void'});")
    L += [
        "} throne_callbacks_t;",
        "",
        f"/* {surface['counts']['java_to_go']} java->go crossings, "
        f"{surface['counts']['constructors']} constructors, "
        f"{surface['counts']['go_impl_calls']} go-implemented interface calls */",
        "",
    ]
    for group in ("java_to_go", "constructors", "go_impl_calls"):
        L.append(f"/* --- {group} --- */")
        for m in surface[group]:
            L.append(Signature(m, {}).c_signature() + ";")
            # The heartbeat's liveness probe is hand-written outside gomobile's
            # surface, but belongs next to Instance_start in the header (where
            # the checked-in ABI has it). Emit it here so regeneration is stable.
            if m["class"] == "Instance" and m["name"] == "start":
                L.append("int32_t throne_Instance_alive(int64_t handle);")
        L.append("")
    L.append("/* --- runtime --- */")
    for name, ret, params, doc in EXTRA_EXPORTS:
        if name == "throne_Instance_alive":
            # Already emitted with the Instance crossings above.
            continue
        if doc:
            L.append(f"/* {doc} */")
        L.append(f"{ret} {name}({', '.join(f'{t} {n}' for t, n in params) or 'void'});")
        L.append("")
    L += [
        "#ifdef __cplusplus",
        "}",
        "#endif",
        "#endif /* THRONE_BRIDGE_SYMBOLS_H */",
        "",
    ]
    return "\n".join(L)


def _go_arg(jt: str, name: str, classes: dict[str, Cls]) -> str:
    """One Go-side expression for a C parameter."""
    if jt == "String":
        return f"C.GoString({name})"
    if jt == "byte[]":
        return f"C.GoBytes(unsafe.Pointer({name}), C.int({name}_len))"
    if jt == "boolean":
        return f"{name} != 0"
    if jt == "int":
        return f"int32({name})"
    if jt == "long":
        return f"int64({name})"
    if jt in PORT_PARAMS:
        return {"URLTestHandler": "portURLTest", "IPTestHandler": "portIPTest",
                "SpeedTestHandler": "portSpeedTest"}[jt] + f"{{port: int64({name})}}"
    if jt in JSON_PARAMS:
        return f"newIterator(parseStringSlice(C.GoString({name})))"
    if jt in DROP_PARAMS:
        # PlatformInterface / LogSink / Func: supplied by the bridge runtime, not the caller.
        return {"PlatformInterface": "bridgePlatform", "LogSink": "portLogSink{}",
                "Func": f"platformCancelToken{{ctx: int64(handle)}}"}[jt]
    # Bound object: fetch from the handle table.
    # Object parameters arrive as C.int64_t; handleGet takes a Go int64.
    if jt in GO_IMPL_INTERFACES or jt in JNI_INTERFACES or jt in PORT_INTERFACES:
        return f"handleGet(int64({name})).({jt})"
    return f"handleGet(int64({name})).(*{jt})"


def _marshal(ret: str, expr: str) -> str:
    if ret == "String":
        return f"C.CString({expr})"
    if ret == "int":
        return f"C.int32_t({expr})"
    if ret == "long":
        return f"C.int64_t({expr})"
    if ret == "boolean":
        return f"cbool({expr})"
    return f"marshal_handle({expr})"


_ZERO = {"String": "nil", "int": "0", "long": "0", "boolean": "0", "void": ""}

# Crossings whose handler resolves one handle itself, so the parameter must cross
# raw: ffiMode sends 0 to mean "the running box", and a guard would turn that
# fallback into an error.
_SELF_RESOLVING_PARAMS = {
    ("throne_Mobile_startIPTest", "current"),
    ("throne_Mobile_startURLTest", "current"),
}


def _zero_stmt(sig: Signature) -> str:
    """The early return a failed handle check takes: the crossing's zero answer."""
    if sig.is_ctor:
        return "return 0"
    if sig.ret == "void":
        return "return"
    return "return " + _ZERO.get(sig.ret, "0")


def _assert_type(typ: str) -> str:
    """The type-assertion target for a bound handle (interfaces take no pointer)."""
    return typ if typ in GO_IMPL_INTERFACES else f"*{typ}"


def go_expr(idx: GoIndex, sig: Signature, classes: dict[str, Cls]) -> list[str]:
    """Body lines for one //export: unpack handles, call the Go member, marshal back."""
    cls = sig.cls
    kind, go_name = ("ctor", "") if sig.is_ctor else resolve_member(idx, cls, sig.java_name)
    zero = _zero_stmt(sig)
    guards: list[str] = []
    recv = ""
    if not sig.is_static and not sig.is_ctor:
        # F8: check the assertion and report the handle on the typed error channel.
        # The bare form panics instead, and guardExport's text then names a Go type
        # rather than the ABI handle a caller can act on.
        guards += [
            f"recv, ok := handleGet(int64(handle)).({_assert_type(cls)})",
            "if !ok || recv == nil {",
            f'\tsetErr(fmt.Errorf("{sig.symbol}: handle %d is not a live {cls}", int64(handle)))',
            f"\t{zero}",
            "}",
        ]
        recv = "recv"

    # Args follow the ORIGINAL parameter order so dropped parameters still occupy
    # their slot in the Go call (bridgePlatform / portLogSink fill it).
    args = []
    ai = 0
    for p in sig.orig_params:
        jt, n = p["type"], p["name"]
        expr = _go_arg(jt, n, classes)
        if (sig.symbol, n) in _SELF_RESOLVING_PARAMS:
            # The handler resolves this handle itself (0 means "the running box"),
            # so it must cross raw: a guard would turn that fallback into an error.
            expr = f"int64({n})"
        elif expr.startswith("handleGet(int64("):
            # F8: object parameters are checked exactly like receivers.
            local = f"_a_{n}"
            guards += [
                f"{local}, ok := handleGet(int64({n})).({_assert_type(jt)})",
                f"if !ok || {local} == nil {{",
                f'\tsetErr(fmt.Errorf("{sig.symbol}: handle %d is not a live {jt}", int64({n})))',
                f"\t{zero}",
                "}",
            ]
            expr = local
        args.append(expr)
        if jt == "byte[]":
            ai += 2  # skip the synthesized len entry
        else:
            ai += 1
    argstr = ", ".join(args)

    if sig.is_ctor:
        call = f"&{cls}{{}}" if not sig.params and not sig.dropped else f"New{cls}({argstr})"
    elif kind == "func":
        call = f"{go_name}({argstr})"
    elif kind == "field":
        obj = recv
        if sig.java_name.startswith("set"):
            return guards + [f"{obj}.{go_name} = {args[0]}"]
        return guards + [f"return {_marshal(sig.ret, f'{obj}.{go_name}')}" ]
    else:
        call = f"{recv}.{go_name}({argstr})" if recv else f"{go_name}({argstr})"

    lines = []
    # NewInstance returns (T, error) even where the Java constructor omits `throws`;
    # the running box is tracked so the speed/IP test fallbacks can reach it.
    is_instance_new = (not sig.is_ctor and kind == "func" and go_name == "NewInstance") or \
                      (sig.is_ctor and cls == "Instance")
    if is_instance_new:
        lines.append(f"v, err := {call}")
        lines.append("if err != nil { setErr(err); return 0 }")
        lines.append("registerInstance(v)")
        lines.append("return marshal_handle(v)")
        return guards + lines
    if sig.is_ctor:
        # Constructors have a C.int64_t handle return even though their Java
        # constructor entry has `returns=void`; marshal the new object explicitly.
        return guards + [f"return marshal_handle({call})"]
    if sig.throws:
        if sig.ret == "void":
            lines.append(f"if err := {call}; err != nil {{ setErr(err) }}")
        else:
            zero = _ZERO.get(sig.ret, "0")
            ret_stmt = "return " + zero if zero else "return"
            lines.append(f"v, err := {call}")
            lines.append(f"if err != nil {{ setErr(err); {ret_stmt} }}")
            lines.append(f"return {_marshal(sig.ret, 'v')}")
    else:
        if sig.ret == "void":
            lines.append(call)
        else:
            lines.append(f"return {_marshal(sig.ret, call)}")
    return guards + lines


def _c_ret_type(ret: str, is_ctor: bool) -> str:
    if is_ctor:
        return "C.int64_t"
    return {"void": "", "String": "*C.char", "int": "C.int32_t",
            "long": "C.int64_t", "boolean": "C.int8_t"}.get(ret, "C.int64_t")


def emit_go(surface: dict, idx: GoIndex, classes: dict[str, Cls]) -> str:
    L = [
        "// Code generated by tools/bindgen/bindgen.py. DO NOT EDIT.",
        "//",
        "// The Go half of the self-owned binding layer: one //export per C ABI symbol",
        "// in bridge_symbols.h. Lives in package mobile (patched into the core tree) so",
        "// the symbols land in the shared library gomobile builds.",
        "package mobile",
        "",
        "/*",
        '#include "bridge_symbols.h"',
        "#include <stdint.h>",
        "#include <stdlib.h>",
        "#if defined(_WIN32)",
        "#include <windows.h>",
        "#else",
        "#include <pthread.h>",
        "#endif",
        "",
        "// bridge_thread_token is the crossing id the typed error channel is keyed by:",
        "// the OS thread the crossing runs on. An //export body runs on its caller's",
        "// thread, so a caller that polls throne_last_error right after the call reads",
        "// the message its own call left. static: an //export file's preamble is",
        "// compiled into two C translation units, so a definition must not be extern.",
        "#if defined(_WIN32)",
        "static int64_t bridge_thread_token(void) { return (int64_t)GetCurrentThreadId(); }",
        "#else",
        "static int64_t bridge_thread_token(void) { return (int64_t)(uintptr_t)pthread_self(); }",
        "#endif",
        "*/",
        'import "C"',
        "",
        "import (",
        '\t"encoding/json"',
        '\t"fmt"',
        '\tstdlog "log"',
        '\t"reflect"',
        '\t"sync"',
        '\t"unsafe"',
        ")",
        "",
        "// --- handle table (replaces go.Seq refnums) ---",
        "",
        "const handleWarnThreshold = 4096",
        "",
        "var (",
        "\thandlesMu sync.Mutex",
        "\tnextHandle int64 = 1",
        "\thandles   = map[int64]interface{}{}",
        "\thandleCreated, handleReleased int64",
        "\thandleWarned bool",
        ")",
        "",
        "func handleNew(v interface{}) int64 {",
        "\thandlesMu.Lock()",
        "\tdefer handlesMu.Unlock()",
        "\th := nextHandle",
        "\tnextHandle++",
        "\thandles[h] = v",
        "\thandleCreated++",
        "\tif !handleWarned && int64(len(handles)) > handleWarnThreshold {",
        "\t\thandleWarned = true",
        "// A handle leak is a bridge diagnostic, not a program result: stdlog",
        "// keeps it on the log sink instead of stdout, which the host may swallow (F10).",
        '\t\tstdlog.Printf("bridge: %d live handles (created %d, released %d) — a caller is leaking handles\\n",',
        "\t\t\tlen(handles), handleCreated, handleReleased)",
        "\t}",
        "\treturn h",
        "}",
        "",
        "func handleGet(h int64) interface{} {",
        "\thandlesMu.Lock()",
        "\tdefer handlesMu.Unlock()",
        "\treturn handles[h]",
        "}",
        "",
        "//export throne_handle_release",
        "func throne_handle_release(h C.int64_t) {",
        '\tdefer guardExport("throne_handle_release")',
        "\thandlesMu.Lock()",
        "\tdefer handlesMu.Unlock()",
        "\tif _, ok := handles[int64(h)]; ok {",
        "\t\tdelete(handles, int64(h))",
        "\t\thandleReleased++",
        "\t}",
        "}",
        "",
        "//export throne_handle_stats",
        "func throne_handle_stats() *C.char {",
        '\tdefer guardExport("throne_handle_stats")',
        "\thandlesMu.Lock()",
        "\tlive, created, released := int64(len(handles)), handleCreated, handleReleased",
        "\thandlesMu.Unlock()",
        '\tb, _ := json.Marshal(map[string]int64{"live": live, "created": created, "released": released})',
        "\treturn C.CString(string(b))",
        "}",
        "",
        "//export throne_free",
        "func throne_free(p *C.char) {",
        '\tdefer guardExport("throne_free")',
        "\tC.free(unsafe.Pointer(p))",
        "}",
        "",
        "// --- error channel (the Java `throws` surface) ---",
        "",
        "// One slot per crossing thread, the way errno is, not one string for the",
        "// whole process. The app crosses this ABI from several threads at once — the",
        "// UI isolate, the status-heartbeat isolate, every Isolate.run rule-set fetch",
        "// and Kotlin's JNI caller — and a process-wide slot let one of them clear or",
        "// overwrite a message another had not read yet: a failed Instance.start was",
        "// swallowed by a sibling's poll, which then threw the sibling's own text as",
        "// its failure instead. The C ABI is unchanged (throne_last_error still takes",
        "// no argument) because a caller always polls on the thread that made the call,",
        "// so that thread is the crossing id.",
        "//",
        "// A slot is dropped as soon as it is empty, so the many short-lived",
        "// Isolate.run threads leave nothing behind.",
        "type errSlot struct {",
        "\tmu  sync.Mutex",
        "\tmsg string",
        "}",
        "",
        "// errThreadToken is the crossing id setErr and throne_last_error key on. A",
        "// variable so a plain-Go test can pin it: a test goroutine may migrate",
        "// between OS threads, an //export body cannot (it runs on its caller's stack).",
        "var errThreadToken = func() int64 { return int64(C.bridge_thread_token()) }",
        "",
        "// errSlots holds the live slots. Only the owning thread loads or stores its",
        "// own key, so the map is the only shared state; the per-slot mutex is what",
        "// keeps the race detector honest.",
        "var errSlots sync.Map",
        "",
        "func errSlotFor(token int64) *errSlot {",
        "\tif v, ok := errSlots.Load(token); ok {",
        "\t\treturn v.(*errSlot)",
        "\t}",
        "\tslot := &errSlot{}",
        "\tactual, _ := errSlots.LoadOrStore(token, slot)",
        "\treturn actual.(*errSlot)",
        "}",
        "",
        "func setErr(err error) {",
        "\tslot := errSlotFor(errThreadToken())",
        "\tslot.mu.Lock()",
        "\tslot.msg = err.Error()",
        "\tslot.mu.Unlock()",
        "}",
        "",
        "// clearErr drops the message of an earlier crossing on the calling thread.",
        "// The Dart side polls throne_last_error after every typed call and throws",
        "// whatever it finds, so a message left behind by a call that was never",
        "// checked (a status poll, a log sink) used to fail the *next* call as well —",
        "// including Instance.start, whose failure closes the box again. Every start",
        "// therefore ended the way it began, on a box that had just come up. The error",
        "// now belongs to one crossing on one thread.",
        "func clearErr() {",
        "\ttoken := errThreadToken()",
        "\tv, ok := errSlots.Load(token)",
        "\tif !ok {",
        "\t\treturn",
        "\t}",
        "\tslot := v.(*errSlot)",
        "\tslot.mu.Lock()",
        "\tslot.msg = \"\"",
        "\tslot.mu.Unlock()",
        "\t// Only the owning thread uses this key, so dropping the empty slot cannot",
        "\t// race another caller.",
        "\terrSlots.Delete(token)",
        "}",
        "",
        "// takeErr hands this thread's message out once and clears it.",
        "func takeErr() string {",
        "\ttoken := errThreadToken()",
        "\tv, ok := errSlots.Load(token)",
        "\tif !ok {",
        "\t\treturn \"\"",
        "\t}",
        "\tslot := v.(*errSlot)",
        "\tslot.mu.Lock()",
        "\tmsg := slot.msg",
        "\tslot.msg = \"\"",
        "\tslot.mu.Unlock()",
        "\terrSlots.Delete(token)",
        "\treturn msg",
        "}",
        "",
        "// guardExport keeps a panic inside one C ABI crossing. A Go panic is not",
        "// allowed to cross cgo: without this the whole process aborts and Dart can",
        "// neither catch it nor show an error. Result parameters keep their zero",
        "// value after recover, so callers see a benign empty/0 result plus an error.",
        "func guardExport(name string) {",
        "\tif r := recover(); r != nil {",
        '\t\tsetErr(fmt.Errorf("%s: panic: %v", name, r))',
        "\t}",
        "}",
        "",
        "//export throne_last_error",
        "func throne_last_error() *C.char {",
        "\tdefer guardExport(\"throne_last_error\")",
        "\t// Read-once on the calling thread: the caller polls after each call, so",
        "\t// handing the message out and clearing it keeps one failure from failing",
        "\t// every later call — and from reaching a caller on another thread.",
        "\treturn C.CString(takeErr())",
        "}",
        "",
        "// --- marshalling helpers ---",
        "",
        "func cbool(v bool) C.int8_t {",
        "\tif v { return 1 }",
        "\treturn 0",
        "}",
        "",
        "// marshal_handle stores any bound value; typed nil pointers become handle 0.",
        "func marshal_handle(v interface{}) C.int64_t {",
        "\tif v == nil { return 0 }",
        "\trv := reflect.ValueOf(v)",
        "\tswitch rv.Kind() {",
        "\tcase reflect.Ptr, reflect.Interface, reflect.Map, reflect.Slice:",
        "\t\tif rv.IsNil() { return 0 }",
        "\t}",
        "\treturn C.int64_t(handleNew(v))",
        "}",
        "",
        "func parseStringSlice(s string) []string {",
        "\tvar out []string",
        "\tfor _, part := range splitJSONStrings(s) {",
        "\t\tout = append(out, part)",
        "\t}",
        "\treturn out",
        "}",
        "",
        "// --- crossings ---",
        "",
    ]

    for group in ("java_to_go", "constructors", "go_impl_calls"):
        for m in surface[group]:
            sig = Signature(m, classes)
            ret = _c_ret_type(sig.ret, sig.is_ctor)
            go_params = []
            if not sig.is_static and not sig.is_ctor:
                go_params.append("handle C.int64_t")
            for t, n, jt in sig.params:
                if n in sig.len_names:
                    go_params.append(f"{n} C.int32_t")
                elif jt == "String" or jt in JSON_PARAMS:
                    go_params.append(f"{n} *C.char")
                elif jt == "byte[]":
                    go_params.append(f"{n} *C.uint8_t")
                elif jt == "boolean":
                    go_params.append(f"{n} C.int8_t")
                elif jt == "int":
                    go_params.append(f"{n} C.int32_t")
                elif jt == "long":
                    go_params.append(f"{n} C.int64_t")
                elif jt in PORT_PARAMS:
                    go_params.append(f"{n} C.int64_t")
                elif jt in JNI_PTR_PARAMS:
                    go_params.append(f"{n} unsafe.Pointer")
                else:
                    go_params.append(f"{n} C.int64_t")
            L.append(f"//export {sig.symbol}")
            L.append(f"func {sig.symbol}({', '.join(go_params) or ''}) {ret} {{")
            L.append(f'\tdefer guardExport("{sig.symbol}")')
            body = go_expr(idx, sig, classes)
            if sig.symbol == "throne_Mobile_startIPTest":
                body = [line.replace("StartIPTest(", "startIPTestLive(") for line in body]
            if sig.symbol == "throne_Mobile_startURLTest":
                # The handler resolves \x60current\x60 itself (handle 0 = the running
                # box), so that parameter crosses raw: _SELF_RESOLVING_PARAMS.
                body = [line.replace(
                    "StartURLTest(int64(current)",
                    "startURLTestLive(int64(current)",
                ) for line in body]
            if sig.symbol == "throne_Mobile_startSpeedTest":
                # Resolve through speedTestInstance (action.go) instead of the generated
                # bare assertion: ffiMode sends current=0, handleGet(0) is nil, and
                # `handleGet(0).(*Instance)` panics — guardExport reports it as an error
                # and the speed test never starts. The request lookup is nil-safe for the
                # same reason. body lines are indented by the extend below.
                body = [
                    "req, _ := handleGet(int64(request)).(*TestRequest)",
                    "if req == nil {",
                    '\tsetErr(fmt.Errorf("throne_Mobile_startSpeedTest: unknown request handle %d", int64(request)))',
                    "\treturn",
                    "}",
                    "inst, err := speedTestInstance(int64(current), req)",
                    "if err != nil { setErr(err); return }",
                    "if err := StartSpeedTest(inst, bridgePlatform, req, "
                    "portSpeedTest{port: int64(handler)}); err != nil { setErr(err) }",
                ]
            if sig.symbol == "throne_Instance_close":
                # The generated body asserts the handle inline; binding it to a local also
                # lets the box be dropped from lastInstance. Leaving it there handed a
                # closed instance to the speed/IP test fallbacks.
                body = [
                    "inst, ok := handleGet(int64(handle)).(*Instance)",
                    "if !ok || inst == nil {",
                    '\tsetErr(fmt.Errorf("throne_Instance_close: handle %d is not a live Instance", int64(handle)))',
                    "\treturn",
                    "}",
                    "if err := inst.Close(); err != nil { setErr(err) }",
                    "clearInstance(inst)",
                ]
            if sig.symbol in ("throne_Instance_close", "throne_Instance_start",
                              "throne_Mobile_newInstance",
                              "throne_Mobile_setup"):
                # These are the crossings whose Dart wrapper reads the typed error
                # channel right after the call: each one owns its message slot, so
                # a stale error left by an unchecked crossing (needWIFIState, a
                # log sink, an ExchangeContext on a dead handle) cannot fail this
                # call — CORE-15. clearErr's comment above spells the start/restart
                # case out.
                body.insert(0, "clearErr()")
            if sig.symbol == "throne_Instance_updateRuleSets":
                # CORE-15: the body is updateRuleSetsFor (bridge_runtime.go), which
                # clears the error slot at entry and goes through a package var so
                # the crossing is testable without a live box.
                body = ["return C.int64_t(updateRuleSetsFor(int64(handle)))"]
            L.extend("\t" + line for line in body)
            if sig.symbol == "throne_Instance_close":
                L.append("\tthrone_handle_release(handle)")
            L.append("}")
            L.append("")
            if sig.symbol == "throne_Instance_start":
                # Hand-written liveness probe (outside gomobile's surface) emitted next
                # to Instance_start to match the checked-in file.
                L += [
                    "//export throne_Instance_alive",
                    "func throne_Instance_alive(handle C.int64_t) (out C.int32_t) {",
                    '\tdefer func() { _ = recover() }()',
                    "\t// The rest of the bridge is ABI-locked to gomobile's generated surface, so this",
                    "\t// is the one cheap liveness question the Dart heartbeat can ask: is the box",
                    "\t// behind this handle still started and not closed? Reading the traffic counters",
                    "\t// can race a busy box; asking whether it runs does not. The handle being gone",
                    "\t// answers 0 (the instance was released), which is exactly when a restart is due.",
                    "\tinst, ok := handleGet(int64(handle)).(*Instance)",
                    "\tif !ok || inst == nil {",
                    "\t\treturn 0",
                    "\t}",
                    "\tif inst.running() {",
                    "\t\treturn 1",
                    "\t}",
                    "\treturn 0",
                    "}",
                    "",
                ]
    # gofmt keeps one trailing blank line after the last export; match it so a
    # regeneration is byte-identical to the checked-in file.
    return "\n".join(L) + "\n"


def _guard_exports(text: str) -> str:
    """Fence every cgo //export with recover(), including single-line bodies.

    Regenerating reads the frozen tools/bindgen/surface.json snapshot, so the checked-in
    outputs are normal source that is edited by hand as well as generated. Two
    consequences this used to get wrong:

    * The generated bodies must already carry the hand-written behaviour, or a
      regeneration silently deletes it. `throne_last_error` (per-thread read-once),
      `throne_register_callbacks` (guardExport fence) and
      `throne_status_snapshot` (recover fence + `{"alive":1}` marker) are now
      emitted with their real bodies for exactly that reason.
    * `EXTRA_EXPORTS` only declares C signatures for the header. A few of those
      exports (`throne_Instance_alive`) have no generated Go body at all and live
      only in the checked-in `bridge_calls.go`; `symbol_audit.py` verifies every
      declared export has an implementation so a regeneration cannot drop one
      unnoticed.
    """
    lines = text.split("\n")
    out: list[str] = []
    pending: str | None = None
    for idx, line in enumerate(lines):
        out.append(line)
        m = re.match(r"^//export (throne_\w+)\s*$", line)
        if m:
            pending = m.group(1)
            continue
        if pending and re.match(r"^func " + re.escape(pending) + r"\(", line):
            name = pending
            pending = None
            following = lines[idx + 1] if idx + 1 < len(lines) else ""
            inline = re.match(r"^(func .*?\{)\s*(.+)\}\s*$", line)
            if inline:
                if f'defer guardExport("{name}")' in inline.group(2):
                    continue
                out[-1] = inline.group(1)
                out.append(f'\tdefer guardExport("{name}")')
                out.append("\t" + inline.group(2).strip())
                out.append("}")
                continue
            if not line.rstrip().endswith("{"):
                raise ValueError(f"multi-line export signature: {name}")
            if f'defer guardExport("{name}")' in following:
                continue
            # A local recover fence is not a substitute for guardExport in general, but
            # for the handful of exports that must NOT report through the typed error
            # channel it is the only correct one: guardExport's setErr() would let the
            # next Instance.start read this panic as its own failure. Adding both (which
            # this used to do) put the heartbeat's read race back into that channel and
            # re-armed the start/restart loop. Honour an explicit local fence.
            window = "\n".join(lines[idx + 1:idx + 5])
            if "defer func()" in window and "recover()" in window:
                continue
            out.append(f'\tdefer guardExport("{name}")')
    return "\n".join(out)


# Hand-written runtime support added by the PH-B action-bus work (slot cap,
# encoded-result fallback, per-action deadline, probe panic fence). They are
# emitted verbatim by emit_go_runtime(); keeping them as plain strings avoids
# escaping every Go literal brace twice inside the f-string template below and
# keeps the generated text byte-identical to the checked-in file.
_ACTION_SLOT_SUPPORT = """// actionSlots bounds concurrent message-port actions. A slot is acquired
// before the goroutine is created so a burst of builds cannot grow the
// goroutine count without limit while everyone waits on the same lock.
const maxActionConcurrency = 8

var actionSlots = make(chan struct{}, maxActionConcurrency)

func acquireActionSlot() bool {
\tselect {
\tcase actionSlots <- struct{}{}:
\t\treturn true
\tdefault:
\t\treturn false
\t}
}

func releaseActionSlot() {
\t<-actionSlots
}
"""

# tunUseMu (and protectTun below, emitted after bridgeTun) keeps a dial
# goroutine's protect call from using a JNI global ref after throne_stop_tun
# released it. Emitted verbatim so every regeneration keeps the checked-in
# runtime's tun lifetime locking.
_TUN_PROTECT_SUPPORT = """// tunUseMu keeps a protect call and a stop from overlapping. The tun token is a
// JNI global ref that throne_stop_tun deletes; a dial goroutine that read the
// pointer under bridgeMu and then called C.call_protect outside the lock could
// reach a ref the stop had already released, which is undefined behaviour in
// JNI. Callers hold tunUseMu across "read the token and use it"; stop holds it
// across "clear the token and release it".
var tunUseMu sync.Mutex
"""

_ENCODE_ACTION_RESULT = """// encodeActionResult marshals one ActionResult. An unencodable handler value
// must still produce an error frame; otherwise the Dart Completer waits for
// the full 30s timeout on what is already a completed Go action.
func encodeActionResult(result ActionResult) []byte {
\tmsg, err := result.JSON()
\tif err == nil {
\t\treturn msg
\t}
\tfallback := ActionResult{
\t\tId: result.Id, Method: result.Method, Port: result.Port,
\t\tCode: actionCodeError, Data: "encode action result: " + err.Error(),
\t}
\tmsg, err = fallback.JSON()
\tif err == nil {
\t\treturn msg
\t}
\treturn []byte(`{"code":-1,"data":"encode action result failed"}`)
}

// postActionResult marshals one ActionResult and posts it to its reply port.
func postActionResult(result ActionResult, port int64) {
\tpostRaw(port, string(encodeActionResult(result)))
}
"""

_DISPATCH_ACTION = """// dispatchAction bounds one handler by its action deadline. The handler runs
// in a child goroutine so a timeout can answer immediately; context-aware
// handlers also observe the cancellation and stop their own work.
func dispatchAction(action Action, result ActionResult) {
\tdispatchActionWithContext(context.Background(), action, result)
}

func dispatchActionWithContext(parent context.Context, action Action, result ActionResult) {
\tpostActionResult(executeActionWithContext(parent, action, result), result.Port)
}

// executeActionWithContext is dispatchAction's testable core: it returns the
// result instead of posting to a Dart port. The handler runs in a child
// goroutine so an expired deadline can answer immediately.
func executeActionWithContext(parent context.Context, action Action, result ActionResult) ActionResult {
\tif parent == nil {
\t\tparent = context.Background()
\t}
\tctx, cancel := context.WithTimeout(parent, actionDeadline(action))
\tdefer cancel()
\tdone := make(chan ActionResult, 1)
\tgo func() {
\t\thandlerResult := result
\t\tdefer func() {
\t\t\tif r := recover(); r != nil {
\t\t\t\thandlerResult.Code = actionCodeError
\t\t\t\thandlerResult.Data = fmt.Sprintf("panic: %v", r)
\t\t\t}
\t\t\tdone <- handlerResult
\t\t}()
\t\thandler, ok := actionHandlers[action.Method]
\t\tif !ok {
\t\t\thandlerResult.Code = actionCodeError
\t\t\thandlerResult.Data = "unknown action method: " + string(action.Method)
\t\t\treturn
\t\t}
\t\tvar data any
\t\tvar err error
\t\tif contextHandler, contextual := contextActionHandlers[action.Method]; contextual {
\t\t\tdata, err = contextHandler(ctx, action.Data)
\t\t} else {
\t\t\tdata, err = handler(action.Data)
\t\t}
\t\tif err != nil {
\t\t\thandlerResult.Code = actionCodeError
\t\t\thandlerResult.Data = actionErrorData(err)
\t\t} else {
\t\t\thandlerResult.Code = actionCodeSuccess
\t\t\thandlerResult.Data = data
\t\t}
\t}()
\tselect {
\tcase handlerResult := <-done:
\t\treturn handlerResult
\tcase <-ctx.Done():
\t\treturn ActionResult{
\t\t\tId: action.Id, Method: action.Method, Port: result.Port,
\t\t\tCode: actionCodeError, Data: "action deadline exceeded: " + ctx.Err().Error(),
\t\t}
\t}
}

// guardProbeAsync is the panic fence for goroutines spawned by probe/test
// handlers. dispatchAction's recover only covers the handler's own stack, so
// without this a panic in a probe worker would take down the whole process.
func guardProbeAsync(name string) {
\tif r := recover(); r != nil {
\t\tstdlog.Printf("[test] recovered panic in %s: %v", name, r)
\t}
}
"""


def emit_go_runtime() -> str:
    """Static support file: callbacks, port events, bridgePlatform, tun plumbing.

    Follows bettbox's android_bride.go shape: the callback table lives in C
    (filled by JNI_OnLoad through throne_register_callbacks) and Go calls it
    through small C wrappers, because cgo cannot call function-pointer fields.
    Object graphs cross as JSON so the table stays primitive/string-shaped.
    """
    c_wrappers = []
    for name, ret, params, _doc in CALLBACKS:
        plist = ", ".join(f"{t} {n}" for t, n in params)
        arglist = ", ".join(n for _, n in params)
        guard = f"g_has && g_callbacks.{name}"
        if ret == "void":
            fallback = ""
        elif ret in ("int8_t", "int32_t", "int64_t"):
            fallback = " return 0;"
        else:
            fallback = " return NULL;"
        c_wrappers.append(
            f"static {ret} call_{name}({plist}) {{"
            f" if ({guard}) return g_callbacks.{name}({arglist});{fallback} }}")

    def cparam(t, n):
        return {"void *": f"{n} unsafe.Pointer", "const char *": f"{n} *C.char",
                "const uint8_t *": f"{n} *C.uint8_t", "int32_t": f"{n} C.int32_t",
                "int64_t": f"{n} C.int64_t", "int8_t": f"{n} C.int8_t"}.get(t, f"{n} C.int64_t")

    def cgo_str(n):
        """Go string -> C string, plus the free line."""
        return (f"{n}C := C.CString({n})\n\tdefer C.free(unsafe.Pointer({n}C))",
                f"{n}C")

    return _guard_exports(f"""// Code generated by tools/bindgen/bindgen.py. DO NOT EDIT.
//
// Runtime support for bridge_calls.go: the callback table the JNI shim fills,
// the Dart message port, port-backed event handlers, and bridgePlatform — the
// PlatformInterface implementation that routes Go->platform calls through
// throne_callbacks_t. Part of the core patch (package mobile).
package mobile

/*
#include "bridge_symbols.h"
#include <stdlib.h>
#include <string.h>

static throne_callbacks_t g_callbacks;
static int8_t g_has;

{chr(10).join(c_wrappers)}

// Files with //export copy their preamble into two C translation units; every
// definition here must be static or the linker sees duplicate symbols.
static void bridge_set_callbacks(const throne_callbacks_t *t) {{
    if (t) {{ g_callbacks = *t; g_has = 1; }}
}}
*/
import "C"

import (
\t"context"
\t"encoding/base64"
\t"encoding/binary"
\t"encoding/json"
\t"errors"
\t"fmt"
\tstdlog "log"
\t"strconv"
\t"sync"
\t"time"
\t"unsafe"

\t"ThroneCore/internal/probe"
)

// --- callback table plumbing -----------------------------------------------

var (
\tbridgeMu    sync.Mutex
\tbridgeFd    int32
\tbridgeTunI  unsafe.Pointer
\tmessagePort int64 = -1
\t// portDropWarned keeps a dead port from logging once per post: the first
\t// rejected post is worth a line, the next ten thousand are not. Reset by
\t// attachMessagePort.
\tportDropWarned bool
)

{_TUN_PROTECT_SUPPORT}
{_ACTION_SLOT_SUPPORT}
var (
\terrCallback = errors.New("bridge: platform callback failed")
)

//export throne_register_callbacks
func throne_register_callbacks(table *C.throne_callbacks_t) {{
\tdefer guardExport("throne_register_callbacks")
\tC.bridge_set_callbacks(table)
}}

//export throne_start_tun
func throne_start_tun(fd C.int32_t, tun unsafe.Pointer) C.int32_t {{
\t// Held so a start cannot overwrite the token while a protect call is using
\t// it (see tunUseMu). A second start leaks the previous ref only if the
\t// caller hands a new one without stopping first, which the Kotlin side does
\t// not do: OpenTun caches the fd and reuses the established token.
\ttunUseMu.Lock()
\tdefer tunUseMu.Unlock()
\tbridgeMu.Lock()
\tdefer bridgeMu.Unlock()
\tbridgeFd = int32(fd)
\tbridgeTunI = tun
\treturn 0
}}

//export throne_stop_tun
func throne_stop_tun() {{
\t// Held across the whole clear-and-release so no protect call can be using
\t// the token while its global ref is deleted (see tunUseMu).
\ttunUseMu.Lock()
\tdefer tunUseMu.Unlock()
\tbridgeMu.Lock()
\ttun := bridgeTunI
\tbridgeFd = 0
\tbridgeTunI = nil
\tbridgeMu.Unlock()
\tif tun != nil {{
\t\tC.call_release_object(tun)
\t}}
}}

func bridgeTun() unsafe.Pointer {{
\tbridgeMu.Lock()
\tdefer bridgeMu.Unlock()
\treturn bridgeTunI
}}

// protectTun calls the platform's protect for fd through the live tun token.
// The token is read and used under tunUseMu, so throne_stop_tun cannot delete
// the global ref mid-call; a nil token (no tun established) skips the call.
func protectTun(fd int32) {{
\ttunUseMu.Lock()
\tdefer tunUseMu.Unlock()
\ttun := bridgeTun()
\tif tun == nil {{
\t\treturn
\t}}
\tC.call_protect(tun, C.int32_t(fd))
}}

// --- Dart message port ------------------------------------------------------

// attachMessagePort publishes the ReceivePort unsolicited Go events are posted
// to. A non-positive port means "detached": nothing is posted.
func attachMessagePort(port int64) {{
\tbridgeMu.Lock()
\tmessagePort = port
\tportDropWarned = false
\tbridgeMu.Unlock()
}}

// detachMessagePort clears the port only when it still names the caller's own
// port. Checking the token keeps a late teardown from an old Dart engine from
// silencing the engine that replaced it (CORE-19).
func detachMessagePort(port int64) bool {{
\tif port < 0 {{
\t\treturn false
\t}}
\tbridgeMu.Lock()
\tdetached := messagePort == port
\tif detached {{
\t\tmessagePort = -1
\t}}
\tbridgeMu.Unlock()
\treturn detached
}}

// messagePortSnapshot reads the current port under the bridge lock.
func messagePortSnapshot() int64 {{
\tbridgeMu.Lock()
\tdefer bridgeMu.Unlock()
\treturn messagePort
}}

// warnPortDrop logs the first post a dead port rejects. A torn-down engine used
// to leave the Go side posting into a closed ReceivePort forever, silently.
func warnPortDrop(port int64) {{
\tbridgeMu.Lock()
\twarned := portDropWarned
\tportDropWarned = true
\tbridgeMu.Unlock()
\tif !warned {{
\t\tstdlog.Printf("[event] message port %d rejected a post; events are dropped until the next attach", port)
\t}}
}}

//export throne_init_dart_api
func throne_init_dart_api(api unsafe.Pointer) {{
\tif err := initDartApi(api); err != nil {{
\t\tsetErr(err)
\t}}
}}

//export throne_attach_message_port
func throne_attach_message_port(port C.int64_t) {{
\tattachMessagePort(int64(port))
}}

//export throne_detach_message_port
func throne_detach_message_port(port C.int64_t) C.int32_t {{
\tif detachMessagePort(int64(port)) {{
\t\treturn 1
\t}}
\treturn 0
}}

//export throne_run_action
func throne_run_action(actionJson *C.char) *C.char {{
\tdefer guardExport("throne_run_action")
\treturn C.CString(RunAction(C.GoString(actionJson)))
}}

//export throne_host_call
func throne_host_call(requestJson *C.char) *C.char {{
\tdefer guardExport("throne_host_call")
\treturn C.CString(hostCall(C.GoString(requestJson)))
}}

//export throne_invoke_action
func throne_invoke_action(actionJson *C.char, replyPort C.int64_t) {{
\tdefer guardExport("throne_invoke_action")
\traw := C.GoString(actionJson)
\tport := int64(replyPort)
\tvar action Action
\tif err := json.Unmarshal([]byte(raw), &action); err != nil {{
\t\t// A malformed action has no id to echo, so answer on the port with a
\t\t// zero id and let the Dart side time out its pending correlation.
\t\tpostActionResult(ActionResult{{Code: actionCodeError, Data: err.Error()}}, port)
\t\treturn
\t}}
\tresult := ActionResult{{Id: action.Id, Method: action.Method, Port: port}}
\tif !acquireActionSlot() {{
\t\tpostActionResult(ActionResult{{
\t\t\tId: action.Id, Method: action.Method, Port: port,
\t\t\tCode: actionCodeError, Data: "action bus busy: too many concurrent actions",
\t\t}}, port)
\t\treturn
\t}}
\tgo func() {{
\t\tdefer releaseActionSlot()
\t\tdispatchAction(action, result)
\t}}()
}}

{_ENCODE_ACTION_RESULT}
// postRaw sends an already-marshalled result without re-encoding it. The
// message-port event envelope is {{"method","data"}}; action results are their
// own shape, so they bypass sendEvent's fixed method field.
func postRaw(port int64, msg string) {{
\tif port < 0 {{
\t\treturn
\t}}
\tsendToPort(port, msg)
}}

{_DISPATCH_ACTION}
// sendEvent posts one JSON event to the attached message port (logs, ...).
func sendEvent(method string, data interface{{}}) {{
\tport := messagePortSnapshot()
\tif port < 0 {{
\t\treturn
\t}}
\tmsg, err := json.Marshal(map[string]interface{{}}{{"method": method, "data": data}})
\tif err != nil {{
\t\tstdlog.Printf("[event] encode %s: %v", method, err)
\t\treturn
\t}}
\tif !sendToPort(port, string(msg)) {{
\t\twarnPortDrop(port)
\t}}
}}

//export throne_status_snapshot
func throne_status_snapshot(handle C.int64_t) (out *C.char) {{
\tdefer func() {{ _ = recover() }}()
\treturn C.CString(statusSnapshotJSON(int64(handle)))
}}

// statusSnapshotJSON is the heartbeat's one-crossing read. A panic here (a box
// closing under the read, say) must stay local and must not reach the typed
// error channel, which the next Instance.start would otherwise read and mistake
// for its own failure. The degraded marker keeps the heartbeat honest ("core
// answered, numbers unavailable"): the Dart side does not count it as a beat,
// so a snapshot that keeps panicking on a box that really stopped still reaches
// the lost-core path instead of masking it.
func statusSnapshotJSON(handle int64) (out string) {{
\tdefer func() {{
\t\tif r := recover(); r != nil {{
\t\t\tstdlog.Printf("[status] snapshot panic: %v", r)
\t\t\tout = `{{"alive":1,"degraded":1}}`
\t\t}}
\t}}()
\tv := handleGet(handle)
\tinst, ok := v.(*Instance)
\tif !ok || inst == nil {{
\t\treturn ""
\t}}
\tst := inst.Status()
\tif st == nil {{
\t\treturn ""
\t}}
\tsnap := map[string]int64{{
\t\t"memory":         st.Memory,
\t\t"goroutines":     int64(st.Goroutines),
\t\t"connectionsIn":  int64(st.ConnectionsIn),
\t\t"connectionsOut": int64(st.ConnectionsOut),
\t\t"uplink":         st.Uplink,
\t\t"downlink":       st.Downlink,
\t\t"uplinkTotal":    st.UplinkTotal,
\t\t"downlinkTotal":  st.DownlinkTotal,
\t\t// Status() leaves the rate fields at zero while the box is not running
\t\t// (a reload closing it under the read). Without this flag the screen
\t\t// could not tell "no traffic" from "counters unavailable" and dropped
\t\t// the speed card to 0 for that tick.
\t\t"trafficAvailable": boolToInt(st.TrafficAvailable),
\t}}
\t// The UI consumes the pushed event as a fixed-width FLS1 binary frame;
\t// the return value remains the same JSON map for the heartbeat read. Do not
\t// reorder these keys: statusFieldOrder in status_frame.go mirrors them slot
\t// for slot.
\temitStatusFrame(snap)
\tb, _ := json.Marshal(snap)
\treturn string(b)
}}

func boolToInt(v bool) int64 {{
\tif v {{
\t\treturn 1
\t}}
\treturn 0
}}

// --- Instance crossings that own their error slot ---------------------------

// updateRuleSetsCrossing is the seam for throne_Instance_updateRuleSets. The
// crossing clears the typed error channel at entry (one crossing owns one
// message, CORE-15); tests swap this var to prove a stale message left by an
// unchecked crossing is dropped on the success path, without a live box.
var updateRuleSetsCrossing = func(inst *Instance) (*RuleSetUpdateResult, error) {{
\treturn inst.UpdateRuleSets()
}}

// updateRuleSetsFor is the Go body of throne_Instance_updateRuleSets. The
// entry clearErr makes the crossing own the typed error slot (CORE-15): a
// message left behind by an unchecked crossing (needWIFIState, a log sink, an
// ExchangeContext on a dead handle) must not fail a successful update. The
// plain signature keeps the crossing testable without cgo.
func updateRuleSetsFor(handle int64) int64 {{
\tclearErr()
\tinst, ok := handleGet(handle).(*Instance)
\tif !ok || inst == nil {{
\t\tsetErr(fmt.Errorf("throne_Instance_updateRuleSets: handle %d is not a live Instance", handle))
\t\treturn 0
\t}}
\tv, err := updateRuleSetsCrossing(inst)
\tif err != nil {{
\t\tsetErr(err)
\t\treturn 0
\t}}
\treturn int64(marshal_handle(v))
}}

func postTo(port int64, method string, data interface{{}}) {{
\tif port < 0 {{
\t\treturn
\t}}
\tmsg, _ := json.Marshal(map[string]interface{{}}{{"method": method, "data": data}})
\tsendToPort(port, string(msg))
}}

// --- port-backed event handlers (LogSink + the three test handlers) ---------

// Log lines are the highest-frequency Go->Dart message: sing-box formats a
// line per connection event, and the JSON envelope (key names, escaping, a
// string allocation, a UTF-8 decode in Dart) is paid on every one. The port
// sink therefore sends one binary frame per pump drain:
//
//\t"FLB1" | count u32le | (level i32le | len u32le | utf8 bytes)*
//
// The Dart side splits it without a JSON parser; a frame is capped so one busy
// second cannot produce an unbounded message. The JSON `log` event shape stays
// for the Kotlin host sink and for any older Dart side (frames are only sent
// when this build's port sink is installed).
const (
\tbridgeLogFrameMagic      = "FLB1"
\tbridgeLogFrameMaxEntries = 256
)

func encodeLogFrame(entries []logEntry) []byte {{
\tsize := len(bridgeLogFrameMagic) + 4
\tfor _, entry := range entries {{
\t\tsize += 8 + len(entry.message)
\t}}
\tframe := make([]byte, 0, size)
\tframe = append(frame, bridgeLogFrameMagic...)
\tframe = binary.LittleEndian.AppendUint32(frame, uint32(len(entries)))
\tfor _, entry := range entries {{
\t\tframe = binary.LittleEndian.AppendUint32(frame, uint32(entry.level))
\t\tframe = binary.LittleEndian.AppendUint32(frame, uint32(len(entry.message)))
\t\tframe = append(frame, entry.message...)
\t}}
\treturn frame
}}

// emitLogFrame is the seam the log-gating tests swap for a recorder; production
// always posts the frame to the Dart port.
var emitLogFrame = sendLogFrame

func sendLogFrame(entries []logEntry) {{
\tif len(entries) == 0 {{
\t\treturn
\t}}
\tport := messagePortSnapshot()
\tif port < 0 {{
\t\treturn
\t}}
\tif !sendBytesToPort(port, encodeLogFrame(entries)) {{
\t\twarnPortDrop(port)
\t}}
}}

type portLogSink struct{{}}

func (portLogSink) Write(level int32, message string) {{
\tif !verboseLogStream.Load() && level > LogLevelWarn {{
\t\treturn
\t}}
\temitLogFrame([]logEntry{{{{level: level, message: message}}}})
}}

// WriteBatch is the logPump fast path: one frame per drained batch.
func (portLogSink) WriteBatch(entries []logEntry) {{
\tif !verboseLogStream.Load() {{
\t\t// filterLogEntries copies: the pump reuses this backing array on the next
\t\t// drain, so the frame must not retain or alias it.
\t\tentries = filterLogEntries(entries)
\t}}
\tfor len(entries) > 0 {{
\t\tcount := len(entries)
\t\tif count > bridgeLogFrameMaxEntries {{
\t\t\tcount = bridgeLogFrameMaxEntries
\t\t}}
\t\temitLogFrame(entries[:count])
\t\tentries = entries[count:]
\t}}
}}

type portURLTest struct{{ port int64 }}

func (p portURLTest) OnResult(tag string, latencyMs int32, err string) {{
\tpostTo(p.port, "urlTestResult", map[string]interface{{}}{{"tag": tag, "latencyMs": latencyMs, "err": err}})
}}
func (p portURLTest) OnVPNStatus(tag string, connected bool, state string, err string) {{
\tpostTo(p.port, "urlTestVpnStatus", map[string]interface{{}}{{"tag": tag, "connected": connected, "state": state, "err": err}})
}}
func (p portURLTest) OnDone() {{ postTo(p.port, "urlTestDone", nil) }}

type portIPTest struct{{ port int64 }}

func (p portIPTest) OnResult(tag string, ip string, countryCode string, err string) {{
\tpostTo(p.port, "ipTestResult", map[string]interface{{}}{{"tag": tag, "ip": ip, "countryCode": countryCode, "err": err}})
}}
func (p portIPTest) OnDone() {{ postTo(p.port, "ipTestDone", nil) }}

type portSpeedTest struct{{ port int64 }}

func (p portSpeedTest) OnResult(result *SpeedTestResult) {{
\t// First frame per tag is full; later frames carry only changed fields.
\t// speedTestDone / errors keep their original JSON envelope.
\tpostSpeedTestDelta(p.port, result)
}}
func (p portSpeedTest) OnDone() {{
\tclearSpeedTestDelta(p.port)
\tpostTo(p.port, "speedTestDone", nil)
}}

// platformCancelToken is the DNS cancel path folded into platform_request:
// the ExchangeContext ctx identifies the platform-side CancellationSignal
// registered by FlroneCorePlatform.localDnsExchange.
type platformCancelToken struct{{ ctx int64 }}

func (f platformCancelToken) Invoke() error {{
\tplatformRequest("dns_cancel", map[string]any{{"ctx": f.ctx}})
\treturn nil
}}

// --- bridgePlatform ---------------------------------------------------------

// bridgePlatform is the single PlatformInterface implementation: everything the
// kernel asks of the platform crosses throne_callbacks_t into the JNI shim.
type bridgePlatformImpl struct{{}}

var bridgePlatform PlatformInterface = bridgePlatformImpl{{}}

// OpenTun feeds the core the tun fd. When throne_start_tun already pushed one
// (VpnService established before the start) it is returned as is; otherwise the
// open_tun callback establishes the VPN now — the shim builds VpnService.Builder
// from the TunOptions handle and feeds the fd back through throne_start_tun.
func (bridgePlatformImpl) OpenTun(options TunOptions) (int32, error) {{
\tbridgeMu.Lock()
\tfd := bridgeFd
\tbridgeMu.Unlock()
\tif fd > 0 {{
\t\treturn fd, nil
\t}}
\th := handleNew(options)
\tdefer handleRelease(h)
\tfd64, err := strconv.ParseInt(platformRequest("open_tun", map[string]any{{"options": h}}), 10, 32)
\tif err != nil || fd64 <= 0 {{
\t\treturn 0, errCallback
\t}}
\tfd = int32(fd64)
\tbridgeMu.Lock()
\tbridgeFd = fd
\tbridgeMu.Unlock()
\treturn fd, nil
}}

func (bridgePlatformImpl) LocalDNSTransport() LocalDNSTransport {{ return bridgeDNS{{}} }}
func (bridgePlatformImpl) UsePlatformAutoDetectInterfaceControl() bool {{
\treturn platformBool("use_platform_auto_detect_interface_control", nil)
}}

// platformRequest is the single JSON duty facade. Every non-tun platform duty
// (and the local DNS transport) goes through it; only protect/resolverProcess
// stay typed because they are the hot tun-scoped callbacks.
func platformRequest(method string, payload interface{{}}) string {{
\tm := C.CString(method)
\tdefer C.free(unsafe.Pointer(m))
\tp := C.CString(mustJSON(payload))
\tdefer C.free(unsafe.Pointer(p))
\treturn goStr(C.call_platform_request(m, p))
}}

func platformBool(method string, payload interface{{}}) bool {{
\tvar value bool
\tif err := json.Unmarshal([]byte(platformRequest(method, payload)), &value); err != nil {{
\t\treturn false
\t}}
\treturn value
}}

func (bridgePlatformImpl) UseProcFS() bool {{ return platformBool("use_proc_fs", nil) }}
func (bridgePlatformImpl) ClearDNSCache()  {{ platformRequest("clear_dns_cache", nil) }}

func (bridgePlatformImpl) AutoDetectInterfaceControl(fd int32) error {{
\t// autoDetectInterfaceControl means protect on Android; no platform round-trip.
\tprotectTun(fd)
\treturn nil
}}

func (bridgePlatformImpl) FindConnectionOwner(ipProtocol int32, sourceAddress string, sourcePort int32, destinationAddress string, destinationPort int32) (*ConnectionOwner, error) {{
\tjs := platformRequest("find_connection_owner", map[string]any{{
\t\t"ipProtocol":         ipProtocol,
\t\t"sourceAddress":      sourceAddress,
\t\t"sourcePort":         sourcePort,
\t\t"destinationAddress": destinationAddress,
\t\t"destinationPort":    destinationPort,
\t}})
\tif js == "" {{
\t\treturn nil, errCallback
\t}}
\treturn parseConnectionOwner(js)
}}

func (bridgePlatformImpl) PackageNamesByUid(uid int32) (StringIterator, error) {{
\tjs := platformRequest("package_names_by_uid", map[string]int32{{"uid": uid}})
\treturn newIterator(parseStringSlice(js)), nil
}}

// monitorHandles remembers the bridge handle minted for each interface
// listener. The JNI side keys its listener table by that handle, so start and
// close must present the SAME id: minting a fresh one on close (handleNew again)
// never matched the registered listener, the monitor was never stopped, and both
// handles leaked.
var monitorHandles struct {{
\tmu sync.Mutex
\tm  map[InterfaceUpdateListener]int64
}}

func (bridgePlatformImpl) StartDefaultInterfaceMonitor(listener InterfaceUpdateListener) error {{
\tmonitorHandles.mu.Lock()
\tif monitorHandles.m == nil {{
\t\tmonitorHandles.m = make(map[InterfaceUpdateListener]int64)
\t}}
\t// A re-start of the same listener replaces its handle; the old one is
\t// released so it cannot stay in the table for the process lifetime.
\tprevious, hadPrevious := monitorHandles.m[listener]
\th := handleNew(listener)
\tmonitorHandles.m[listener] = h
\tmonitorHandles.mu.Unlock()
\tif hadPrevious {{
\t\thandleRelease(previous)
\t}}
\terr := strErr(platformRequest("start_default_interface_monitor", map[string]any{{"listener": h}}))
\tif err != nil {{
\t\t// The kernel only registers CloseDefaultInterfaceMonitor after Start
\t\t// returns nil, so a failed start is never closed by the caller: release
\t\t// the handle and drop the map entry here, or every failed start leaks
\t\t// one handle and keeps the listener object alive for the process.
\t\tmonitorHandles.mu.Lock()
\t\tif current, ok := monitorHandles.m[listener]; ok && current == h {{
\t\t\tdelete(monitorHandles.m, listener)
\t\t}}
\t\tmonitorHandles.mu.Unlock()
\t\thandleRelease(h)
\t}}
\treturn err
}}

func (bridgePlatformImpl) CloseDefaultInterfaceMonitor(listener InterfaceUpdateListener) error {{
\tmonitorHandles.mu.Lock()
\th, ok := monitorHandles.m[listener]
\tif ok {{
\t\tdelete(monitorHandles.m, listener)
\t}}
\tmonitorHandles.mu.Unlock()
\tif !ok {{
\t\t// Never started (or already closed): nothing to stop.
\t\treturn nil
\t}}
\terr := strErr(platformRequest("close_default_interface_monitor", map[string]any{{"listener": h}}))
\thandleRelease(h)
\treturn err
}}

func (bridgePlatformImpl) GetInterfaces() (NetworkInterfaceIterator, error) {{
\treturn parseNetworkInterfaces(platformRequest("get_interfaces", nil)), nil
}}

func (bridgePlatformImpl) ReadWIFIState() *WIFIState {{
\tjs := platformRequest("read_wifi_state", nil)
\tif js == "" || js == "null" {{
\t\treturn nil
\t}}
\treturn parseWIFIState(js)
}}

func (bridgePlatformImpl) SendNotification(notification *Notification) error {{
\treturn strErr(platformRequest("send_notification", json.RawMessage(mustJSON(notification))))
}}

func (bridgePlatformImpl) CancelNotification(identifier string, typeID int32) error {{
\treturn strErr(platformRequest("cancel_notification", map[string]any{{
\t\t"identifier": identifier,
\t\t"typeId":     typeID,
\t}}))
}}

// bridgeDNS adapts LocalDNSTransport to the same callback table.
type bridgeDNS struct{{}}

func (bridgeDNS) Raw() bool {{ return platformBool("dns_raw", nil) }}

func (bridgeDNS) Lookup(ctx *ExchangeContext, network string, domain string) error {{
\th := handleNew(ctx)
\tdefer handleRelease(h)
\treturn strErr(platformRequest("dns_lookup", map[string]any{{
\t\t"ctx":     h,
\t\t"network": network,
\t\t"domain":  domain,
\t}}))
}}

func (bridgeDNS) Exchange(ctx *ExchangeContext, message []byte) error {{
\th := handleNew(ctx)
\tdefer handleRelease(h)
\t// DNS payloads are small; base64 keeps the facade string-only.
\tencoded := ""
\tif len(message) > 0 {{
\t\tencoded = base64.StdEncoding.EncodeToString(message)
\t}}
\treturn strErr(platformRequest("dns_exchange", map[string]any{{
\t\t"ctx":     h,
\t\t"message": encoded,
\t}}))
}}

// --- small adapters ---------------------------------------------------------

// goStr converts a callback-owned C string to Go and frees it.
func goStr(p *C.char) string {{
\tif p == nil {{
\t\treturn ""
\t}}
\ts := C.GoString(p)
\tC.free(unsafe.Pointer(p))
\treturn s
}}

func strErr(s string) error {{
\tif s == "" {{
\t\treturn nil
\t}}
\treturn errors.New(s)
}}

func mustJSON(v interface{{}}) string {{
\tb, _ := json.Marshal(v)
\treturn string(b)
}}

// splitJSONStrings decodes a JSON string array.
func splitJSONStrings(s string) []string {{
\tvar out []string
\tif json.Unmarshal([]byte(s), &out) != nil {{
\t\treturn nil
\t}}
\treturn out
}}

// parseConnectionOwner / parseWIFIState / parseNetworkInterfaces decode the JSON
// the JNI shim returns for object-shaped callbacks.
func parseConnectionOwner(js string) (*ConnectionOwner, error) {{
\tvar dto struct {{
\t\tUserId       int32    `json:"userId"`
\t\tUserName     string   `json:"userName"`
\t\tProcessPath  string   `json:"processPath"`
\t\tPackageNames []string `json:"packageNames"`
\t}}
\tif err := json.Unmarshal([]byte(js), &dto); err != nil {{
\t\treturn nil, err
\t}}
\tc := &ConnectionOwner{{UserId: dto.UserId, UserName: dto.UserName, ProcessPath: dto.ProcessPath}}
\tc.SetAndroidPackageNames(newIterator(dto.PackageNames))
\treturn c, nil
}}

func parseWIFIState(js string) *WIFIState {{
\tvar dto struct {{
\t\tSSID  string `json:"ssid"`
\t\tBSSID string `json:"bssid"`
\t}}
\tif json.Unmarshal([]byte(js), &dto) != nil {{
\t\treturn nil
\t}}
\treturn NewWIFIState(dto.SSID, dto.BSSID)
}}

func parseNetworkInterfaces(js string) NetworkInterfaceIterator {{
\tvar dtos []struct {{
\t\tIndex     int32    `json:"index"`
\t\tMTU       int32    `json:"mtu"`
\t\tName      string   `json:"name"`
\t\tAddresses []string `json:"addresses"`
\t\tFlags     int32    `json:"flags"`
\t\tType      int32    `json:"type"`
\t\tDNSServer []string `json:"dnsServer"`
\t\tGateway   []string `json:"gateway"`
\t\tMetered   bool     `json:"metered"`
\t}}
\tif json.Unmarshal([]byte(js), &dtos) != nil {{
\t\treturn newIterator([]*NetworkInterface(nil))
\t}}
\tout := make([]*NetworkInterface, 0, len(dtos))
\tfor _, d := range dtos {{
\t\tout = append(out, &NetworkInterface{{
\t\t\tIndex: d.Index, MTU: d.MTU, Name: d.Name, Flags: d.Flags,
\t\t\tType: d.Type, Metered: d.Metered,
\t\t\tAddresses: newIterator(d.Addresses),
\t\t\tDNSServer: newIterator(d.DNSServer),
\t\t\tGateway:   newIterator(d.Gateway),
\t\t}})
\t}}
\treturn newIterator(out)
}}

// lastInstance tracks the running box for the speed/IP test fallbacks.
var lastInstance struct {{
\tmu   sync.Mutex
\tinst *Instance
}}

// registerInstance is called from the generated Instance constructor.
func registerInstance(i *Instance) {{
\tlastInstance.mu.Lock()
\tlastInstance.inst = i
\tlastInstance.mu.Unlock()
}}

// clearInstance drops the process-wide reference when the box it names is
// closed. Without this lastInstance.inst kept pointing at a closed box for the
// rest of the process, and anything reading it (the speed/IP test fallbacks)
// could act on a dead instance.
func clearInstance(i *Instance) {{
\tlastInstance.mu.Lock()
\tif lastInstance.inst == i {{
\t\tlastInstance.inst = nil
\t}}
\tlastInstance.mu.Unlock()
}}

// startIPTestLive measures the current core through its proxy outbound when the
// request carries no probe config. StartIPTest otherwise builds a separate box,
// which reports the device/Wi-Fi exit on Android instead of the running proxy's.
func startIPTestLive(platform PlatformInterface, request *TestRequest, handler IPTestHandler) error {{
\tif request == nil || handler == nil {{
\t\treturn errors.New("nil request or handler")
\t}}
\tif request.CoreConfig != "" {{
\t\treturn StartIPTest(platform, request, handler)
\t}}
\tlastInstance.mu.Lock()
\tcurrent := lastInstance.inst
\tlastInstance.mu.Unlock()
\tif current == nil || !current.running() {{
\t\treturn errInstanceNotRunning
\t}}
\tenv, err := prepareTestEnv(current, true, platform, request)
\tif err != nil {{
\t\treturn err
\t}}
\ttestCtx := probe.LiveInstance(probe.TestContext())
\ttimeout := time.Duration(request.TimeoutMs) * time.Millisecond
\tgo func() {{
\t\t// Registered first so it runs last: OnDone still releases the Dart
\t\t// completer and env.Close still runs when the probe panics (CORE-08).
\t\tdefer recoverGoroutine("live ip test")
\t\tdefer handler.OnDone()
\t\tdefer env.Close()
\t\tnewTestReporter(env.Tags, probe.IPReporter.Results,
\t\t\tfunc(result *probe.IPTestResult) string {{ return result.Tag }},
\t\t\tfunc(result *probe.IPTestResult) {{
\t\t\t\thandler.OnResult(result.Tag, result.Result.IP, result.Result.CountryCode, errorString(result.Error))
\t\t\t}},
\t\t).run(func() []*probe.IPTestResult {{
\t\t\t// "" = auto provider: the live-IP path has no explicit exit_lookup_provider id.
\t\t\treturn probe.BatchIPTest(testCtx, env.Box, env.Tags, int(request.MaxConcurrency), false, timeout, "")
\t\t}})
\t}}()
\treturn nil
}}

// startURLTestLive is the one URL-test entry point. When TestCurrent is set it resolves the live instance in this
// process even if the caller could not carry its handle across a service boundary, then measures the actual exit.
// Probe tests stay available for offline nodes, but they run one request like FlClash instead of a warm-up plus a
// second timed request; a slow or muxed node therefore cannot be failed by the probe's extra round trip.
func startURLTestLive(currentHandle int64, platform PlatformInterface, request *TestRequest, handler URLTestHandler) error {{
	if request == nil || handler == nil {{
		return errors.New("nil request or handler")
	}}
	var current *Instance
	if request.TestCurrent {{
		if currentHandle != 0 {{
			if value, ok := handleGet(currentHandle).(*Instance); ok {{
				current = value
			}}
		}}
		if current == nil || !current.running() {{
			lastInstance.mu.Lock()
			latest := lastInstance.inst
			lastInstance.mu.Unlock()
			if latest != nil && latest.running() {{
				current = latest
			}}
		}}
	}}
	env, err := prepareTestEnv(current, request.TestCurrent, platform, request)
	if err != nil {{
		return err
	}}
	testCtx := probe.TestContext()
	if request.TestCurrent {{
		testCtx = probe.LiveInstance(testCtx)
	}}
	timeout := time.Duration(request.TimeoutMs) * time.Millisecond
	go func() {{
		// Registered first so it runs last: OnDone still releases the Dart
		// completer and env.Close still runs when the probe panics (CORE-08).
		defer recoverGoroutine("live url test")
		defer handler.OnDone()
		defer env.Close()
		failed := make(map[string]bool, len(env.Tags))
		newTestReporter(env.Tags, probe.URLReporter.Results,
			func(result *probe.URLTestResult) string {{ return result.Tag }},
			func(result *probe.URLTestResult) {{
				failed[result.Tag] = result.Error != nil
				handler.OnResult(result.Tag, int32(result.Duration.Milliseconds()), errorString(result.Error))
			}},
		).run(func() []*probe.URLTestResult {{
			return probe.BatchURLTest(testCtx, env.Box, env.Tags, request.URL, int(request.MaxConcurrency), false, timeout)
		}})
		for _, tag := range request.vpnEndpointTags {{
			if failed[tag] {{
				connected, state, err := vpnEndpointVerdict(env.Box, tag)
				handler.OnVPNStatus(tag, connected, state, err)
			}}
		}}
	}}()
	return nil
}}

// --- tun options for VpnService.Builder ------------------------------------

//export throne_getAndroidVpnOptions
func throne_getAndroidVpnOptions(coreConfig *C.char) *C.char {{
\tvar raw map[string]interface{{}}
\tif json.Unmarshal([]byte(C.GoString(coreConfig)), &raw) != nil {{
\t\treturn C.CString("{{}}")
\t}}
\tinbounds, _ := raw["inbounds"].([]interface{{}})
\tfor _, ib := range inbounds {{
\t\tm, _ := ib.(map[string]interface{{}})
\t\tif m != nil && m["type"] == "tun" {{
\t\t\tb, _ := json.Marshal(m)
\t\t\treturn C.CString(string(b))
\t\t}}
\t}}
\treturn C.CString("{{}}")
}}

// handleRelease drops a temp handle created for a callback crossing.
func handleRelease(h int64) {{
\thandlesMu.Lock()
\tdefer handlesMu.Unlock()
\tif _, ok := handles[h]; ok {{
\t\tdelete(handles, h)
\t\thandleReleased++
\t}}
}}

//export throne_TunOptions_toJSON
func throne_TunOptions_toJSON(handle C.int64_t) *C.char {{
\to, _ := handleGet(int64(handle)).(TunOptions)
\tif o == nil {{
\t\treturn C.CString("")
\t}}
\tprefixes := func(it RoutePrefixIterator) []map[string]interface{{}} {{
\t\tout := make([]map[string]interface{{}}, 0, 4)
\t\tfor it != nil && it.HasNext() {{
\t\t\tp := it.Next()
\t\t\tout = append(out, map[string]interface{{}}{{"address": p.Address(), "prefix": p.Prefix()}})
\t\t}}
\t\treturn out
\t}}
\tstringsOf := func(it StringIterator) []string {{
\t\tout := make([]string, 0, 4)
\t\tfor it != nil && it.HasNext() {{
\t\t\tout = append(out, it.Next())
\t\t}}
\t\treturn out
\t}}
\tdto := map[string]interface{{}}{{}}
\tdto["mtu"] = o.GetMTU()
\tdto["autoRoute"] = o.GetAutoRoute()
\tdto["strictRoute"] = o.GetStrictRoute()
\tdto["inet4Address"] = prefixes(o.GetInet4Address())
\tdto["inet6Address"] = prefixes(o.GetInet6Address())
\tdto["inet4RouteAddress"] = prefixes(o.GetInet4RouteAddress())
\tdto["inet6RouteAddress"] = prefixes(o.GetInet6RouteAddress())
\tdto["inet4RouteExcludeAddress"] = prefixes(o.GetInet4RouteExcludeAddress())
\tdto["inet6RouteExcludeAddress"] = prefixes(o.GetInet6RouteExcludeAddress())
\tdto["inet4RouteRange"] = prefixes(o.GetInet4RouteRange())
\tdto["inet6RouteRange"] = prefixes(o.GetInet6RouteRange())
\tdto["includePackage"] = stringsOf(o.GetIncludePackage())
\tdto["excludePackage"] = stringsOf(o.GetExcludePackage())
\t// HTTPProxy is a pointer in TunPlatformOptions and stays nil whenever the
\t// option is off. GetHTTPProxyServer/Port/BypassDomain dereference it without
\t// a guard, so calling them unconditionally panics the whole marshaling — the
\t// tun spec arrives empty and every start dies in VpnService.Builder with
\t// "End of input at character 0". Read them only when they exist.
\tif httpProxy := o.IsHTTPProxyEnabled(); httpProxy {{
\t\tdto["httpProxyEnabled"] = true
\t\tdto["httpProxyServer"] = o.GetHTTPProxyServer()
\t\tdto["httpProxyServerPort"] = o.GetHTTPProxyServerPort()
\t\tdto["httpProxyBypassDomain"] = stringsOf(o.GetHTTPProxyBypassDomain())
\t}} else {{
\t\tdto["httpProxyEnabled"] = false
\t\tdto["httpProxyServer"] = ""
\t\tdto["httpProxyServerPort"] = int32(0)
\t\tdto["httpProxyBypassDomain"] = []string{{}}
\t}}
\tif mode := o.GetDNSMode(); mode != nil {{
\t\tdto["dnsMode"] = mode.Value
\t}}
\tif dns, err := o.GetDNSServerAddress(); err == nil {{
\t\tdto["dnsServerAddress"] = stringsOf(dns)
\t}}
\tb, _ := json.Marshal(dto)
\treturn C.CString(string(b))
}}

var _ = unsafe.Pointer(nil)
""")


# ---- Dart --------------------------------------------------------------


def emit_dart(surface: dict) -> str:
    L = [
        "// Code generated by tools/bindgen/bindgen.py. DO NOT EDIT.",
        "// Generated bindings are excluded in analysis_options.yaml; no blanket lint waivers.",
        "//",
        "// Dart FFI bindings for the throne_* C ABI (see bridge_symbols.h): a raw",
        "// lookup layer plus typed handle wrappers. The box_api facade calls the",
        "// wrappers instead of the kernel method channel.",
        "",
        "import 'dart:convert';",
        "import 'dart:ffi';",
        "import 'dart:typed_data';",
        "",
        "import 'package:ffi/ffi.dart';",
        "",
    ]
    # Raw lookups
    L.append("class ThroneFFI {")
    L.append("  final Pointer<T> Function<T extends NativeType>(String) _lookup;")
    L.append("  ThroneFFI(DynamicLibrary lib) : _lookup = lib.lookup;")
    L.append("")
    # Hand-written test seam: copied verbatim to match the checked-in lookup
    # layer; the constructor is part of the generated prefix prune keeps.
    L.append("  /// Test/injection seam: a lookup function without a real DynamicLibrary.")
    L.append("  /// Production uses [ThroneFFI]; tests can map symbol names to fake")
    L.append("  /// functions and never load libthrone.so.")
    L.append("  ThroneFFI.fromLookup(this._lookup);")
    L.append("")

    def raw_sig(name, ret, params):
        def c_map(t):
            return {"void *": "Pointer<Void>", "int32_t": "Int32", "int64_t": "Int64",
                    "int8_t": "Int8", "char *": "Pointer<Utf8>",
                    "uint8_t *": "Pointer<Uint8>",
                    "const char *": "Pointer<Utf8>", "const uint8_t *": "Pointer<Uint8>",
                    "void": "Void", "int": "Int32",
                    "throne_callbacks_t *": "Pointer<Void>",
                    "const throne_callbacks_t *": "Pointer<Void>"}.get(t, "Int64")

        def d_map(t):
            return {"void *": "Pointer<Void>", "int32_t": "int", "int64_t": "int",
                    "int8_t": "int", "char *": "Pointer<Utf8>",
                    "uint8_t *": "Pointer<Uint8>",
                    "const char *": "Pointer<Utf8>", "const uint8_t *": "Pointer<Uint8>",
                    "void": "void", "int": "int",
                    "throne_callbacks_t *": "Pointer<Void>",
                    "const throne_callbacks_t *": "Pointer<Void>"}.get(t, "int")
        nat = f"{c_map(ret)} Function({', '.join(c_map(t) for t, _ in params)})"
        det = f"{d_map(ret)} Function({', '.join(d_map(t) + ' ' + n for t, n in params)})"
        call = ", ".join(n for _, n in params)
        L.append(f"  late final _{name} =")
        L.append(f"      _lookup<NativeFunction<{nat}>>('{name}').asFunction<{det}>();")
        L.append(f"  {d_map(ret)} {name}({', '.join(d_map(t) + ' ' + n for t, n in params)}) =>")
        L.append(f"      _{name}({call});")
        L.append("")

    for group in ("java_to_go", "constructors", "go_impl_calls"):
        for m in surface[group]:
            sig = Signature(m, {})
            ret = "int64_t" if sig.is_ctor else c_type_of(sig.ret)
            params = []
            if not sig.is_static and not sig.is_ctor:
                params.append(("int64_t", "handle"))
            params += [(t, n) for t, n, _ in sig.params]
            raw_sig(sig.symbol, ret, params)
            if m["class"] == "Instance" and m["name"] == "start":
                # Hand-written liveness probe, emitted next to Instance_start to
                # match the checked-in Dart lookup order. Its wrapper is a one-liner,
                # unlike raw_sig's two-line style, because it was added by hand.
                L += [
                    "  // Hand-written: the bridge's own liveness probe, outside gomobile's generated surface.",
                    "  late final _throne_Instance_alive =",
                    "      _lookup<NativeFunction<Int32 Function(Int64)>>('throne_Instance_alive').asFunction<int Function(int handle)>();",
                    "  int throne_Instance_alive(int handle) => _throne_Instance_alive(handle);",
                    "",
                ]
    for name, ret, params, _ in EXTRA_EXPORTS:
        if name == "throne_Instance_alive":
            continue  # already emitted with the Instance lookups above
        raw_sig(name, ret, params)
    L.append("}")
    L.append("")

    # Helpers
    L += [
        "String _cstr(Pointer<Utf8> p, ThroneFFI ffi) {",
        "  if (p == nullptr) return '';",
        "  final s = p.toDartString();",
        "  ffi.throne_free(p);",
        "  return s;",
        "}",
        "",
        "/// Throws when the crossing that just returned failed.",
        "///",
        "/// The Go side keeps one read-once message per calling thread (see",
        "/// [throneLastError], which spells the contract out) and every wrapper calls",
        "/// this on the thread that made the call, so the text is this crossing's own",
        "/// failure and never a sibling isolate's.",
        "void _checkErr(ThroneFFI ffi) {",
        "  final p = ffi.throne_last_error();",
        "  if (p == nullptr) return;",
        "  final msg = p.toDartString();",
        "  ffi.throne_free(p);",
        "  if (msg.isNotEmpty) throw StateError(msg);",
        "}",
        "",
        "/// Reads the crossing's error and, when it throws, releases the handle the",
        "/// crossing already created. The Go side answers a successful crossing with a",
        "/// handle and a failed one with 0, so a handle plus an error means the error",
        "/// is stale (left by a call that never checked it) — and the handle must not",
        "/// leak because the caller never receives it (CORE-15).",
        "void _checkErrReleasing(ThroneFFI ffi, int handle) {",
        "  if (handle == 0) {",
        "    _checkErr(ffi);",
        "    return;",
        "  }",
        "  try {",
        "    _checkErr(ffi);",
        "  } catch (_) {",
        "    ffi.throne_handle_release(handle);",
        "    rethrow;",
        "  }",
        "}",
        "",
        "extension _BytesMalloc on Uint8List {",
        "  Pointer<Uint8> mallocUint8() {",
        "    final p = malloc<Uint8>(length);",
        "    p.asTypedList(length).setAll(0, this);",
        "    return p;",
        "  }",
        "}",
        "",
        "/// Finalizer token: holds the FFI view, never the wrapper being collected.",
        "class _HandleRef {",
        "  _HandleRef(this.ffi, this.handle);",
        "  final ThroneFFI ffi;",
        "  final int handle;",
        "}",
        "",
        "/// Shared fallback for wrappers a caller forgot to release explicitly.",
        "final Finalizer<_HandleRef> _handleFinalizer = Finalizer<_HandleRef>((ref) {",
        "  ref.ffi.throne_handle_release(ref.handle);",
        "});",
        "",
        "/// Explicit, deterministic release. Prefer this over waiting for GC.",
        "void detachHandle(Object wrapper, ThroneFFI ffi, int handle) {",
        "  _handleFinalizer.detach(wrapper);",
        "  ffi.throne_handle_release(handle);",
        "}",
        "",
        "/// All status fields in one crossing; creates no handle on the Go side.",
        "Map<String, int>? throneStatusSnapshot(ThroneFFI ffi, int handle) {",
        "  final p = ffi.throne_status_snapshot(handle);",
        "  if (p == nullptr) return null;",
        "  final s = p.toDartString();",
        "  ffi.throne_free(p);",
        "  if (s.isEmpty) return null;",
        "  try {",
        "    final v = json.decode(s) as Map<String, dynamic>;",
        "    return v.map((k, value) => MapEntry(k, (value as num).toInt()));",
        "  } catch (_) {",
        "    return null;",
        "  }",
        "}",
        "",
        "/// True while the snapshot still carries real counters. The Go side answers a",
        "/// panicking read with {\"alive\":1,\"degraded\":1}: the core answered, but the",
        "/// numbers are unavailable, so the heartbeat must not count it as a beat",
        "/// (CORE-14). The typed error channel is deliberately untouched by that path.",
        "bool statusSnapshotCountersAvailable(Map<String, int> snapshot) =>",
        "    (snapshot['degraded'] ?? 0) == 0;",
        "",
        "/// The message of the last failed crossing on this isolate's thread, or an",
        "/// empty string.",
        "///",
        "/// The Go side keeps one read-once slot per calling thread, not one string for",
        "/// the whole process: the status heartbeat on its own isolate can no longer",
        "/// clear or steal the UI isolate's failure, and an Isolate.run fetch cannot",
        "/// read a failed Instance.start as its own. The only rule this helper adds is",
        "/// to poll on the thread that made the call — that thread is the crossing id.",
        "///",
        "/// Handing the message out clears it, so a call that is not going to throw (the",
        "/// heartbeat) can still put a reason on its event without leaving the text",
        "/// behind for the next typed call on the same thread to mistake for its own.",
        "String throneLastError(ThroneFFI ffi) {",
        "  final p = ffi.throne_last_error();",
        "  if (p == nullptr) return '';",
        "  try {",
        "    return p.toDartString();",
        "  } finally {",
        "    ffi.throne_free(p);",
        "  }",
        "}",
        "",
    ]

    # Typed wrappers
    classes_seen: dict[str, list[dict]] = {}
    for group in ("java_to_go", "constructors", "go_impl_calls"):
        for m in surface[group]:
            classes_seen.setdefault(m["class"], []).append(m)

    def dart_type(java: str) -> str:
        t = {"void": "void", "String": "String", "int": "int", "long": "int",
             "boolean": "bool", "byte[]": "Uint8List"}.get(java)
        return t if t else f"Throne{java}?"

    for cls, methods in sorted(classes_seen.items()):
        L.append(f"class Throne{cls} {{")
        L.append("  final ThroneFFI _ffi;")
        L.append("  final int handle;")
        # ThroneInstance carries PR-1's adopted-handle ownership members. They are
        # hand-written (prune_exports.MANUAL_MEMBER_KEEP pins the same lines), so
        # the wrapper template emits them here to keep regeneration byte-stable.
        instance = cls == "Instance"
        if instance:
            L.append("  final bool _adopted;")
            L.append("  ThroneInstance(this._ffi, this.handle) : _adopted = false {")
        else:
            L.append(f"  Throne{cls}(this._ffi, this.handle) {{")
        L.append("    _handleFinalizer.attach(this, _HandleRef(_ffi, handle), detach: this);")
        L.append("  }")
        L.append("")
        if instance:
            L.append("  /// Wraps a handle owned elsewhere (the Kotlin process singleton). No finalizer")
            L.append("  /// is attached: collecting this Dart wrapper must never release a handle the")
            L.append("  /// UI does not own, and `release()` is a no-op for the same reason.")
            L.append("  ThroneInstance.adopted(this._ffi, this.handle) : _adopted = true;")
            L.append("")
            L.append("  /// Release this handle now; the finalizer is only a fallback. Adopted handles")
            L.append("  /// are owned by Kotlin, so releasing one here would be a double close.")
            L.append("  void release() => _releaseOwned();")
            L.append("")
            L.append("  void _releaseOwned() {")
            L.append("    if (_adopted) return;")
            L.append("    detachHandle(this, _ffi, handle);")
            L.append("  }")
        else:
            L.append("  /// Release this handle now; the finalizer is only a fallback.")
            L.append("  void release() => detachHandle(this, _ffi, handle);")
        L.append("")
        # constructors as factories
        for m in methods:
            sig = Signature(m, {})
            if not sig.is_ctor:
                continue
            fp = []
            fa = []
            for p in sig.orig_params:
                jt, n = p["type"], p["name"]
                if jt in DROP_PARAMS:
                    continue
                if jt == "String" or jt in JSON_PARAMS:
                    fp.append(f"String {n}")
                    fa.append(f"{n}.toNativeUtf8()")
                elif jt == "boolean":
                    fp.append(f"bool {n}")
                    fa.append(f"{n} ? 1 : 0")
                elif jt == "byte[]":
                    fp.append(f"Uint8List {n}")
                    fa.append(f"{n}.mallocUint8()")
                    fa.append(f"{n}.length")
                elif jt in PORT_PARAMS:
                    fp.append(f"int {n}")
                    fa.append(n)
                elif jt in JNI_PTR_PARAMS:
                    fp.append(f"Pointer<Void> {n}")
                    fa.append(n)
                else:
                    fp.append(f"int {n}")
                    fa.append(n)
            L.append(f"  static Throne{cls} create(ThroneFFI _ffi, {', '.join(fp)}) {{")
            pre, post = [], []
            for p in sig.orig_params:
                jt, n = p["type"], p["name"]
                if jt == "String" or jt in JSON_PARAMS:
                    pre.append(f"final _a_{n} = {n}.toNativeUtf8();")
                    post.append(f"malloc.free(_a_{n});")
                    fa = [f"_a_{n}" if x == f"{n}.toNativeUtf8()" else x for x in fa]
                elif jt == "byte[]":
                    pre.append(f"final _a_{n} = {n}.mallocUint8();")
                    post.append(f"malloc.free(_a_{n});")
                    fa = [f"_a_{n}" if x == f"{n}.mallocUint8()" else x for x in fa]
            L.extend("    " + line for line in pre)
            wrap_try = bool(post)
            if wrap_try:
                L.append("    try {")
            ind = "      " if wrap_try else "    "
            L.append(f"{ind}final h = _ffi.{sig.symbol}({', '.join(fa)});")
            if sig.throws:
                # A constructor/static factory always yields a handle: release it
                # if the read of the crossing's error throws (CORE-15).
                L.append(f"{ind}_checkErrReleasing(_ffi, h);")
            L.append(f"{ind}return Throne{cls}(_ffi, h);")
            if wrap_try:
                L.append("    } finally {")
                L.extend("      " + line for line in post)
                L.append("    }")
            L.append("  }")
            L.append("")
        for m in methods:
            sig = Signature(m, {})
            if sig.is_ctor:
                continue
            name = sig.java_name
            fp, pre, post, fa = [], [], [], []
            if not sig.is_static:
                fa.append("handle")
            for p in sig.orig_params:
                jt, n = p["type"], p["name"]
                if jt in DROP_PARAMS:
                    continue
                if jt == "String" or jt in JSON_PARAMS:
                    fp.append(f"String {n}")
                    pre.append(f"final _a_{n} = {n}.toNativeUtf8();")
                    post.append(f"malloc.free(_a_{n});")
                    fa.append(f"_a_{n}")
                elif jt == "boolean":
                    fp.append(f"bool {n}")
                    fa.append(f"{n} ? 1 : 0")
                elif jt == "byte[]":
                    fp.append(f"Uint8List {n}")
                    pre.append(f"final _a_{n} = {n}.mallocUint8();")
                    post.append(f"malloc.free(_a_{n});")
                    fa.append(f"_a_{n}")
                    fa.append(f"{n}.length")
                elif jt in PORT_PARAMS:
                    fp.append(f"int {n}")
                    fa.append(n)
                elif jt in JNI_PTR_PARAMS:
                    fp.append(f"Pointer<Void> {n}")
                    fa.append(n)
                else:
                    fp.append(f"int {n}")
                    fa.append(n)
            ret = dart_type(sig.ret)
            static = "static " if sig.is_static else ""
            recv = "_ffi" if sig.is_static else "_ffi"
            if sig.is_static:
                L.append(f"  static {ret} {name}(ThroneFFI _ffi, {', '.join(fp)}) {{")
            else:
                L.append(f"  {ret} {name}({', '.join(fp)}) {{")
            L.extend("    " + line for line in pre)
            wrap_try = bool(post)
            if wrap_try:
                L.append("    try {")
            ind = "      " if wrap_try else "    "
            call = f"_ffi.{sig.symbol}({', '.join(fa)})"
            if sig.ret == "String":
                L.append(f"{ind}final r = _cstr({call}, _ffi);")
            elif sig.ret == "void":
                L.append(f"{ind}{call};")
            else:
                L.append(f"{ind}final r = {call};")
            if sig.throws:
                if ret not in ("String", "void", "int", "long", "bool"):
                    # The crossing already created the Go-side result handle; a
                    # stale error must release it before rethrowing (CORE-15).
                    L.append(f"{ind}_checkErrReleasing(_ffi, r);")
                else:
                    L.append(f"{ind}_checkErr(_ffi);")
            if sig.ret == "String":
                L.append(f"{ind}return r;")
            elif sig.ret == "void":
                pass
            elif sig.ret in ("int", "long"):
                L.append(f"{ind}return r;")
            elif sig.ret == "boolean":
                L.append(f"{ind}return r != 0;")
            else:
                L.append(f"{ind}return r == 0 ? null : Throne{sig.ret}(_ffi, r);")
            if wrap_try:
                L.append("    } finally {")
                L.extend("      " + line for line in post)
                L.append("    }")
            else:
                L.extend("    " + line for line in post)
            L.append("  }")
            L.append("")
        L.append("}")
        L.append("")

    # Event stream helper for the message port (used by the kernel runtime).
    L += [
        "// Parse one JSON event posted by the Go side (sendEvent/postTo).",
        "Map<String, dynamic>? decodeBridgeEvent(Object? raw) {",
        "  if (raw is! String) return null;",
        "  try {",
        "    final v = json.decode(raw);",
        "    return v is Map<String, dynamic> ? v : null;",
        "  } catch (_) {",
        "    return null;",
        "  }",
        "}",
        "",
    ]
    return "\n".join(L) + "\n"


def emit_dartbridge() -> str:
    """The Dart_PostCObject glue (bettbox dart-bridge, package mobile)."""
    return """// Code generated by tools/bindgen/bindgen.py. DO NOT EDIT.
//
// Dart port plumbing: Dart_InitializeApiDL plus SendToPort, copied from the
// bettbox dart-bridge pattern. Requires dart_api_dl.h/.c in dartbridge/include/.
package mobile

/*
#cgo LDFLAGS: -ldl
#include <stdlib.h>
#include "stdint.h"
#include "dartbridge/include/dart_api_dl.h"
#include "dartbridge/include/dart_api_dl.c"
#include "dartbridge/include/dart_native_api.h"

bool GoDart_PostCObject(Dart_Port_DL port, Dart_CObject* obj) {
  return Dart_PostCObject_DL(port, obj);
}

// GoDart_PostBytes posts a Uint8List without the UTF-8 string round trip. The
// VM copies kTypedData on send, so the Go slice stays the caller's.
bool GoDart_PostBytes(Dart_Port_DL port, Dart_TypedData_Type type, intptr_t length, const uint8_t* values) {
  Dart_CObject obj;
  obj.type = Dart_CObject_kTypedData;
  obj.value.as_typed_data.type = type;
  obj.value.as_typed_data.length = length;
  obj.value.as_typed_data.values = values;
  return Dart_PostCObject_DL(port, &obj);
}
*/
import "C"

import (
\t"fmt"
\t"unsafe"
)

// initDartApi wires the Dart API DL once per process (throne_init_dart_api).
func initDartApi(api unsafe.Pointer) error {
\tif C.Dart_InitializeApiDL(api) != 0 {
\t\treturn fmt.Errorf("bridge: Dart_InitializeApiDL failed")
\t}
\tfmt.Println("bridge: Dart API DL initialized")
\treturn nil
}

// sendToPort posts one string message to a Dart ReceivePort.
func sendToPort(port int64, msg string) bool {
\tvar obj C.Dart_CObject
\tobj._type = C.Dart_CObject_kString
\tmsgString := C.CString(msg)
\tdefer C.free(unsafe.Pointer(msgString))
\tptr := unsafe.Pointer(&obj.value[0])
\t*(**C.char)(ptr) = msgString
\treturn bool(C.GoDart_PostCObject(C.Dart_Port_DL(port), &obj))
}

// sendBytesToPort posts one Uint8List message to a Dart ReceivePort.
func sendBytesToPort(port int64, data []byte) bool {
\tif len(data) == 0 {
\t\treturn false
\t}
\treturn bool(C.GoDart_PostBytes(
\t\tC.Dart_Port_DL(port),
\t\tC.Dart_TypedData_kUint8,
\t\tC.intptr_t(len(data)),
\t\t(*C.uint8_t)(unsafe.Pointer(&data[0])),
\t))
}
"""


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--emit", default="manifest",
                    choices=["manifest", "symbols", "go", "dart", "all"])
    ap.add_argument("--out", default="build/bindgen")
    ap.add_argument("--go-src", default=str(REPO_ROOT.parent / "throne-go" / "core_mobile"),
                    help="core/mobile sources, for resolving Go field-vs-method names")
    args = ap.parse_args()

    go_src = Path(args.go_src)
    if not go_src.is_dir():
        print(f"missing go sources at {go_src} (pass --go-src)", file=sys.stderr)
        return 2
    idx = index_go(go_src)

    classes = load_surface()
    surface = classify(classes)

    if args.emit == "manifest":
        json.dump(surface, sys.stdout, indent=2)
        print()
        c = surface["counts"]
        print(f"# {c['java_to_go']} java->go, {c['constructors']} ctors, "
              f"{c['go_impl_calls']} go-impl calls, {c['jni_callbacks']} jni callbacks, "
              f"{c['port_events']} port events, {surface['classes']} classes",
              file=sys.stderr)
        return 0

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    if args.emit in ("symbols", "all"):
        p = out / "bridge_symbols.h"
        p.write_text(emit_symbols(surface), encoding="utf-8")
        print(f"wrote {p}")
    if args.emit in ("go", "all"):
        p = out / "bridge_calls.go"
        p.write_text(emit_go(surface, idx, classes), encoding="utf-8")
        print(f"wrote {p}")
        p = out / "bridge_runtime.go"
        p.write_text(emit_go_runtime(), encoding="utf-8")
        print(f"wrote {p}")
        p = out / "dartbridge.go"
        p.write_text(emit_dartbridge(), encoding="utf-8")
        print(f"wrote {p}")
        # The checked-in Go is gofmt'd, so an idempotence diff (generated == checked-in)
        # would otherwise report alignment churn on every run. Format what we wrote when
        # a gofmt is available, and say so loudly when it is not — an unchecked
        # regeneration is exactly how the two hand-written bodies drifted.
        gofmt = shutil.which("gofmt")
        if gofmt:
            for name in ("bridge_calls.go", "bridge_runtime.go", "dartbridge.go"):
                target = Path(out, name).resolve()
                if target.parent != out.resolve():
                    raise ValueError(f"refusing to format outside {out}: {target}")
                # Argument list, never a shell string: the only variable is a file the
                # generator itself just wrote, inside --out.
                r = subprocess.run([gofmt, "-w", str(target)],
                                   capture_output=True, text=True, shell=False)
                if r.returncode != 0:
                    print(f"gofmt failed on {name}: {r.stderr}", file=sys.stderr)
                    return 2
        else:
            print("warning: no gofmt on PATH; the files are unformatted and a diff "
                  "against the checked-in sources will show alignment noise", file=sys.stderr)
    if args.emit in ("dart", "all"):
        p = out / "throne_ffi.dart"
        p.write_text(emit_dart(surface), encoding="utf-8")
        print(f"wrote {p}")
    if args.emit == "all":
        p = out / "surface.json"
        p.write_text(json.dumps(surface, indent=2), encoding="utf-8")
        print(f"wrote {p}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
