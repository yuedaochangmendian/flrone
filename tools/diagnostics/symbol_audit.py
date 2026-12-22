#!/usr/bin/env python3
"""Three-way contract audit for the throne_* C ABI — plus the JNI export face.

The self-owned bridge is split across three generated artifacts that used to be
kept in sync by hand:

  * Go  - `//export throne_*` in buildScript/core-patch/core/mobile/*.go
  * C   - declarations in both copies of bridge_symbols.h
  * Dart- `_lookup('throne_*')` in flutter/lib/core/throne_ffi.dart

A missing declaration is a link error; a stale one is a runtime crash. This
audit also enforces the FFI hardening rules that are easy to lose when the
generated files are refreshed:

  * every export has a recover() fence (a Go panic crossing cgo aborts the app)
  * no panic() remains in the bridge Go files
  * wrapper classes attach a finalizer and expose an explicit release()
  * generated bindings are excluded from analysis, not blanket-waived
  * the generator templates still know about the runtime-only exports

Since P5 the *expected* set is no longer "whatever bindgen.py can emit" (427
symbols, most of them dead): ``tools/bindgen/live_exports.txt`` is the single
source of truth. ``prune_exports.py`` narrows the checked-in generated files to
that list, and this gate asserts the three halves agree with it exactly.

CORE-10: the audit also gates the JNI face — every ``Java_io_flrone_core_*``
export in core/src/main/cpp/*.cpp must correspond to exactly one Kotlin
``external fun`` in the :core module (and vice versa). A rename that only
touches one side compiles everywhere and then dies at runtime with an
UnsatisfiedLinkError that Core.lastError() swallows into "kernel unavailable".

Run from the repository root:  python3 tools/diagnostics/symbol_audit.py
Exit code 0 when every invariant holds, 1 otherwise.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
PATCH = ROOT / "buildScript" / "core-patch" / "core" / "mobile"
HEADERS = [
    PATCH / "bridge_symbols.h",
    ROOT / "core" / "src" / "main" / "cpp" / "bridge_symbols.h",
]
GO_FILES = [PATCH / "bridge_calls.go", PATCH / "bridge_runtime.go", PATCH / "dartbridge.go"]
DART = ROOT / "flutter" / "lib" / "core" / "throne_ffi.dart"
GENERATOR = ROOT / "tools" / "bindgen" / "bindgen.py"
LIVE = ROOT / "tools" / "bindgen" / "live_exports.txt"
ANALYSIS = ROOT / "flutter" / "analysis_options.yaml"
JNI_CPP = ROOT / "core" / "src" / "main" / "cpp"
JNI_KOTLIN_FILES = [
    ROOT / "core" / "src" / "main" / "java" / "io" / "flrone" / "core" / "Core.kt",
    ROOT / "core" / "src" / "main" / "java" / "io" / "flrone" / "core" / "CoreHost.kt",
]

EXPORT_RE = re.compile(r"^//export (throne_\w+)\s*$", re.M)
HEADER_RE = re.compile(r"^\s*[\w ]+?\s*\*?\s*(throne_\w+)\s*\([^;]*\);\s*$", re.M)
LOOKUP_RE = re.compile(r"_lookup<.*?>\s*\(\s*'(throne_\w+)'\s*,?\s*\)", re.S)
CLASS_RE = re.compile(r"^class (Throne\w+) \{$", re.M)
JAVA_EXPORT_RE = re.compile(r"(Java_io_flrone_core_\w+)\s*\(")
KOTLIN_EXTERNAL_RE = re.compile(r"^\s*(?:private\s+)?external\s+fun\s+(\w+)\s*\(", re.M)
KOTLIN_PACKAGE_RE = re.compile(r"^package\s+([\w.]+)", re.M)
KOTLIN_TYPE_RE = re.compile(r"^(?:object|class)\s+(\w+)\s*\{", re.M)


def load_live_exports() -> set[str]:
    """Parse the P5 whitelist. '#' starts a source annotation; blank lines ignored."""
    if not LIVE.is_file():
        raise SystemExit(f"missing live export list: {LIVE}")
    syms = []
    for line in LIVE.read_text(encoding="utf-8").splitlines():
        code = line.split("#", 1)[0].strip()
        if code:
            if not re.fullmatch(r"throne_\w+", code):
                raise SystemExit(f"{LIVE}: unparseable entry: {line!r}")
            syms.append(code)
    if len(syms) != len(set(syms)):
        raise SystemExit(f"{LIVE}: duplicate symbols")
    return set(syms)


def main() -> int:
    failures: list[str] = []

    def check(ok: bool, message: str) -> None:
        if not ok:
            failures.append(message)

    live = load_live_exports()
    print(f"live whitelist: {len(live)} symbols")

    go_texts = [p.read_text(encoding="utf-8") for p in GO_FILES]
    go_exports: set[str] = set()
    for text in go_texts:
        go_exports.update(EXPORT_RE.findall(text))

    header_texts = [p.read_text(encoding="utf-8") for p in HEADERS]
    check(header_texts[0] == header_texts[1], "the two bridge_symbols.h copies differ")
    header_symbols = set(HEADER_RE.findall(header_texts[0]))

    dart_text = DART.read_text(encoding="utf-8")
    dart_symbols = set(LOOKUP_RE.findall(dart_text))

    print(f"Go //export: {len(go_exports)}   C declarations: {len(header_symbols)}   "
          f"Dart lookups: {len(dart_symbols)}")

    # Three-way equality among the artifacts, AND equality with the whitelist.
    # The Dart side now keeps exactly the whitelist (prune_exports.py drops every
    # lookup outside it), so nothing is a "subset with a legitimate reason": a
    # divergence in either direction means the prune pass or a hand edit drifted.
    for label, actual in (
        ("Go //export", go_exports),
        ("C header", header_symbols),
        ("Dart lookups", dart_symbols),
    ):
        if missing := sorted(live - actual):
            failures.append(f"{label} is missing {len(missing)} live symbols: {', '.join(missing[:12])}")
        if extra := sorted(actual - live):
            failures.append(f"{label} has {len(extra)} symbols not in live_exports.txt: {', '.join(extra[:12])}")

    # Every export must be fenced. cgo cannot propagate a Go panic.
    #
    # Two fences are legitimate: guardExport (reports the panic on the typed error
    # channel) and a local recover (the heartbeat reads, whose panic must not reach
    # that channel — the next Instance.start would read it as its own failure).
    for path, text in zip((GO_FILES[0], GO_FILES[1]), go_texts[:2]):
        lines = text.split("\n")
        for idx, line in enumerate(lines[:-1]):
            m = EXPORT_RE.match(line)
            if not m:
                continue
            name = m.group(1)
            following = "\n".join(lines[idx + 1:idx + 4])
            fenced = (f'defer guardExport("{name}")' in following
                      or ("defer func()" in following and "recover()" in following))
            if not fenced:
                failures.append(f"{path.name}: {name} has no recover() fence")

    for path, text in zip(GO_FILES, go_texts):
        if re.search(r"\bpanic\(", text):
            failures.append(f"{path.name}: panic() can cross the cgo boundary")

    # Wrappers: explicit release plus a GC fallback.
    class_blocks = list(CLASS_RE.finditer(dart_text))
    print(f"Dart wrapper classes: {len(class_blocks)}")
    for i, match in enumerate(class_blocks):
        end = class_blocks[i + 1].start() if i + 1 < len(class_blocks) else len(dart_text)
        block = dart_text[match.start():end]
        name = match.group(1)
        if name == "ThroneFFI":  # raw lookup table, owns no handles
            continue
        if "_handleFinalizer.attach(" not in block:
            failures.append(f"{name}: no finalizer attached in constructor")
        if "void release() =>" not in block:
            failures.append(f"{name}: no explicit release()")

    check("ignore_for_file:" not in dart_text,
          "throne_ffi.dart still carries blanket lint waivers")
    check("lib/core/throne_ffi.dart" in ANALYSIS.read_text(encoding="utf-8"),
          "analysis_options.yaml does not exclude the generated bindings")

    generator = GENERATOR.read_text(encoding="utf-8")
    for symbol in ("throne_status_snapshot", "throne_handle_stats"):
        check(symbol in generator, f"bindgen.py does not declare {symbol}")
    check("def _guard_exports(" in generator,
          "bindgen.py does not emit recover() fences for runtime exports")

    # Every LIVE export the generator templates know about needs a Go body.
    # Some (throne_Instance_alive, the heartbeat reads) are hand-written next to
    # the generated ones; a regeneration that forgets them leaves a declared
    # symbol with no definition, which only shows up as a link error in CI.
    #
    # The generator still contains templates for exports that are no longer on
    # the live surface (e.g. the three typed Mobile.start*Test sessions, now on
    # the action/host-call bus). Those are intentionally absent from the
    # pruned checked-in files; the whitelist equality checks above already
    # assert they stay gone. Only require bodies for the intersection.
    go_text = "\n".join(go_texts)
    for name in sorted(set(re.findall(r'"(throne_\w+)"', generator)) & live):
        check(f"func {name}(" in go_text,
              f"bindgen.py declares live symbol {name} but no Go implementation defines it")

    # --- CORE-10: the JNI export face ----------------------------------------
    # Java_* exports in the C++ shim must match Kotlin's external funs one to
    # one. Kt fun -> JNI name is mechanical (package/object/method, no
    # underscores in the current surface); a fun needing name mangling is
    # rejected so the gate never silently mis-maps.
    native_exports: set[str] = set()
    for path in sorted(JNI_CPP.glob("*.cpp")):
        for m in JAVA_EXPORT_RE.finditer(path.read_text(encoding="utf-8")):
            native_exports.add(m.group(1))
    kotlin_exports: set[str] = set()
    for path in JNI_KOTLIN_FILES:
        text = path.read_text(encoding="utf-8")
        pkg = KOTLIN_PACKAGE_RE.search(text).group(1)
        owner = KOTLIN_TYPE_RE.search(text).group(1)
        for m in KOTLIN_EXTERNAL_RE.finditer(text):
            fun = m.group(1)
            if "_" in fun:
                failures.append(f"{path.name}: external fun {fun} needs JNI name "
                                "mangling; extend the audit mapping first")
                continue
            kotlin_exports.add(f"Java_{pkg.replace('.', '_')}_{owner}_{fun}")
    print(f"JNI exports: {len(native_exports)}   Kotlin external funs: {len(kotlin_exports)}")
    if missing := sorted(kotlin_exports - native_exports):
        failures.append(f"Kotlin external funs with no Java_* export: {', '.join(missing)}")
    if extra := sorted(native_exports - kotlin_exports):
        failures.append(f"Java_* exports with no Kotlin external fun: {', '.join(extra)}")

    if failures:
        print(f"\nFAIL — {len(failures)} problem(s):")
        for failure in failures:
            print(f"  - {failure}")
        return 1
    print("\ncontract OK: Go exports == C declarations == Dart lookups; "
          "all exports fenced, all wrappers releasable")
    return 0


if __name__ == "__main__":
    sys.exit(main())
