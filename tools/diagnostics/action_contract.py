#!/usr/bin/env python3
"""Four-way contract audit for the Bettbox-style JSON action bus.

ADR 0002 replaced ADR 0001's typed-ABI-only stance with a single
`throne_invoke_action` entry point. The bus has four hand-written lists that
must agree by wire string:

  * Go    - `Method = "..."` constants in buildScript/core-patch/core/mobile/action.go
  * Go    - `register(MethodX, ...)` entries in the action dispatcher
  * Dart  - `ActionMethod` enum members in flutter/lib/core/action.dart
  * Kotlin - `Core.runAction` wire literals (invoke/dispatch/method payload)

Bettbox itself keeps its Go constants and Dart enum in sync only by convention;
this repo measured a real drift there (`resetConnectionsMethod` vs
`resetConnections`, 72 vs 74 methods). A missing or misspelled method does not
fail to compile: the action falls through to `default` and silently returns
nothing. This audit is what makes that class of bug visible.

Phase 0 of ADR 0002 had no protocol files yet and this audit reported
"not established" and exited 0 so it could be wired into CI early. The bus has
long since landed, so a missing input is now a failure: a renamed or moved file
must not turn the gate into a silent pass.

Run from the repository root:  python3 tools/diagnostics/action_contract.py
Exit code 0 when every invariant holds, 1 otherwise.
"""

from __future__ import annotations

import argparse
import re
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
GO_ACTION = ROOT / "buildScript" / "core-patch" / "core" / "mobile" / "action.go"
GO_ACTION_DIR = ROOT / "buildScript" / "core-patch" / "core" / "mobile"
# Method constants live next to their domain: action.go (bus core), route_actions.go
# (the single global rule table: getGlobalRules / saveGlobalRules /
# deleteGlobalRule / saveGlobalRulesPatch),
# speed_test_actions.go (speed metadata), test_session_actions.go (the
# speedTestSession controls; the count is printed by this script, not pinned in
# a comment), profile_actions.go (the debug-gated
# diagnosticsProfile pprof capture) and connections_actions.go (the core
# connection feed and its close controls). Every hand-written Go file in the
# patch is scanned so a new domain does not have to remember to register itself
# here.
# The C entry point lives in the generated runtime (bindgen.py's
# emit_go_runtime), not in a hand-written bridge file.
GO_BRIDGE = ROOT / "buildScript" / "core-patch" / "core" / "mobile" / "bridge_runtime.go"
DART_ACTION = ROOT / "flutter" / "lib" / "core" / "action.dart"

# A push event's method tag. It is posted without an id and has no handler;
# requiring one would be a false positive.
PUSH_ONLY_METHODS = {"messageMethod"}

# Only a constant DECLARED as a Method is an action:
#   `startSpeedTestMethod Method = "startSpeedTest"`
# The patch is full of other string constants (speedTestPhaseLatency = "latency",
# speedTestProviderApple = "apple", …) whose name is not the wire value, so matching every
# string constant in a const block produced false drift reports the moment the scan widened
# beyond action.go. Requiring the explicit type is the only reliable discriminator.
GO_CONST_RE = re.compile(
    r"""^\s*(\w+)\s+Method\s*=\s*"([^"]+)"\s*,?\s*(?://.*)?$""", re.M
)
# A block whose members inherit the type from the first line.
GO_CONST_INHERIT_RE = re.compile(
    r"""^\s*(\w+)\s*=\s*"([^"]+)"\s*,?\s*(?://.*)?$""", re.M
)
# Standalone `const fooMethod Method = "wire"`.
GO_STANDALONE_RE = re.compile(
    r"""^\s*const\s+(\w+)\s+Method\s*=\s*"([^"]+)"\s*(?://.*)?$""", re.M
)
# The dispatcher's registry: `register(methodFoo, ...)` or a map key.
GO_REGISTER_RE = re.compile(r"\bregister\(\s*(\w+)\s*,", re.M)
# Dart enum members, one per line: `  methodFoo,` (comments allowed).
DART_ENUM_RE = re.compile(r"^\s*([a-z][A-Za-z0-9]*)\s*,\s*(?://.*)?$", re.M)
DART_ENUM_BLOCK_RE = re.compile(r"enum\s+ActionMethod\s*\{(.*?)^\}", re.M | re.S)
# Kotlin reaches the same wire strings through these three shapes. Scanning
# comments is avoided by stripping // and /* */ blocks first.
KOTLIN_INVOKE_RE = re.compile(r'\binvoke\(\s*"([a-zA-Z][A-Za-z0-9]*)"')
KOTLIN_DISPATCH_RE = re.compile(r'\bdispatch\(\s*"([a-zA-Z][A-Za-z0-9]*)"')
KOTLIN_METHOD_PUT_RE = re.compile(r'\.put\(\s*"method"\s*,\s*"([a-zA-Z][A-Za-z0-9]*)"')


def read(path: Path) -> str:
    return path.read_text(encoding="utf-8")


def go_constants(text: str) -> dict[str, str]:
    """Map each `X Method = "wire"` identifier to the wire string it declares.

    Every const block in the file is scanned, not just the first: a domain keeps its
    Method constants beside its handlers, and `route_actions.go` opens with the
    outbound-id block before the method block. Only constants with the explicit
    `Method` type count — the patch also holds speedTestPhaseLatency = "latency",
    speedTestProviderApple = "apple" and similar, whose names are not wire values.
    """
    out: dict[str, str] = dict(GO_STANDALONE_RE.findall(text))
    for block in re.findall(r"const\s*\((.*?)^\)", text, re.M | re.S):
        out.update(dict(GO_CONST_RE.findall(block)))
        # A block that starts typed may continue with the type inherited.
        typed = False
        for entry in block.split("\n"):
            if re.search(r"\w+\s+Method\s*=", entry):
                typed = True
                continue
            if typed:
                match = GO_CONST_INHERIT_RE.match(entry)
                if match:
                    out[match.group(1)] = match.group(2)
    return out


def dart_enum(text: str) -> set[str]:
    block = DART_ENUM_BLOCK_RE.search(text)
    if not block:
        return set()
    return set(DART_ENUM_RE.findall(block.group(1)))


def kotlin_wire_names(root: Path) -> set[str]:
    """Wire strings the Kotlin host sends through Core.runAction.

    The three shapes cover FlroneProfileActions.invoke("..."),
    KernelActions.dispatch("...") and NativeConfigBuild's explicit
    JSONObject().put("method", "configBuild"). Comments are stripped first:
    documentation mentioning a wire name is not a caller.
    """
    wires: set[str] = set()
    kt_root = root / "app/src/main/java/io/flrone"
    for path in sorted(kt_root.rglob("*.kt")) if kt_root.is_dir() else ():
        text = read(path)
        text = re.sub(r"/\*[\s\S]*?\*/", "", text)
        text = re.sub(r"//.*", "", text)
        wires |= set(KOTLIN_INVOKE_RE.findall(text))
        wires |= set(KOTLIN_DISPATCH_RE.findall(text))
        wires |= set(KOTLIN_METHOD_PUT_RE.findall(text))
    return wires


def audit(root: Path) -> tuple[list[str], dict[str, int]]:
    go_action = root / "buildScript/core-patch/core/mobile/action.go"
    go_action_dir = root / "buildScript/core-patch/core/mobile"
    go_bridge = root / "buildScript/core-patch/core/mobile/bridge_runtime.go"
    dart_action = root / "flutter/lib/core/action.dart"
    missing = [p for p in (go_action, go_bridge, dart_action) if not p.exists()]
    if missing:
        # The bus exists; a missing input means the audit cannot run, not that there is
        # nothing to audit. Answering 0 here would let a rename disable the gate.
        names = ", ".join(str(p.relative_to(root)) for p in missing)
        return [f"action bus files are missing ({names}); cannot audit the contract"], {}

    protocol = [go_action, go_bridge, dart_action]
    empty = [p for p in protocol if not read(p).strip()]
    if empty:
        names = ", ".join(str(p.relative_to(root)) for p in empty)
        return [f"action bus files are empty ({names}); cannot audit the contract"], {}

    bridge_text = read(go_bridge)
    dart_text = read(dart_action)
    domain_texts = [
        read(path)
        for path in sorted(go_action_dir.glob("*.go"))
        if "DO NOT EDIT" not in read(path)[:200]
    ]
    constants: dict[str, str] = {}
    registered: set[str] = set()
    for text in domain_texts:
        constants.update(go_constants(text))
        registered |= set(GO_REGISTER_RE.findall(text))
    # The generated runtime may hold the registry instead of action.go.
    registered |= set(GO_REGISTER_RE.findall(bridge_text))
    requests = {k: v for k, v in constants.items() if k not in PUSH_ONLY_METHODS}
    dart = dart_enum(dart_text)
    kotlin = kotlin_wire_names(root)
    wires = set(requests.values())

    failures: list[str] = []

    def check(ok: bool, message: str) -> None:
        if not ok:
            failures.append(message)

    check(bool(requests), "no request Method constants found in action.go")
    check(bool(dart), "no ActionMethod enum members found in action.dart")
    check(bool(registered),
          "no register(...) entries found; the dispatcher would answer every action "
          "with the default branch")
    check(bool(kotlin), "no Kotlin Core.runAction wire names found; the Kotlin-side scan "
          "matched nothing (fix the pattern, do not read this as a pass)")

    for key in sorted(wires - dart):
        failures.append(f"Dart enum is missing the Go wire value {key!r}")
    for key in sorted(dart - wires):
        failures.append(f"Dart enum declares {key!r} with no Go Method constant")

    identifiers = set(requests)
    for key in sorted(identifiers - registered):
        failures.append(f"Go constant {key!r} has no registered handler")
    for key in sorted(registered - identifiers):
        failures.append(f"registered handler {key!r} has no Method constant")

    for key in sorted(kotlin - wires):
        failures.append(f"Kotlin Core.runAction wire {key!r} has no Go Method constant")

    for ident, wire in sorted(requests.items()):
        expected = ident[:-6] if ident.endswith("Method") else ident
        if wire != expected:
            failures.append(
                f"Go constant {ident!r} declares wire {wire!r}; expected {expected!r} "
                "(the Dart enum member is the wire name)"
            )

    stats = {
        "constants": len(constants),
        "requests": len(requests),
        "registered": len(registered),
        "dart": len(dart),
        "kotlin": len(kotlin),
    }
    return failures, stats


def _self_test() -> int:
    """Fixture-driven checks for the new fourth (Kotlin) wire column."""
    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix="flrone-action-contract-") as tmp:
        root = Path(tmp)
        mobile = root / "buildScript/core-patch/core/mobile"
        mobile.mkdir(parents=True)
        (mobile / "action.go").write_text(
            "package mobile\nconst (\n"
            "  alphaMethod Method = \"alpha\"\n"
            "  betaMethod Method = \"beta\"\n"
            ")\n"
            "func register(method string, h func()) {}\n"
            "func init() { register(alphaMethod, nil); register(betaMethod, nil) }\n",
            encoding="utf-8")
        (mobile / "bridge_runtime.go").write_text("package mobile\n", encoding="utf-8")
        dart_dir = root / "flutter/lib/core"
        dart_dir.mkdir(parents=True)
        (dart_dir / "action.dart").write_text(
            "enum ActionMethod {\n  alpha,\n  beta,\n}\n", encoding="utf-8")
        kt_dir = root / "app/src/main/java/io/flrone/bridge"
        kt_dir.mkdir(parents=True)
        kt_file = kt_dir / "KotlinWires.kt"
        kt_file.write_text(
            "invoke(\"alpha\", JsonObject())\n"
            "JSONObject().put(\"method\", \"beta\")\n",
            encoding="utf-8")

        problems, stats = audit(root)
        if problems or stats.get("kotlin") != 2:
            failures.append(f"valid fixture failed: {problems} stats={stats}")

        kt_file.write_text("// no live wire calls\n", encoding="utf-8")
        problems, _ = audit(root)
        if not any("no Kotlin" in p for p in problems):
            failures.append("missing Kotlin wire column was not detected")

        kt_file.write_text(
            "invoke(\"alpha\", JsonObject())\n"
            "JSONObject().put(\"method\", \"gamma\")\n",
            encoding="utf-8")
        problems, _ = audit(root)
        if not any("Kotlin Core.runAction wire 'gamma'" in p for p in problems):
            failures.append("unknown Kotlin wire was not detected")

    if failures:
        for failure in failures:
            print(f"FAIL: action_contract self-test: {failure}", file=sys.stderr)
        return 1
    print("action_contract self-test: Kotlin wire column enforced as fourth source")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--self-test", action="store_true",
                        help="run Kotlin/four-way fixture checks and exit")
    args = parser.parse_args()
    if args.self_test:
        return _self_test()

    failures, stats = audit(ROOT)
    print(
        f"Go constants: {stats.get('constants', 0)} ({stats.get('requests', 0)} requests)   "
        f"registered handlers: {stats.get('registered', 0)}   "
        f"Dart enum: {stats.get('dart', 0)}   Kotlin wires: {stats.get('kotlin', 0)}"
    )
    if failures:
        for failure in failures:
            print(f"  FAIL: {failure}")
        return 1
    print("action contract OK: constants, handlers, Dart enum and Kotlin wires agree by wire name")
    return 0


if __name__ == "__main__":
    sys.exit(main())
