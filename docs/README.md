# Documentation index

Design, build and process docs for Flrone. New to the project? Start with the
top-level [README](../README.md) and [AGENTS.md](../AGENTS.md); the specifications
live in [openspec/](../openspec/).

## Architecture
- [architecture.md](architecture.md) — layer map and data ownership
- [transport-invariants.md](transport-invariants.md) — bridge transport invariants
- [atomic-write-protocol.md](atomic-write-protocol.md) — durable document writes
- [backup-restore.md](backup-restore.md) — `.thrbackup` format and restore
- [dns-fakeip-scoped-ab.md](dns-fakeip-scoped-ab.md) — scoped FakeIP flag and A/B follow-up
- [adr/](adr/) — architecture decision records

## Bridge & UI
- [bbox-bridge.md](bbox-bridge.md) — the Kotlin/Dart bridge layer
- [bbox-flutter.md](bbox-flutter.md) — the Flutter module
- [ui-consistency.md](ui-consistency.md) — Prism migration UI contract
- [prism-upstream.md](prism-upstream.md) — vendored Prism UI baseline and drift policy

## Build & release
- [local-build.md](local-build.md) — full workstation build without CI
- [release-runbook.md](release-runbook.md) — preview/stable release and API-5xx fallback
- [release-flavors.md](release-flavors.md) — `full` / `lite` editions
- [core-upgrade.md](core-upgrade.md) — kernel pin upgrade runbook
- [toolchain-upgrade.md](toolchain-upgrade.md) — SDK/NDK/Go/Flutter bumps
- [github-workflow.md](github-workflow.md) — branch model and release channels (local prerelease + CI stable)
- [naming.md](naming.md) — vocabulary and naming conventions

## Performance
- [perf/perf-baseline.md](perf/perf-baseline.md) — measurement baseline
- [perf/perf-kernel.md](perf/perf-kernel.md) — kernel throughput/CPU
- [perf/perf-bridge-audit.md](perf/perf-bridge-audit.md) / [perf/perf-host-audit.md](perf/perf-host-audit.md) / [perf/perf-ui-audit.md](perf/perf-ui-audit.md)

## Process
- [roadmap.md](roadmap.md) — where the project is heading
- [device-checklist.md](device-checklist.md) — pre-release device gate
- [archive/](archive/) — superseded docs

## Licensing

Third-party components and their licences — including the embedded sing-box
kernel fork (GPL-3.0 plus a name/association additional term), the Throne base
and the vendored Prism UI — are listed in the repository-root
[NOTICE](../NOTICE). The full licence text is [LICENSE](../LICENSE).
