#!/usr/bin/env python3
"""Collects the per-ABI release APKs of one build into a directory ready for a GitHub release: the APKs, SHA256SUMS and
throne-update.json, the manifest the in-app updater reads (io.nekohasekai.sagernet.update.UpdateChecker).

Usage: release_assets.py <apk-dir> <dist-dir> <stable|preview>
       release_assets.py --lite <apk-dir> <dist-dir>   (the one lite APK of a stable release)

<apk-dir> is AGP's output directory (app/build/outputs/apk/oss/release) with output-metadata.json. Every APK must be
signed by exactly one key and must agree with the metadata, the others and the expected ABI list.
"""

import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

STABLE_ABIS = ["arm64-v8a", "armeabi-v7a", "x86_64"]
PREVIEW_ABIS = ["arm64-v8a"]
ROOT = Path(__file__).resolve().parent.parent


def fail(message):
    print(f"::error::{message}")
    sys.exit(1)


def pinned_build_tools():
    """The buildToolsVersion the Gradle build uses (buildSrc Helpers.kt): the runner may carry newer ones."""
    found = re.search(r'buildToolsVersion = "([^"]+)"', (ROOT / "buildSrc/src/main/kotlin/Helpers.kt").read_text(encoding="utf-8"))
    return found.group(1) if found else None


def build_tool(name):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT") or fail("ANDROID_HOME is not set")
    tools = []
    for d in Path(sdk, "build-tools").iterdir():
        tool = next((d / f for f in (name, name + ".exe", name + ".bat") if (d / f).exists()), None)
        if tool:
            tools.append(([int(n) for n in re.findall(r"\d+", d.name)], d.name, tool))
    if not tools:
        fail(f"{name} not found under {sdk}/build-tools")
    pinned = pinned_build_tools()
    return str(next((t for _, v, t in tools if v == pinned), None) or max(tools)[2])


def run(*args, merge_stderr=False):
    result = subprocess.run(args, capture_output=True, text=True)
    if result.returncode != 0:
        fail(f"{' '.join(args[:3])} ... failed: {result.stderr.strip() or result.stdout.strip()}")
    return result.stdout + result.stderr if merge_stderr else result.stdout


def core_ref():
    for line in (ROOT / "nb4a.properties").read_text(encoding="utf-8").splitlines():
        if line.startswith("THRONE_CORE_REF="):
            return line.split("=", 1)[1].strip()
    fail("THRONE_CORE_REF missing in nb4a.properties")


def repo_version_name():
    for line in (ROOT / "nb4a.properties").read_text(encoding="utf-8").splitlines():
        if line.startswith("VERSION_NAME="):
            return line.split("=", 1)[1].strip()
    return None


def signer_sha256(apksigner, apk):
    out = run(apksigner, "verify", "--print-certs", str(apk), merge_stderr=True)
    # Older build-tools print "Signer #1 …"; build-tools 37 prefixes every
    # scheme line with "V2 Signer:" / "V3 Signer:". Source stamps are not
    # certificate signers, so only lines beginning with an optional scheme
    # prefix plus "Signer" participate.
    digests = {d.lower() for d in re.findall(
        r"^(?:V[123](?:\.\d+)?\s+)?Signer\b.*? certificate SHA-256 digest: ([0-9a-fA-F]{64})\s*$",
        out,
        re.M,
    )}
    if len(digests) != 1:
        print(out.strip())
        fail(f"{apk.name}: expected exactly one signer, apksigner printed {len(digests)}")
    return digests.pop()


def badging(aapt2, apk):
    out = run(aapt2, "dump", "badging", str(apk))
    package = re.search(r"^package: name='([^']+)' versionCode='(\d+)' versionName='([^']*)'", out, re.M)
    min_sdk = re.search(r"^(?:minSdkVersion|sdkVersion):'(\d+)'", out, re.M)
    native = re.search(r"^native-code: (.*)$", out, re.M)
    if not package or not min_sdk:
        fail(f"{apk.name}: cannot read the package line of aapt2 dump badging")
    return {
        "packageName": package.group(1),
        "versionCode": int(package.group(2)),
        "versionName": package.group(3),
        "minSdk": int(min_sdk.group(1)),
        "abis": re.findall(r"'([^']+)'", native.group(1)) if native else [],
    }


def sha256(path):
    digest = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def expected_abis(channel):
    override = os.environ.get("THRONE_ABIS", "").strip()
    # Default is arm64-v8a for both channels ("之后默认仅发布 armv8"); an explicit
    # THRONE_ABIS may still select a subset of STABLE_ABIS.
    abis = [item.strip() for item in override.split(",") if item.strip()] if override else list(PREVIEW_ABIS)
    if not abis or any(abi not in STABLE_ABIS for abi in abis):
        fail(f"unsupported ABI list {abis}; choose from {STABLE_ABIS}")
    return abis


def copy_legal(dist):
    """Copy the repository LICENSE and NOTICE into dist and return their asset
    records (name/size/sha256). Releases must ship both (see NOTICE and
    docs/release-runbook.md); they are covered by SHA256SUMS."""
    repo_root = Path(__file__).resolve().parent.parent
    legal = {}
    for legal_name in ("LICENSE", "NOTICE"):
        legal_src = repo_root / legal_name
        if not legal_src.exists():
            fail(f"{legal_name} is missing at {legal_src}; releases must ship it")
        shutil.copy2(legal_src, dist / legal_name)
        legal[legal_name] = {
            "name": legal_name,
            "size": legal_src.stat().st_size,
            "sha256": sha256(legal_src),
        }
    return legal


def validate_lite(apk_dir, dist):
    """Validate and stage the one lite APK of a stable release.

    The lite edition is an extra manual artifact, so it does not go through
    main(); without the same checks a stale or wrong lite APK could be
    published. Mirrors the full-APK validation: exactly one signer, the declared
    versionName, the expected ABI set, then the copy and SHA256SUMS-lite.
    """
    abis = expected_abis("stable")
    apks = sorted(apk_dir.glob("*-lite-*.apk"))
    if len(apks) != 1:
        fail(f"expected exactly one lite apk in {apk_dir}, found {len(apks)}: {[p.name for p in apks]}")
    apk = apks[0]
    if apk.name.endswith("-unsigned.apk"):
        fail(f"{apk.name} is unsigned")
    apksigner, aapt2 = build_tool("apksigner"), build_tool("aapt2")
    info = badging(aapt2, apk)
    signer = signer_sha256(apksigner, apk)
    version_name = repo_version_name()
    if version_name and info["versionName"] != version_name:
        fail(f"{apk.name}: versionName {info['versionName']} is not the declared VERSION_NAME {version_name}")
    if "-pre." in info["versionName"]:
        fail(f"{apk.name}: a stable lite apk must not carry a preview versionName")
    if info["abis"] != abis:
        fail(f"{apk.name}: native code {info['abis']}, expected {abis}")
    dist.mkdir(parents=True, exist_ok=True)
    shutil.copy2(apk, dist / apk.name)
    digest = sha256(dist / apk.name)
    (dist / "SHA256SUMS-lite").write_text(f"{digest}  {apk.name}\n", newline="\n")
    print(f"lite: {apk.name} v{info['versionName']} ({info['versionCode']}) signer {signer[:16]}... -> {dist}")


def main():
    if len(sys.argv) >= 2 and sys.argv[1] == "--lite":
        if len(sys.argv) != 4:
            fail("usage: release_assets.py --lite <apk-dir> <dist-dir>")
        validate_lite(Path(sys.argv[2]), Path(sys.argv[3]))
        return
    if len(sys.argv) != 4 or sys.argv[3] not in ("stable", "preview"):
        fail("usage: release_assets.py <apk-dir> <dist-dir> <stable|preview>")
    apk_dir, dist, channel = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    abis = expected_abis(channel)
    metadata = json.loads((apk_dir / "output-metadata.json").read_text(encoding="utf-8"))
    apksigner, aapt2 = build_tool("apksigner"), build_tool("aapt2")

    by_abi = {}
    for element in metadata["elements"]:
        abi = next((f["value"] for f in element.get("filters", []) if f["filterType"] == "ABI"), None)
        if abi:
            by_abi[abi] = element
    if sorted(by_abi) != sorted(abis):
        fail(f"expected APKs for {abis}, output-metadata.json lists {sorted(by_abi)}")

    # Never add to a dist/ that still holds a previous run's output: a stale ABI
    # APK or a SHA256SUMS naming a file this run did not write would be uploaded by
    # publish_release.sh's bare dist/* glob.
    expected_apk_names = {by_abi[abi]["outputFile"] for abi in abis}
    if dist.exists():
        allowed = {"SHA256SUMS", "throne-update.json", "LICENSE", "NOTICE", "SHA256SUMS-lite"}
        foreign = sorted(
            p.name for p in dist.iterdir()
            if p.is_file() and p.name not in allowed and p.name not in expected_apk_names
        )
        if foreign:
            fail(f"{dist} already holds files this run did not produce: {foreign}; clear it first")

    dist.mkdir(parents=True, exist_ok=True)
    legal = copy_legal(dist)

    apks = {}
    for abi in abis:
        element = by_abi[abi]
        apk = apk_dir / element["outputFile"]
        if apk.name.endswith("-unsigned.apk"):
            fail(f"{apk.name} is unsigned")
        if not apk.exists():
            fail(f"{apk} is missing")
        apks[abi] = (element, apk)

    # apksigner and aapt2 dominate the runtime: each call spawns a JVM or a
    # native tool, and the three APKs are ~40 MB each. The APKs are independent,
    # so inspect them concurrently (each worker runs both tools plus the SHA-256
    # of its APK, which is also needed below); the validation stays sequential
    # because it compares the APKs with each other.
    def inspect(apk):
        return badging(aapt2, apk), signer_sha256(apksigner, apk), sha256(apk), apk.stat().st_size

    with ThreadPoolExecutor(max_workers=len(apks)) as pool:
        pending = {abi: pool.submit(inspect, apk) for abi, (_, apk) in apks.items()}
        inspected = {abi: future.result() for abi, future in pending.items()}

    manifest = None
    assets = {}
    for abi in abis:
        element, apk = apks[abi]
        info, signer, digest, size = inspected[abi]
        if info["versionCode"] != element["versionCode"] or info["versionName"] != element["versionName"]:
            fail(f"{apk.name}: version {info['versionName']} ({info['versionCode']}) differs from output-metadata.json")
        if info["packageName"] != metadata["applicationId"]:
            fail(f"{apk.name}: package {info['packageName']} differs from {metadata['applicationId']}")
        if info["abis"] != [abi]:
            fail(f"{apk.name}: native code {info['abis']}, expected [{abi}]")
        if ("-pre." in info["versionName"]) != (channel == "preview"):
            fail(f"{apk.name}: versionName {info['versionName']} does not match the {channel} channel")

        common = {
            "packageName": info["packageName"],
            "versionName": info["versionName"],
            "versionCode": info["versionCode"],
            "minSdk": info["minSdk"],
            "signerSha256": signer,
        }
        if manifest is None:
            manifest = common
        elif manifest != common:
            fail(f"{apk.name} differs from the other APKs: {common} != {manifest}")

        shutil.copy2(apk, dist / apk.name)
        assets[abi] = {"name": apk.name, "size": size, "sha256": digest}

    sums = list(assets.values()) + list(legal.values())
    (dist / "SHA256SUMS").write_text("".join(f"{a['sha256']}  {a['name']}\n" for a in sums), newline="\n")
    # throne-update.json is the in-app updater manifest; only the stable channel publishes the Releases the
    # updater reads, so preview artifacts carry the APKs and SHA256SUMS only.
    if channel != "stable":
        print(f"channel {channel}: skipped throne-update.json")
        return
    update = {
        "schema": 1,
        "packageName": manifest["packageName"],
        "channel": channel,
        "versionName": manifest["versionName"],
        "versionCode": manifest["versionCode"],
        "coreRef": core_ref(),
        "minSdk": manifest["minSdk"],
        "signerSha256": manifest["signerSha256"],
        "assets": assets,
    }
    (dist / "throne-update.json").write_text(json.dumps(update, indent=2) + "\n", newline="\n")
    print(json.dumps(update, indent=2))


if __name__ == "__main__":
    main()
