# The B-box bridge

> Status 2026-11-19 (P13): current. `Capabilities.kt` is the source of truth for what exists; `tools/diagnostics/channel_audit.py` (wired into CI) enforces the Dart/Kotlin contract in CI (pull requests and the stable-release gate). Earlier revisions of this document described an AIDL/SagerConnection service with a `ProxyInstance`/`TrafficLooper` core; none of that exists any more — see "Kernel ownership" below.

The ported interface (`:bboxui`) renders one immutable snapshot and sends every gesture through one object. This document describes the layer in `app/src/main/java/io/flrone/bridge` that assembles that snapshot and dispatches those gestures, and how it relates to the Dart-owned kernel and data.

## Why a bridge at all

The B-box screens (FlClash's) are written against a controller that exposes

* a snapshot — `dashboard`, `groups`, `profiles`, `preferences`, traffic history, logs, connections;
* an action bus — `box.act('mode.set', {...})`, `box.act('service.start')`, `box.act('proxy.select', {...})`;
* change notifications — one flow per aspect, so a screen rebuilds only what changed.

Throne's backend is spread across the preference store (`DataStore`), the profile/group repositories, the routing profile and the kernel service. The bridge gives the screens the first shape: it mirrors the pieces into one immutable `FlroneUiState`, publishes change events, and routes actions to the right owner without the UI talking to databases or the VPN service directly.

## Shape (P12)

```
  UI engine (Flutter) — the only engine
  ┌──────────────────────────────────────────────┐
  │ FlroneBridge / FlroneCatalog                 │
  │ FlroneEgress / FlroneCommands / FlroneKernel │
  │ FlronePlatformBridge (channels)              │
  │ KernelService + KernelWorker + ThroneKernel  │  (dart:ffi, adopts NativeCoreOwner)
  └─────────────┬────────────────────────────────┘
                │ io.flrone/box channel
                ▼
  Android platform: VpnService fd, notifications, SAF, PackageManager, Logcat,
  prefs/data.path, profile/route documents
```

* `Capabilities.kt` is the single manifest of which channels/actions are wired.
* `channel_audit.py` cross-checks every Dart call — including the `_call` / `_callHost` wrappers and the in-process kernel driver's `host.call('…')` host boundary — against its Kotlin handler, every Kotlin `emit` against a Dart consumer, and every channel name declared under `flutter/lib/**/*.dart` against one in `io/flrone/**/*.kt`; dynamic sites and the `native_core` / `ui_subscriptions` / `profiles_doc` method tables are gated by explicit allowlists and `--self-test`.
* `action_contract.py` cross-checks the JSON action-bus methods across the Go constants, Go registry, Dart `ActionMethod` enum and Kotlin `Core.runAction` wire strings. **The authoritative method count is the `Go constants: … (… requests)` line printed by that script; this document intentionally does not duplicate it.**

| File | Role |
| --- | --- |
| `FlroneBridge.kt` | Mirrors service state (delivered in-process by `BaseService`), the catalog and repo listener callbacks into `FlroneUiState`; debounces bursts and publishes run time/memory on an adaptive cadence (`BackgroundCadence`: 1 s while a window is visible, 5 s hidden, 2 s/10 s on a low-RAM device; a resume publishes immediately). |
| `FlroneCatalog.kt` | Maps a Throne group to a B-box group and its members to nodes; a subscription group is also a B-box profile card with quota/expiry. Profiles come from the Dart-owned document via `DartProfileStore`, not from a reconstructable `ProfileManager` snapshot. |
| `FlroneMode.kt` | The outbound mode switch, implemented as a routing-profile rewrite (see below). |
| `FlroneEgress.kt` | Outbound IP / country / organisation, probed through the running mixed inbound or the phone's own connection while stopped; several sources are raced under an 8 s budget and the winner is named on the wire. |
| `FlroneCommands.kt` | The write half: start/stop, mode, selection, tests, subscription refresh, delete, open URL. |
| `FlroneKernel.kt` | Builds the `StartOptions` payload from the Dart-owned profile document and forwards Android-side duties (VPN fd, Wi-Fi/SSID, reload/stop signals) into the UI engine's kernel driver. Holds no kernel handle. |
| `app/.../flutter/FlronePlatformBridge.kt` | The UI engine's channel host: turns the bridge state into `dashboard` / `rates` / `profiles` / `groups` events and the actions into calls the Flutter screens make. |
| `EventPump.kt` | The one outbound queue behind every event the UI engine pushes: `state` (same-type snapshots supersede in place — one slot per type, newest value, `<lane>.superseded` diagnostic; the 1024 bound is only a leak stop, not eviction), 256-entry `priority` and `bulk` lanes, drained at 32 messages or every 16 ms with one bulk turn after eight priority messages. The bulk lane encodes on the producing thread and only while a listener is attached, so an unwatched feed costs nothing. Pure JVM; `FlronePlatformBridge` supplies the `Handler` adapter. |
| `app/.../flutter/KernelServiceActions.kt` | The narrow host duties the UI bridge's kernel arms call (`config.prepare`/`config.fingerprint`/`config.applied*`, `service.*`, `state.*`, `wifi.watch`); the former headless `io.flrone/service` bridge and its channel are gone. |

## Data mapping (the live snapshot)

| B-box | Source | Note |
| --- | --- | --- |
| `dashboard.status` | `DataStore.serviceState` + the service's `profileName` | `startedAt` is stamped when the state first becomes `Connected`. |
| `dashboard.modes` / `mode` | `FlroneMode` (configuration store) | Rule / Global / Direct, see below. |
| `dashboard.groups[]` | Dart profiles document (`DartProfileStore` → `FlroneCatalog`) | `selected` is the mirrored settings choice (`DataStore.selectedProxy`), a derived copy of `profile_selection.json`; the document is the build authority (`ConfigPrepare.kt` / `SelectionMirror.kt`). |
| node `delay` / `testedAt` | the profile document's `latency` / `latencyAt` | Stored in ms. |
| `dashboard.profiles[]` | subscription groups | `traffic` / `expiry` from `groups.sub_metadata_json`. |
| `dashboard.egress` | `FlroneEgress` | IP, country, organisation, ASN, family, answering endpoint. |
| `dashboard.memory` | `Runtime` + the core status snapshot (FLS1) | `core`/`rss`; `app`/`heapInuse` from the host heap. |
| `dashboard.intranet` | `lanWire` / `lanSet` | Mixed inbound "Allow LAN" and port. |

## Actions

`box.act(...)` / `box.call(...)` and the in-process kernel driver's `host.call(...)` names are the channel contract; handlers live in `FlronePlatformBridge.kt` (and `NativeCoreChannel.kt` for `io.flrone/native_core`) and are audited by `channel_audit.py`. The action-bus method count is emitted by `action_contract.py`; the table below lists representative writes, not an exhaustive enumeration:

| Action | Implementation |
| --- | --- |
| `toggleService` | Starts/stops the service; a start with nothing selected is refused. |
| `setMode` | `FlroneMode.set` then reload when running. |
| `selectProxy(group, tag)` | No channel arm: Dart resolves the member/group from `profiles.json`, mirrors the settled ids into settings through `profiles.platform` → `selection.mirror` (`FlroneProfileDuty.kt` / `SelectionMirror.kt`), projects them into `profile_selection.json`, and a running core switches in place (Go `groupsSelect`). The settings keys are derived only — `ConfigPrepare.kt` never reads them back. |
| `testNodeAwait` | Starts a `TestSessionClient` session against the specified group/node; results are published back as events. |
| `groups.visible` | `FlroneGroupsWire` sends group **counts** every other screen renders and, **only while the Proxies screen is open**, the node rows — that larger shape rides the bulk lane, so the UI decodes it inline or on an isolate above 50 KiB (`bulkDecodeBytes`). The outbound picker's flat node metadata is no longer a channel: the Go `groupNodes` action reads the Dart-owned `profiles.json` (ADR 0004 P4). |
| `ui.visible` | The UI lifecycle observer tells the bridge whether a frame can be drawn; while hidden the 1 s rates tick skips its dashboard snapshot. The traffic attribution poller is deliberately not gated: it feeds the ledger, not a frame. |
| `speedTest.*` | `FlroneSpeedTest` runs a Bettbox speed test in the kernel through the running instance's own outbound; query/cancel/servers/outbounds are separate actions. |
| `backup.*` | The create/restore write path is Dart-owned (`services/backup_write.dart`); the host keeps only the read-only SAF/THRN decode (`FlroneBackup.open` / `openJson`). On stock Android (no public `libsqlite3.so`, so the Dart ffi path is null) create/restore use narrow host data-plane methods implemented by `FlroneRoomSnapshot`: `backup.container` (parameterized SQL Dart authors, host executes on the backup's own container file — ADR 0006 stage C2c1 retired `data.roomSql` and its `openRoom`; only files in the app's own storage are opened, `sager_net.db`, the documents directory and the rule-set catalog are refused), `settings.snapshot`/`markers.snapshot` (the live documents the export carries) and `settings.restore`/`markers.restore` (the merge + whole-set replace, including the selection repair). ADR 0006 stage C2c2a removed the live-Room half: profiles/groups come from Dart's `profiles.json`, routes from the kernel's route documents, settings/markers from their documents. Dart maps/stages rows and is the only writer of profiles.json. |
| `profiles.platform` | The profile editor's ONE platform duty: `{op, payload}` into `FlroneProfileDuty` (parsing/validation, the subscription seam `subscription.due` — `subscription.fetch` is the separate host fetch arm — selection settings, auto-selector runtime, plus the narrow document side effects `sort.reposition` and `revision.edit`). The document-only ops (`stats`, `reorder`, `clearTestResults`, `nodeList`, `nodeReorder` and the configuration editor's `config`/`read`/`write`) are Dart's (`ProfileDocumentService`), reading/writing `profiles.json` through the `ConfigurationStore`; other data writes go through `profiles.applyDocument` into `ProfileStoreSource.apply`, so Dart stays the document's only writer. `platform_duty_audit.py` holds the op table to the Dart call sites and keeps the Dart-owned ops off the boundary. |

The one-time `data.legacyRows` read was removed with the legacy seed chain
(`LegacyRoomReader`, the Dart migration and `reMigrateFromRoom`): a missing
`profiles.json` is now an empty document, and a `.thrbackup` restore is the
supported way to bring old data back.

## Outbound mode

Throne has no `route.final` switch; a route profile's default outbound and rule list decide where traffic goes. The Go config builder (`configBuildRouteProfile`) rewrites the profile before generating: **Rule** uses it as saved; **Global** drops the rules and defaults to `proxy`; **Direct** defaults to `direct`. The `hijack-dns` rule survives every mode, and the rewrite is on an in-memory copy.

## Kernel ownership

The kernel runs in the UI engine's Dart driver and is owned process-wide by Kotlin's `NativeCoreOwner`; there is no headless service Flutter engine and no AIDL:

* `KernelService` + `KernelWorker` + `ThroneKernel` (in `flutter/lib/core/`) adopt the process-level handle from `NativeCoreOwner`; the driver starts a core through the owner only when none is running. The C ABI is `libthrone.so` via `throne_*` exports; `tools/bindgen/live_exports.txt` is the single source of truth — **35 live exports** (see its `# Total live exports: 35` header), checked three ways by `symbol_audit.py`. The message port is attached by the UI engine and detached with its own token on teardown (`throne_detach_message_port`, ADR 0009): a destroyed engine leaves no port behind for Go to post into, and a late detach cannot silence the engine that replaced it.
* Closing the UI only detaches its driver: a running core keeps its handle, and the next UI engine adopts it. A tile/boot/always-on start builds its config natively (`NativeConfigBuild`) when no accepted record matches.
* Android duties (VPN fd, notifications, widget/tile/shortcuts, Wi-Fi state) are in-process. A stop/reload from a widget or notification signals the UI kernel through `FlroneKernel.onStopWanted` / `onReloadWanted`; with no UI engine the same path rebuilds natively (`BaseService.reloadNative`), and there is no host-held FFI handle to close.
* The kernel's status snapshot is the sole source of the notification speed line. `state.stats` publishes it into the same shape the removed service-side traffic looper produced.
* The heartbeat asks `throne_Instance_alive` before counting a miss, so a read that races a closing box cannot trigger a false restart; lifecycle lines go to `core.log` for post-hoc diagnosis.

## The data plane moves to Dart

`data/sqlite.dart` is the platform SQLite over `dart:ffi` (no `sqflite` — the AAR cannot register plugins), and after ADR 0006 stage C2c2b2 its only caller is the backup writer (THRN container transport on desktop/CI). `data.path` still answers the app's database path as a *location fact* (Dart derives `files/documents` from it), but nothing opens a live database through it: the live stores are `SettingsJsonStore` (settings/markers), the kernel's Go route documents, and `profiles.json` (ADR 0006).

The retired `sager_net.db` has **no reader in the app any more**. The one-time
`LegacyRoomReader` / `data.legacyRows` seed chain (profiles and settings
documents) was removed in v4.17.x: a missing document is simply an empty
document, and restoring a `.thrbackup` is the supported migration path for an
old install. The UI settings documents (`ui_settings.json`/`preferences.json`)
were retired in this change: they were only ever seeded from SharedPreferences and
merged with prefs winning, so they were a dead duplicate of SharedPreferences.
`HostFactsStore` now owns the single Kotlin-written host facts document
(`host_facts.json`); it never touches the old database.

Backups and WebDAV are Dart-owned (`services/backup_*`), with `FlroneBackup` limited to read-only THRN/SAF decoding. P14 keeps backups working through the parameterized SQL transport and the settings/markers document ops — no live-Room op and no second SQLite (which would need untestable JNI and contradict ADR 0005's single-writer rule). `legacy_reader_audit.py` now pins the retirement: no Room residue, no legacy seed or UI-document chain, and the removed symbols fail the build if they return.

## Removed instead of stubbed (v4.14.0)

The B-box-only screens — `terminal`, `capture.*`, `remote.*`, `reports`, the `stun`/`quality`
tools, `endpoints` (tailscale/openvpn/openconnect/usbip) and `taildrop` — are **deleted**, not
left as `unsupported` fall-throughs: their pages, `box_api` extensions, controller state and
`Capabilities.kt` flags went together (CHANGELOG 4.14.0, "Removed"). `Capabilities` stays the
single source of truth and now advertises only screens this bridge answers.

Wired since the earlier drafts: connections and logs (the core connection feed and `FlroneLogs`), profile import (`addProfile`, scanner/file flows), the per-node probe (`dashboard.probe.*`), backup read/decode (`files.open`), and the kernel speed-test surface.
