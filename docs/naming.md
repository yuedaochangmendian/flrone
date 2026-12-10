# Naming

One vocabulary for the app's own code. The UI's Chinese terms are the source:
**配置 / 节点 / 订阅 / 代理**. Code that means one of them uses the matching
English word; a concept does not keep a second name in another layer.

## Prefixes: the layer is in the name

| Prefix | Layer | Meaning | Rule |
| --- | --- | --- | --- |
| `Flrone*` | Android host / bridge (Kotlin) | Product-side host responsibilities: `FlroneBridge`, `FlroneCatalog`, `FlroneProfiles`, `FlroneUiPush`, `FlroneActivity`. | New host/bridge code belongs here; Flutter code does not use this prefix. |
| `Dart*` | Kotlin-side readers of Dart-owned documents | `DartProfileStore`, `DartProfileWriter`: markers that these are *not* Kotlin-authoritative data. | Only for the Dart-owned JSON document boundary. |
| `Box*` | Flutter app control plane | B-box/Bettbox lineage, not a product brand: `BoxApp`, `BoxController`, `BoxPage`, `BoxPanel`, `BoxAspect`. | Only for the controller/page skeleton; do not invent new `Box*` domain names. |
| `Prism*` | Vendored UI kit | `PrismApp`, `flutter/lib/ui`: the single UI/style authority (`ui/ui.dart`, `ui/widgets.dart`). | App code consumes it; do not build a second UI vocabulary. |
| `Throne*` | FFI / kernel legacy | `ThroneFFI`, `ThroneKernel`, `ThroneInstance`, `throne_*` C ABI. | Kernel/C-ABI boundary only; never for new app components. |

Domain words (`Configuration*`, `Node*`, `Subscription*`, `Proxy*`, `Route*`,
`Test*`, `Kernel*`) carry meaning on their own; they are not layer prefixes.
`RouteProfile` is a routing document, not a `Configuration`.

## Canonical terms

| Term | Meaning | UI word | Retired names |
| --- | --- | --- | --- |
| `Configuration` | A card in the Profiles screen: a set of nodes, local or remote. | 配置 | `ProxyGroup`, `GroupRow`, B-box `Profile` |
| `Node` | One proxy entry inside a configuration. | 节点 | `ProxyEntity`, `ProfileRow`, `ProxyNode` |
| `Subscription` | A remote configuration (`Configuration` whose URL is set); a mode of a configuration, not another type. | 订阅 | remote profile, sub |
| `Proxy` | The Proxies screen and its presentation (cards, list, settings). No data type of its own. | 代理 | — |
| `Outbound` | The protocol payload of one node (sing-box `outbound`). Owned by the kernel model. | — | — |
| `RouteProfile` | A routing document profile. Unrelated to a configuration. | 路由配置 | — |

## Settings key spelling: two layers, two conventions

A settings row has two names, and they are spelled differently on purpose:

| Name | Declared in | Spelling | Example |
| --- | --- | --- | --- |
| **Bridge key** (Dart-facing) | `SettingsSchema.kt`, Go `settingSpecs.bridgeKey` | camelCase | `utlsFingerprint` |
| **Row key** (persisted column) | `SettingsRegistry.kt`, Go `configXSetting` | snake_case | `utls_fingerprint` |
| **Host row key** | `Constants.kt` (`configurationStore`) | camelCase | `proxyApps`, `serviceMode` |

The Go settings document carries both kinds, so it legitimately mixes spellings.
Host-owned rows are Android-only (`SettingsRegistry.ANDROID_KEYS`) and a backup
filters them out; registry rows are the shared Throne columns.

**An audit must classify by declaring layer, not by spelling alone.** Reading the
Go field map — which spans both layers — as if it were the registry reports the
host keys as violations. They are not: `Constants.kt` is uniformly camelCase.

`tools/gen_settings_schema.py` resolves a bridge key to its row name against the
registry first, then `Constants.kt`, so a row always points at the column the
Kotlin readers use.

### The Go mirror is a checked contract, not a runtime table

`settings_schema.go`'s `settingSpecs` mirrors `SettingsSchema.kt`. **Nothing in Go
reads it at runtime**: the host resolves a bridge key to its rows before anything
crosses, and the builder reads the resolved rows through
`configSettingDefinitionsByKey`. Go has no settings action at all.

It is kept because the two languages must not drift apart unnoticed, and it is
kept honest by two readers rather than by hope:

- `settings_schema_mirror_test.go` — unique bridge keys, an apply level in 0..3,
  one row per direct codec, and a direct row's width equal to its stored column's.
- `tools/diagnostics/settings_defaults_contract.py` — the same rows against
  `SettingsRegistry.kt`.

A reader that only runs in CI is still a reader; a table with none is dead weight.
Do not add a Go consumer for it — there is no bridge-key path in Go to serve.

## Boundaries that keep their names

These are contracts, not app vocabulary. Renaming them is a wire/format break,
so they stay:

- **Document format**: `profiles.json`, its `profiles` / `groups` arrays, `nextProfileId`, `nextGroupId`, `gid`; the format classes `ProfilesDocument` and `AppliedProfilesDocument` (the Kotlin `applyDocument` payload).
- **Selection document**: `profile_selection.json` and `ProfileSelectionDocument`; its `selectedProfileId` field names the selected **member/node** inside `currentGroupId`, while the dashboard wire key `selectedProfileId` names a **configuration/group** id. Both uses keep the spelling: they denote different things, and `BoxController` separates them as `selectedConfigurationId` / `selectedMemberId`.
- **Bridge protocol**: the `profiles.platform` op name and every payload key (`id`, `groupId`, `profileId`, `nodeId`, `selectedProfileId`, `single`, `remote`, …); event type `profiles`.
- **Settings keys**: `profileId`, `profileCurrent`, `profilesMode`, `proxySelected` and the rest of the persisted keys. (`lastProfileId` is retired: the selection document is the only memory of the chosen profile.)
- **Kotlin document readers**: `DartProfileStore`, `DartProfileWriter`, `FlroneProfiles` / `FlroneProfileWire` keep the document/wire vocabulary.
- **FFI / Go**: `throne_*` exports, generated bindings, `live_exports.txt`, the kernel's `profiles_doc.go` JSON and `profile*` action names.
- **Upstream Room columns**: `groups`, `profiles`, `user_order`, `display_order` (the legacy reader only).
- **Legacy Kotlin packages**: `io.nekohasekai.sagernet` / `moe.matsuri.nb4a` stay for Manifest, service and native-callback compatibility; they are not a landing place for new code (see `docs/architecture.md`).
- **l10n keys**: the English source strings are UI labels, not identifiers.
- **Route profiles**: every `RouteProfile*` / `routeProfiles` name stays; it is a different concept. `TurnProfiler` is a performance profiler, not a configuration.
- **File suffixes**: page widgets live in `*_page.dart`; multi-page legacy libraries (`configurations.dart`, `settings.dart`, `settings_pages.dart`, `appearance.dart`, `network_shared.dart`) are deliberately left untouched until they can be split without moving business logic.

At a boundary, map explicitly in one place (a bridge wire function or a JSON
codec) instead of naming the app type after the wire key. Run
`python3 tools/diagnostics/naming_audit.py --strict` to see the remaining
`Profile*`/`Configuration*` split, legacy package references, `selectedProfileId`
sites and page-suffix anomalies; the audit is read-only and reports known
boundaries rather than asking for mechanical renames.

## Migration

The rename is staged so each step compiles and has its own tests:

1. Dart UI: `ProfileCard` → `ConfigurationCard`, `ProfileForm` → `ConfigurationForm`, `ProfilesPage` → `ConfigurationsPage`, `ProfileDetailsPage` → `ConfigurationDetailsPage`, `ProfileEditor` → `ConfigurationEditor`, `ProfileOrderPage` → `ConfigurationOrderPage`, `ProfileQuota*` → `SubscriptionQuota*`; files and imports follow.
2. Dart data/bridge:
   - done: `ProfileRow` → `NodeRow`, `GroupRow` → `ConfigurationRow`, `ProfileStore*` → `ConfigurationStore*`, `ProfileDocument*` → `ConfigurationDocument*`, `ProfilesMigrationResult`/`migrateProfilesFromRoom` → `ConfigurationMigrationResult`/`migrateConfigurationsFromRoom`, and the store's node operations (`createProfile` → `createNode`, …). `ProfilesDocument`, `nextProfileId`/`nextGroupId`, the `profiles`/`groups` arrays and `AppliedProfilesDocument` (the Kotlin `applyDocument` payload) stay: they are the document/bridge format.
   - done: `BoxController.profiles`/`selectedProfileId` → `configurations`/`selectedConfigurationId`, `profilesProvider`/`selectedProfileIdProvider` → `configurationsProvider`/`selectedProfileProvider`, `profileXxx` bridge helpers → `configurationXxx` (wire keys untouched). The selection document's `selectedProfileId` field stays: it is a member id, not the controller's configuration id.
3. Kotlin domain: `ProxyGroup` → `Configuration`, `ProxyEntity` → `Node`, `ProfileManager` → `NodeManager`, `GroupRepo` → `ConfigurationRepo`, `DataStore.selectedProxy`/`currentProfile` → `selectedNodeId`/`currentNodeId`.
4. Kotlin bridge/tests/docs: `FlroneProfiles`/`FlroneProfileDuty` and the test names follow; audits and this document are updated together. Not started: legacy package names stay (see boundaries above).
5. Dart page files: single-page widgets move to `*_page.dart` with imports/tests following; the remaining multi-page libraries are recorded as known anomalies by the audit instead of being split.
