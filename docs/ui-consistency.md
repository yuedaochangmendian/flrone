# UI consistency contract

This is the app-side contract for finishing the Prism UI migration. It preserves
Throne's routes, settings, state and platform contracts. A visual cleanup must
not create a second theme or a second settings/data path.

## References

- [Prism UI v0.1.2, commit `5d8ed7ab`](https://github.com/chen08209/prism_ui/tree/5d8ed7ab674ed2011adf94a7e41aff6d705e9cb6): source of the vendored primitives and their measurements.
- [FlClash surface specification](https://github.com/chen08209/FlClash/blob/7fd417fb9a9a277c6a9339a8ac87f907df7c25f7/.agents/surfaces.md): the surface document referenced by Prism's source comments.
- [FlClash UI implementation conventions](https://github.com/chen08209/FlClash/blob/7fd417fb9a9a277c6a9339a8ac87f907df7c25f7/.agents/skills/ui-work/SKILL.md): shape, component and testing conventions.

These are reference specifications, not instructions to replace Throne's feature
set or copy FlClash's providers and data layer. The application-owned components
in `lib/widgets.dart` and `lib/components/` are the compatibility layer. Prefer
using or extending those over editing the vendored `lib/ui/` implementation.

## Surfaces and state

Use `SurfaceLevel` and `SurfaceScope`, not a page-specific fill palette:

| Level | Light role | Dark role | Content |
| --- | --- | --- | --- |
| `page` | `surfaceContainer` | `surface` | Page bodies and ordinary sheets |
| `card` | `surfaceBright` | `surfaceContainer` | Cards, grouped rows, light floating surfaces |
| `block` | `surfaceContainer` | `surfaceContainerHigh` | Tiles, wells and unselected segments in a card |
| `inset` | `surfaceContainerHighest` | `surfaceContainerHighest` | Small glyph wells, badges and tracks |

A shared surface reads `context.raisedSurfaceLevel` and gives that level to its
children with `SurfaceScope`. Do not select a different color based on whether
the same widget happens to be in a page or a sheet. Dark sheets retain the
existing elevated color scheme; floating surfaces use `SurfaceLevel.floatingOf`.

Use lightness steps for structure. Ordinary scrolling-list cards have no shadow.
Only floating surfaces and the dashboard's elevated cards may carry the existing
measured shadows. Do not introduce structural outlines or tonal-container fills
as substitutes for surface levels.

- Selection keeps the surface fill and adds a primary `SelectionCheck` or
  `SelectionBadge`. Only a chosen segment in a segmented group uses a solid
  primary fill with `onPrimary`.
- Status belongs on text, a glyph or a small chip, not a whole card. Error rows
  use `errorContainer` and `onErrorContainer`; destructive alerts use
  `colorScheme.destructive`.
- Titles and values use `onSurface`; secondary text uses `onSurfaceVariant`.
  `outline` and primary-tinted body text are not text-role substitutes.
- A single-accent chart or gauge uses primary with the second strength at 45%
  over the card, not an unrelated tertiary color. **Two overlapping series that
  a reader must tell apart (download / upload curves) are the exception:** use
  `speedSeriesColors` — primary and a distinct hue — for both the lines and
  their legend. Preserve semantic route/action colors.

## Shape and spacing

Radii come from `AppCorner` / `AppShape`, never a new call-site radius:

| Content | Token |
| --- | --- |
| Small controls | `sm` (8) |
| Interactive chrome | `md` (16) |
| Medium cards | `lg` (20) |
| Full-width panels and record cards | `xl` (24) |
| Large sheets | `xxl` (28) |
| Alerts | `alert` (34) |
| Pills | `full` |

`AppCorner.fit(shortestSide)` handles size-dependent shapes. Derive a nested
radius from the parent's inset when the parent has a fixed token. An alert is
not a sizing reference for a normal card.

Use `boxPagePadding` for ordinary page bodies: 16 dp horizontal gutters,
`contentTopPadding`, and 24 dp plus `bottomInset` at the foot. `BoxPage` lays
its sections in Prism's `SectionsView`, which lands a page's first card at one
height under the bar whether or not the page opens on a caption; a sheet that
cannot be one (its first child is not a section) asks for
`sectionsTopPaddingOf(context)`, and a block a page draws under an
`InfoHeader` uses `context.listInsets.page(top: infoSectionContentGap)`.
Preserve intentional maximum content widths and grid-column calculations;
unify the gutters rather than forcing every information-dense page into one
column.

Use `AppTextStyle` and the semantic `listTitleStyle`, `listSubtitleStyle`,
`listCaptionStyle`, `cardHeaderStyle` and `listValueStyle`. Tabular figures are
appropriate for changing numeric values. JetBrains Mono remains appropriate for
code, JSON and terminal content. Do not add hard-coded UI font sizes.

Keyboard and remote focus retain Prism's 2 dp primary ring and its stand-off.
Icon-only buttons need tooltips. Text scaling from 0.8 through 1.4, light/dark,
pure black and Liquid Glass remain supported. The 1.4 cap is a product decision
(2026-12-01): WCAG 200% text scaling is not a target until the responsive
layout matrix passes at that size, and the settings slider keeps the same bound.

## Components and routes

- Ordinary pages use `BoxPage`; bespoke grids and slivers may retain their
  `Scaffold` but use `boxPagePadding` and the same section primitives.
- Content panels use `BoxPanel`. Grouped rows use `generateSection`,
  `generateGroup` and `ListItem`. There is no `BoxListItem` component.
- Alerts use `showAppDialog` (the typed wrapper over `showFloatingDialog`) and
  Prism `AlertDialog`. Use its normal text/field/action layout instead of
  hand-padding a dialog hosted by a Material route.
- Single-choice lists use `showOptionSheet`; preserve the option identifiers,
  typed result, current selection, cancellation and dismissal behavior.
- Use `openPage` for secondary pages and `openForm` for forms. Keep
  `BoxEditGuard`, dirty/busy state and the originating navigator intact.
- Grouped fields use `FormRowTextField`. Standalone fields use the themed
  `AppShape.input`; search and alert fields use their Prism filled treatment.
  Preserve keyboard type, suggestions, obscured text and formatters.
- Primary actions use the appropriate Prism `TonalButton` or `FilledButton`;
  alert actions use `TextButton`; overflow actions use `BoxMenu`.
- Use `ActivityIndicator`, not Material's progress indicator. Prefer
  `EmptyState` / `ErrorState`; retain `NullStatusSwitcher` where its sliver
  sizing is required and document why.

## Deliberate exceptions

Speed gauges, charts, theme previews, dashboard drag previews, proxy stack
previews, code/terminal rendering and app-icon artwork may need custom painting.
That does not permit a separate visual vocabulary for their surrounding panels.
Preserve these implementations unless a concrete overflow, contrast or token
violation is being fixed. Keep `route_texts.dart`'s semantic action palette,
but name it rather than treating it as a generic surface color.

Do not change bridge methods, settings keys, state semantics, provider/data
code, localization keys or public form/page signatures as part of this work.
If a shared primitive lacks a necessary capability, report it to the
coordinator instead of creating a page-local alternative.

### Dependency exceptions (strict Prism alignment, 2026-12-04)

Aligned against FlClash upstream v0.9.5, whose `pubspec.yaml` carries only
`dynamic_color` and `flutter_svg` beside the SDK. Flrone keeps two extra UI
packages; each is registered here rather than silently dropped. The Material
compatibility package `material_ui` was removed in Batch E; the only direct
Material import left in the repository is the frozen parity oracle described
below.

- **`material_color_utilities` — direct dependency removed.** The HCT colour
  math now comes from the vendored Prism layer (`package:flrone/ui/hct/hct.dart`,
  the same source `ui/color.dart`, `navigation_dock.dart` and `tool_icon.dart`
  already use). `components/palette.dart` and `components/speed_gauge.dart` were
  the last two direct consumers and now import the vendored `Hct`. The package
  still appears in `pubspec.lock` as a **transitive** dependency of another
  retained package. No product colour behaviour changed — the vendored
  `Hct.from`/`Hct.fromInt`/`toInt` match the package API exactly.
- **`material_ui` — removed.** Batch A dropped its barrel re-export from
  `widgets.dart`; Batch E removed the last internal imports from the dialog
  field host and page scaffold (both now use Prism surfaces), deleted the
  direct dependency, and confirmed `flutter/lib` has no `material_ui` import.
- **`material_new_shapes` — removed from the app (2026-12-20).** The six
  consumer components and `test/status_panel_start_test.dart` import
  `package:flrone/ui/shapes/shapes.dart`, the vendored copy (MIT,
  `shapes.dart` + parts), which exposes every symbol they use: `MaterialShapes`
  (`circle`, `cookie6Sided`, `cookie9Sided`, `cookie12Sided`, `clover4Leaf`),
  `Morph`, `RoundedPolygon`, `CornerRounding`, `Cubic`, and the
  `MorphToPathExtension`/`RoundedPolygonToPathExtension` path helpers. The
  package remains a **dev** dependency for one file: the frozen parity oracle
  below calls `toPath(progress, rotationPivotX:, rotationPivotY:)`, an argument
  list the vendored copy never had, and that file is kept as FlClash v0.9.2
  wrote it.
- **`super_sliver_list` — removed (2026-12-20).** The virtualised list engine
  is the vendored `ui/prism_list.dart` + `ui/sliver_list/*`, and the logs page
  (`pages/logs_page.dart`), which renders unbounded log output, builds its rows
  with Prism's `PrismListView` over that engine — the same laziness `SuperListView`
  gave it.
- **Frozen parity oracle — test-only Material exception.**
  `test/support/flclash_status_reference.dart` is the frozen FlClash v0.9.2
  presentation oracle used by `status_panel_parity_test.dart`. It keeps a
  show-limited `package:flutter/material.dart` import (and a Material host for
  the oracle's own A/B scene) so pixel parity stays comparable. This is the
  only direct Material import in the repository; no application code under
  `flutter/lib` imports `material.dart`, `cupertino.dart`, or `material_ui`.

## Verification

Run `flutter analyze --fatal-infos` and all Flutter tests with coverage. Use
`test/support/test_app.dart`, `host_scaffold.dart` and `errors.dart` for focused
widget tests. Extend the existing `RepaintBoundary` screenshot coverage for
360, 600, 840 and 1280 dp, light/dark and text scales 1.0/1.4. Do not introduce
cross-platform pixel goldens; font rasterization differs between Windows and
Linux. Screenshots remain under the ignored `flutter/build/screenshots/`.

Inspect the rendered results for missing surface scopes, surviving tonal
container fills, text overflow, contrast, keyboard focus, selection marks and
navigation occlusion. Passing widget tests is not a substitute for that review.

## Audit outcome (2026-12-01)

Four batches landed; each was gated by `flutter analyze --fatal-infos`, the
full Flutter suite (1491 tests) and `tools/diagnostics/import_cycle_audit.py`.

- **Dialogs and focus.** App-level subscription/VPN dialogs push on the root
  navigator; Prism remote focus is on at 600 dp and wider (tablet/TV).
  Controller errors use the error-level banner; dashboard save failures and
  discarded route edits are surfaced; a timed-out bulk update no longer counts
  unfinished profiles.
- **Accessibility.** Banners and inline form errors are live regions (the VPN
  countdown only announces expiry). Small icon buttons keep their 28–32 dp
  visual but regain the 48 dp tap target, and `PanelTitle` measures as a
  minimum height so the target is not clipped. Traffic charts carry an image
  label; speed-test dialogs fit a narrow phone; the text-scale cap stays 1.4 by
  product decision.
- **Bar items.** A route observer repaints lifted bar items when any navigator
  route changes, so a page's top-right actions return after a dialog closes.
- **Colour and tokens.** `onPrimary` is chosen by contrast and the accent tone
  is nudged until every shipped accent reaches 4.5:1 (pinned by
  `test/theme_contrast_test.dart`). Ad-hoc corners 14/20/22 use the AppShape
  scale; the preset/profile mono lines use one 13 sp size; two animations that
  bypassed reduce-motion now go through `motionDuration`.
- **Rebuild scope.** Proxies, proxy cards, General/Core/Presets/Subscriptions/
  DNS, Backup, Appearance and the reorder page subscribe only to the fields
  they draw. `configurations.dart` and `configuration_details.dart` still
  watch the state aspect on purpose (their forms mix catalogs, selection,
  capabilities and subscription states).

Still open, in audit order: landscape/foldable layout review needs a device
pass; backup/restore still has no cancel path (the platform calls are not
cancellable, so a UI-only cancel would lie). Notification landing is fixed for
core notices without a URL. Copy/terminology review was not extended beyond the
strings these fixes touched.

## Prism sync (2026-12-20)

The vendored kit was replaced by prism_ui `821e7a1eda` with no local patch kept
(`docs/prism-upstream.md` has the table of patches and where each went). Three
of the 2026-12-01 outcomes above were local patches on Prism and ended with it;
they are Prism's behaviour now, as FlClash v0.9.7-pre.2 ships it:

- **Banners.** A notice banner is no longer a live region, and while it shows
  it takes the presses beneath it (a reader can swipe it away). The page's own
  error block (`BoxPage.error`) is still a live region: it is FlClash's
  `ErrorBanner`, the app's to keep.
- **Toggle rows.** A row's switch is a semantics node of its own and is not
  merged with the row's title.
- **Accent ink.** `onPrimary` follows upstream's tone threshold; the
  contrast-measured ink and `test/theme_contrast_test.dart` are gone (28 of the
  72 accent/mode/style combinations measure under 4.5:1).

Two more conventions changed with it: the first two bar buttons share one
capsule group (a form's confirmation among them, no longer a standalone
button), and an input row shows its title alone — the app's `InputListItem`
(`components/settings_controls.dart`) passes the stored value back as the
row's trailing text, which is how a form here reads "title … value".
