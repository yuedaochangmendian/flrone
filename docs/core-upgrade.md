# Core pin upgrade runbook

How to move the kernel (`THRONE_CORE_REF` in `nb4a.properties`) to a newer
`throneproj/Throne` commit without shipping a broken APK. The core is **not**
developed in this repo: CI clones the pinned commit and applies this repo's
overlay on top. Everything below is about re-validating that overlay against a
new upstream tree.

Before touching anything, run the drift report (a **manual** tool — `ci.yml`
does not run `core_pin_report.py`; run it yourself when planning a pin bump):

```bash
python3 tools/diagnostics/core_pin_report.py --ext        # pinned vs dev + ext tag
python3 tools/diagnostics/core_pin_report.py --json --ref dev > /tmp/core.json
```

`--ref` accepts a branch or SHA; `--ext` also compares `SINGBOX_EXT_VERSION`
with the latest `yuedaochangmendian/sing-box-ext` tag. Read the reported commit
counts for `core/mobile`, `core/internal`, `core/gen/libcore.proto` and
`core/go.mod` — those are exactly the surfaces the overlay replaces or edits.
See [`tools/diagnostics/core_pin_report.py`](../tools/diagnostics/core_pin_report.py).

## 1. Worktree

Do the investigation in a **separate worktree**, never on the `main` checkout:

```bash
git worktree add -b bump/core-<short-sha> ../core-bump main
cd ../core-bump
```

Keep `main` clean so a failed experiment can be abandoned with
`git worktree remove --force`. All pin edits, overlay diffs and test builds
happen in the worktree; only a fully green branch is merged as a PR.

## 2. Overlay patch series discipline

`buildScript/core-patch/` is an **overlay**, not a patch queue that merges:
`apply-core-patch.sh` copies whole files over the upstream checkout, so an
overlay file silently wins and an upstream shape change shows up later as a Go
compile error. Treat each logical change as its own reviewable commit:

1. Fetch the new commit shallowly into a scratch checkout and apply the overlay:

   ```bash
   bash buildScript/apply-core-patch.sh /path/to/Throne
   python3 tools/diagnostics/core_patch_audit.py --checkout /path/to/Throne
   (cd /path/to/Throne/core && go test ./mobile/ -count=1)
   ```

2. Diff the **upstream** files at the old and new pins for every file the
   overlay owns (see the header comment in `apply-core-patch.sh`). Renamed
   fields, changed handler signatures and new required interface methods do not
   merge — update the matching file under `core-patch/` first, one concern per
   commit. Do not "fix" the overlay by weakening `core_patch_audit.py`.
3. Regenerate only what changed: `tools/bindgen/bindgen.py` for the `throne_*`
   C ABI and `tools/gen_settings_schema.py` for settings. Keep generated
   outputs in the same commit as the generator change.

   Bindgen owns six checked-in artifacts (both `bridge_symbols.h` copies,
   `bridge_calls.go`, `bridge_runtime.go`, `dartbridge.go`, `throne_ffi.dart`).
   After changing a template or an output, run the idempotence gate — it
   regenerates the full pipeline (`bindgen.py` → gofmt → `prune_exports.py` →
   gofmt) into a temp dir and fails on any byte difference:

   ```bash
   python3 tools/diagnostics/bindgen_check.py --go-src /path/to/Throne/core/mobile
   ```

   CI runs the same gate in the `build` job against the pinned patched tree
   (`$THRONE_DIR/core/mobile`), next to the preamble/linkage audits. The
   `--go-src` tree is required: two generated bodies depend on the real Go
   sources, so a generation against an empty directory is not comparable.
   The checked-in files are authoritative: if the gate reports drift, port the
   change into the generator (or regenerate), do not edit the generator to
   match a stale output.
4. Set the new pin (one commit, by itself):

   ```text
   nb4a.properties: THRONE_CORE_REF=<full 40-char commit sha>
   ```

   An immutable SHA, never a moving branch — CI cache keys are built from it.

## 3. Kernel pin alignment

There is exactly one kernel: `MiChongs/sing-box` at tag
`v1.15.0-beta.3-xiaobaf14g.1`, used as published — a SagerNet 1.15.0-beta.3 base
with MiChongs REALITY / XHTTP / VLESS-encryption. Nothing is patched into it; the
app's bridge is layered on top under `buildScript/core-patch/core`. Its pin lives
in `buildScript/apply-core-patch.sh`:

```text
SINGBOX_FORK_REPO="${SINGBOX_FORK_REPO:-github.com/MiChongs/sing-box}"
SINGBOX_FORK_VERSION="${SINGBOX_FORK_VERSION:-v1.15.0-beta.3-xiaobaf14g.1}"
```

The script rewrites `core/go.mod` in place and repeats every replace the fork
declares for itself; all of them are published Go modules. It also drops Throne's
own `replace github.com/sagernet/sing-openvpn => github.com/throneproj/sing-openvpn`
line: nothing in the checkout imports that module directly, and the kernel's
OpenVPN code does not build against that fork. Finally
`buildScript/core-patch/port-michongs-kernel.py` brings the handful of Throne
files that were written against the retired fork's kernel interfaces over to the
published kernel's (`tlsfragment.NewConn`, the unified `adapter.VPNEndpoint`
surface, `adapter.PlatformInterface.UnderAppStore`, the removed per-outbound
traffic counter and auto-selector files); each edit is an exact text match, so a
Throne bump that changes those files fails there instead of silently losing the
port. When the fork moves:

1. Bump `SINGBOX_FORK_VERSION` and refresh `REPLACES` in `apply-core-patch.sh`
   from the new tag's own `go.mod` (a replace inside a dependency is ignored).
2. Re-run `apply-core-patch.sh` and confirm the resulting
   `replace github.com/sagernet/sing-box => …` line names the new tag.
3. `go mod tidy` in the patched core must succeed; only the self-owned forks are
   outside sum.golang.org (`GONOSUMDB`/`GOPRIVATE` cover `github.com/MiChongs/*`
   and `github.com/reF1nd/*`).
4. Update the README / changelog line that names the fork tag, and regenerate
   the bundled schema (below).

### Module replace set

| Module | Fork | Version |
|---|---|---|
| `github.com/sagernet/sing-box` | `github.com/MiChongs/sing-box` | `v1.15.0-beta.3-xiaobaf14g.1` (SagerNet 1.15.0-beta.3 base + MiChongs REALITY / XHTTP / VLESS-encryption) |
| `github.com/metacubex/utls` | `github.com/MiChongs/utls` | `v0.0.0-20261204161730-77cc72a5b3e6` |
| `github.com/sagernet/sing` | `github.com/MiChongs/sing` | `v0.0.0-20261219063012-c243a09b575e` |
| `github.com/sagernet/sing-tun` | `github.com/MiChongs/sing-tun` | `v0.0.0-20261218091341-4e7edcc20cc5` |
| `github.com/sagernet/tailscale` | `github.com/reF1nd/tailscale` | `v1.106.3-sing-box-1.15-mod.1.0.20261204143253-d8e0fd9281c1` |
| `github.com/sagernet/wireguard-go` | `github.com/MiChongs/wireguard-go` | `v0.0.0-20261218091946-7092b6a312db` |
| `github.com/sagernet/sing-quic` | `github.com/MiChongs/sing-quic` | `v0.0.0-20261211120808-c78c5794c157` |
| `github.com/sagernet/cronet-go` (and `all`, every `lib/*`) | `github.com/MiChongs/cronet-go` | `v0.0.0-20261204183906-fa3ef4acdef0` (`lib/*` at `v0.0.0-20261204182903-e7c850b35976`) |

`wazero`, `quic-go`, `sing-anytls`, `sing-snell` and `easytier-go` resolve to the
MiChongs/reF1nd forks from the fork's own `go.mod` (a replace in a dependency is
ignored, so this repo repeats them).

The pin is parameterised, never a hard-coded path: `SINGBOX_FORK_REPO` and
`SINGBOX_FORK_VERSION`. For local validation against an unpublished tree, point
`SINGBOX_FORK_REPO` at the on-disk fork path — a path replace carries no version
and the script drops it. The self-owned forks are not in sum.golang.org, so
`go mod tidy` runs with `GONOSUMDB`/`GOPRIVATE` covering `github.com/MiChongs/*`
and `github.com/reF1nd/*`. The cached-tree stamp includes the fork pin (and
hashes a local fork path's tree), so a pin bump rebuilds automatically
(`--force-core` only forces one).

### Schema

`tools/local-build/local-inputs.sh` installs the committed
`flutter/assets/schema/sing-box.michongs.json` into both schema paths; it never
regenerates the schema from the kernel. `app/src/main/assets/schema/` is
gitignored and the tracked `flutter/assets/schema/sing-box.json` is the same
generated schema, so a build leaves `git status` clean; `local-release.sh` still
restores the tracked copy before publishing (and on `EXIT`, via a trap). To
re-prepare it by hand: `bash tools/local-build/local-inputs.sh --only=schema`.

The committed asset is generated by `tools/gen_michongs_schema.py` from the
patched checkout's own generator, with the tags `script/build_android.sh`
declares:

```bash
T=$(ls -d /path/to/Throne-checkout)
( cd "$T/core" && CGO_ENABLED=0 go run -trimpath -ldflags=-checklinkname=0 \
    -tags "$(sed -n 's/^TAGS="\(.*\)"$/\1/p' ../script/build_android.sh),with_purego" \
    ./cmd/schemagen -o "$OLDPWD/build/schema/xiaoba-schema.json" )
python tools/gen_michongs_schema.py --base build/schema/xiaoba-schema.json \
    --out flutter/assets/schema/sing-box.michongs.json \
    --runtime flutter/assets/schema/sing-box.json \
    --mirror app/src/main/assets/schema/sing-box.michongs.json \
    --report flutter/assets/schema/sing-box.michongs.report.json
```

## 4. Gates — all required before merge

A core bump invalidates both `throne-core` caches (pin and overlay hash), so a
full rebuild runs in CI. Do not merge on a partial run.

- **3-ABI build:** `.github/actions/throne-core/action.yml` builds
  `deployment/android-cshared/{arm64-v8a,armeabi-v7a,x86_64}/libthrone.so`,
  verifies the symbols `throne_register_callbacks`, `throne_host_call`,
  `throne_run_action` and `throne_invoke_action` in each, and checks 16 KB LOAD
  alignment on arm64 and x86_64. Regenerate
  `app/src/main/assets/schema/sing-box.json` with the same Android build tags.
- **Protocol / schema:** the generated sing-box option schema must parse and
  match the new core; the Go overlay tests (`go test ./mobile/ -count=1`) and
  `core_patch_audit.py --checkout` must pass.
- **FFI:** `tools/diagnostics/ffi_regression_test.py` and the Dart bridge tests
  in `flutter/test/` (new `throne_*` exports, callback registration). The AAR
  channel audit (`aar_channel_audit.py`) must stay within
  `tools/diagnostics/aar_channels.txt`.
- **Smoke:** `flutter analyze --fatal-infos`, `flutter test` (coverage floor),
  JVM unit tests, and the full diagnostics set from `ci.yml` — in particular
  `channel_audit.py`, `symbol_audit.py`, `action_contract.py` and
  `platform_duty_audit.py`. Manual smoke on a device: start VPN, switch a
  group, run a URLTest, open logs and export them with a 3-ABI preview APK.
- `flutter test` on this Windows host needs `BACKUP_TEST_SQLITE` pointing at a
  `sqlite3.dll` for `backup_write_test.dart` / `legacy_import_test.dart`;
  without it those two files fail for the environment, not the change. Use the
  Linux CI run as the authority.

## 5. Rollback

If a bumped pin fails a gate after merge:

1. Revert the pin commit: restore the previous `THRONE_CORE_REF` (and the
   `SINGBOX_EXT_VERSION` / `SING_FORK_VERSION` values if ext was bumped) in a
   new commit — do not force-push `main`.
2. If a preview was already published, keep it but make sure
   `releases/latest` still points at the last stable `vX.Y.Z`, not the preview
   (see `docs/release-runbook.md`). To pull a bad update from users, create a
   new patch version with the reverted pin, release it as a prerelease, then
   promote it as the new rollback tag.
3. Record the failed pin, the gate that caught it and the reason in the
   changelog / this runbook so the next attempt does not repeat it.

## 2026-11-26 spike: `bdc8be00` core bump (resolved)

**Resolved history.** The spike used ext.9 to test the new `bdc8be00` core and
stopped at the first hard failures; the resolution was to bump the fork
versions to the ext.10 / `…5979c7963e80` pair. The current pin is
`THRONE_CORE_REF=8cf3333e…` with ext.12 / `…6d72dec7be91` (§3); the ext.11
pair was the previous 1.4.5 line. The findings below are kept for the next core
bump — do not redo the ext.9 experiment:

1. **ext.9 cannot build the new dependency set.** `go mod tidy` fails because
   ext.9's `dns/transport/local/systemconfig/source_darwin.go` and
   `experimental/libbox/monitor.go` import `sing-tun/dnsinfo`, which the new
   `sing-tun` removed. Forcing the old `sing-tun` lets tidy pass, then the
   c-shared build fails on `sing-snell … undefined: N.ErrPacketTooBig` — the
   ext.9 `sing` fork predates the fix. The rebased `v1.15.0-ext.10` (whose own
   `go.mod` declares `throneproj/sing …5979c7963e80`) is a prerequisite, not an
   optimisation.
2. **Overlay merge shape.** A 24-file three-way merge over the overlay left 19
   clean and 5 conflicting: `rpc/lifecycle.go` (keep upstream `sysdns.Release`
   and the fork's `untrackDNSTunnels`), `probe/dnstunnel.go` (upstream still
   calls `startupAllowance`; the overlay renamed it `dnsTunnelAllowance`), and
   the scanner rewrite in `scan/dns.go`, `mobile/instance.go`, `mobile/test.go`
   (product decisions: resolver/WARP scans vs the fork's xdns phases).
   The overwrite semantics also silently freeze `libcore.proto`, `main.go`,
   `rpc/{scan,egress,urltest}.go` and `mobile/context.go` at the old content —
   review those diffs explicitly or the new RPCs disappear.
3. **Removed upstream packages.** `rpc/tor.go`, `rulesets/parse.go`,
   `scan/{http3_*,icmp_*,tlshttp}.go` and `torproc/` are gone; search the
   overlay and Kotlin bridge for references before building.

The investigative worktree (`E:/hu/Temp/core-bump-wt`, branch `core-bump-spike`)
was scratch only; none of its unmerged overlay edits are needed for the shipped
pin.
