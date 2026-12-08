# Route UI alignment, API serving and the proxied speed-test fetch

## Why

Five defects and one missing entry, all reported by the user or found by the
two-axis review of `3dc4aa3d..HEAD`:

1. The speed test failed with `Get "https://www.speedtest.net/api/js/servers":
   ... use of closed network connection`. The list is fetched through the box's
   own dialer, so it crosses the proxy; upstream allows 8s, and the probe dialer
   closes its tracked connections asynchronously, so an expired context surfaced
   as a broken connection rather than a timeout.
2. The two API settings appeared ineffective and a browser could not open
   Zashboard. The Clash controller emitted `external_ui: "dashboard"`, a directory
   nothing creates — the app bundles only the sing-box dashboard for the api
   service. The core therefore tried to download the default UI from GitHub into
   it, which fails on a blocked network and left the Clash UI path empty.
3. The rule editor lost a rule's name on every save, could never set
   `sniff_override_dest`, and had no row for `network_type`.
4. A rule saved with the sniff override produced a config the kernel refused:
   the native document path forwarded the row flag verbatim.
5. Pages opening on a section caption sat 35dp lower than pages that compensated,
   and the page gutter was a fixed 16 while the cards inside used the list margin.
6. The bundled `Split_CN_Direct` preset was packaged in a retired row format with
   no reader and no entry.

## What Changes

- **Speed test**: `FetchServersTimeout` 8s -> 30s, applied by
  `buildScript/core-patch/tune-probe-timeout.py` in place so the Throne-owned
  `probe.go` is not shadowed wholesale. Idempotent; refuses loudly if the constant
  moves, so a pin bump surfaces instead of silently losing the fix.
- **Clash API**: `clashAPIObject` emits only `external_controller` and `secret`.
  A Clash panel connects to that REST API; the sing-box panel keeps being served
  by the api service at `/dashboard/` from the bundled `sb-dashboard` assets.
- **Rule editor**: the save sanitizer preserves `name`; `sniff_override_dest` is
  an allowed sniff option with a toggle; `network_type` joins the condition
  catalog with the kernel's interface types. The Match group follows Throne's six
  in order, driven by one shared `routeMatchConditionKeys` list that also drives
  the Advanced exclusion.
- **Native route build**: a sniff rule carrying the override becomes the bare
  `sniff-override-destination` action, dropping the options that action does not
  accept. The legacy row path already did this; the document path now does too.
- **Rule-set picker**: live search, a selected count in the group header, and
  rows for selected tags the catalog does not know — filtered by the same query.
- **Spacing**: `generateSection` returns a typed `AppSection`; `BoxPage` subtracts
  the caption's top gap once when its body opens on one, so every page's first
  caption lands where the backup screen's already did. The page gutter comes from
  `ListInsets.page()`, matching FlClash and prism_ui (16 compact, 20 wider).
- **Preset entry**: the asset is rewritten once into the native kernel rule
  format; `RouteRepo.presets()` lists it, the host answers `route.presets`, and
  `saveRouteProfile` accepts `rules` and derives one remote provider per
  referenced tag through the same catalog the default table uses, so the mirror
  setting still applies. The Routing screen gains "New from preset".

## Non-Goals

- No Xray surface, no traffic graph, no compatibility migration: a version-1 route
  document and a custom full-config profile are refused by name.
- Bottom scroll clearance stays as it is; FlClash itself varies it per page.
- No new theme keys: appearance keeps the Prism theme authority.

## Verification

- `go test ./mobile/` green, including an always-running preset-seeding case and
  the kernel-validated fixture gate.
- `flutter analyze --fatal-infos` clean; the Flutter suite green, with new tests
  for the first-caption height, the rule form's Match group, the compound steps
  and the Clash emission.
- `:app:compileOssReleaseKotlin` clean.
