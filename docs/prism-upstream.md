# Prism UI: provenance

`flutter/lib/ui` is a fork of [`chen08209/prism_ui`](https://github.com/chen08209/prism_ui),
a Flutter UI kit, vendored into this repository. This document records where the copy
came from and what the license obligations are. It is a provenance record, not a
drift policy: the UI layer is owned by this project and evolves freely.

## Provenance

| Field | Value |
| --- | --- |
| Repo | `https://github.com/chen08209/prism_ui.git` |
| Originally vendored from | `260f53f1e0497680a53b339c3e8f6648bbb0b1d4` (2026-11-15) |
| Last synced from | `821e7a1edae81653379a2bf4d8b9660328db748b` (25 commits past `753da5f8`, 2026-12-20; the commit FlClash v0.9.7-pre.2 pins) |
| Files taken | 156 (`lib/**/*.dart`), plus the 17 app-level `lib/ui/` files FlClash v0.9.7-pre.2 lays over them |
| License | GPL-3.0 (third-party portions per `NOTICE`) |

The 2026-11-20 sync took the four commits that were still missing from the
`260f53f1e` baseline: `typography.dart` (span emphasis), `list_row.dart` (a long
trailing value keeps its title), `popup.dart` (menu label width), and
`collapsible_section.dart` (header caption/leading gap). The other upstream
changes in that range were either already present at the baseline or not
applicable to Flutter 3.47 (`ScrollCacheExtent` still needs the explicit
`rendering.dart` import here). Local patches in `dialog.dart`, `list.dart`,
`paged_sheet.dart`, `prism_list.dart`, `route_motion_hold.dart` and
`banner.dart` were preserved, and the per-file hashes in
`flutter/flclash-manifest.json` were updated for the files the manifest tracks.

The 2026-11-26 sync took the 44 commits past v0.1.3. The themes worth naming:
the iOS 27 inset grouped list (`list.dart`, `list_selected.dart`, `list_row.dart`,
`list_text.dart`, `metrics.dart`), the shared connected-button and proportion
bar modules FlClash's dashboard draws with, the deferred-push/page-transition
rework (route snapshots, covered-route clipping, card-route pre-snapshot), the
navigation dock's iOS 27 spacing and hit testing, the liquid glass shader and
capture, and the popup detail column. Two local patches were dropped because
upstream took the same fix (`segmented_control.dart`'s reduced-motion
durations); the rest were kept — `card.dart` and `list_selected.dart` carry the
`pressTint`/`statesController`/stateless conversions the toolbar listens to,
`bar_item_presence.dart` keeps the paint-time `shouldPaint` gate and
`LiftedBarItemScope`, and the shader path, `prism_ui.dart` export list and the
`rendering.dart` imports are as before. Five files that were missing here are
now vendored (`table_layout.dart`, `connected_button.dart`, `list_text.dart`,
`proportion_bar.dart`, `route_scope.dart`), so the barrel is the upstream one.

The 2026-11-28 sync took the three commits past `cae9a435`.
`collapsible_section.dart` now skips the spring entirely when animations are
disabled (`UnfoldMotion.run(animate: false)` writes the value and returns, so a
fresh controller's initial `dismissed` status no longer needs to be simulated)
and routes every controller drop through one `_dropGroup` helper — which also
fixes removing a group while it unfolds, where the old `didUpdateWidget` could
dispose a controller that then reported through `_settle`.
`route_motion_hold.dart` keys held updates (`updateWhenRouteSettled(...,
key: ...)`): each key replays its latest callback once the route settles instead
of a page losing every earlier refresh except the last. Both files had local
patches before this sync; the vendored copies keep them and only the two hunks
above changed, with `flutter/flclash-manifest.json`'s hashes updated.

The 2026-12-10 sync took the four commits past `ace24eed` that FlClash v0.9.6
carries: `be66b1e0` (scaffold/glass/text layout and paint work, including the
new `liquid_glass_capture` pipeline and `foot_bar`), `59f3e9e3` (the scheme's
solid status fills: `StatusFills`, `successFill`/`warningFill`/`errorFill`),
`1b1eed91` (page transitions, drag-back and sheets cost less under a moving
cover; routes now implement `buildCardPage`, and `sheetCoverMovesOfRoute` +
`snapshotsUnderSheet` keep a page under a dragged sheet from snapshotting), and
`753da5f8` (iOS segmented control with a press-drag spring thumb; the sized
variant moved to `SizedSegmentedControl`, with `segmented_control_boxes.dart`).
Local patches preserved: the paged sheet's pop path (`(_) => _handlePop()`),
`open_container`'s mounted guard after a pushed page returns,
`sheet_navigator`'s null-safe ancestor walk, the accent-contrast ink in
`color.dart`, the shader asset path in `liquid_glass.dart`, and the unused
`rootNavigatorKey` staying removed. Two app-side adaptations: `PressRegion`
keeps `onPressedChanged` as a local extension for the start button's morph
painter, and the start button wraps `LiquidGlass` in a `ClipPath` because the
new capture pipeline no longer takes a custom `clipper` (the silhouette is the
same; the pane's own bend cannot follow a custom path). Per-file hashes in
`flutter/flclash-manifest.json` were updated for the changed files.

The 2026-12-11 pass took one of the three commits published after `753da5f8`:
`d0cc183fe8` (a secret field and a URL dialog turn off autocorrect, suggestions
and IME personalized learning; `SearchField` exposes both as opt-in). The two
remaining commits — `2e7620e400` (segmented-control thumb becomes a glass lens,
`lens_content.dart` extracted) and `8a0ed1546a` (one liquid-glass pane builder,
cached uniforms, shader uniform order) — are **deferred**, not dropped: they
rewrite `liquid_glass.dart`, `navigation_dock.dart`, `segmented_control.dart`,
`sized_segmented_control.dart`, `switch.dart`, `popup.dart` and `dialog.dart`,
i.e. four files this tree patches locally (`navigation_dock.dart`'s `labelOnly`
extension alone is 49 non-import lines). Taking them needs those patches
re-applied onto the rewritten files plus a visual pass over the start button,
the palette switcher and the appearance page's segmented controls.

Until the 2026-12-20 sync two local extensions lived in the tree:
`navigation_dock.dart`'s `labelOnly` mode (a 15sp label token, no glyph column,
which the proxy display settings mounted for their option rows) and
`list_item.dart`'s `statesController` on the plain `ListItem` (the toolbox
reset's press feedback). Both went with that sync; the next section says what
replaced them.

## 2026-12-20: the tree replaced wholesale

The sync took `821e7a1eda`, the whole 25 commits past `753da5f8`, and kept no
local patch. Every kit file under `flutter/lib/ui` is now the upstream file's
bytes with two mechanical rewrites: `package:prism_ui/` imports become
`package:flrone/ui/`, and the shader asset path `packages/prism_ui/shaders/`
becomes `shaders/`. The 17 app-level files FlClash lays over the kit
(`scaffold/`'s four, `list_item.dart`, `icons/app_glyphs.dart`,
`icons/glyph_tones.dart`, `fonts.dart`, `qr_code.dart`, `qr_matrix.dart`,
`percent_ring.dart`, `null_status_illustration.dart`, `setting_text_card.dart`,
`delay_color.dart`, `emoji.dart`, `profile_id.dart` and the `ui.dart` barrel)
are FlClash v0.9.7-pre.2's, with four differences this tree needs: `fonts.dart`
stays without Twemoji, `icons/icons.dart` is the flattened barrel,
`icons/app_glyphs.dart` carries one glyph of this app's (`cloudSync`), and
`ui.dart` adds the `package:flutter/widgets.dart` export upstream's own barrel
no longer carries. `json/` (the schema editor) is this app's own and did not
move. `shaders/liquid_glass.frag` is upstream's; `ink_sparkle.frag` was already
identical.

Upstream deleted `generated/` (Freezed is gone from `models.dart`), so
`generated_models_check.py` and its CI step went with it;
`keyed_animated_list.dart` and `sized_segmented_control.dart` are gone too.
`material_new_shapes` and `super_sliver_list` are no longer dependencies: the
shapes come from the kit's vendored `shapes/`, the logs page's list is
`PrismListView`. (`material_new_shapes` stays a dev dependency for the frozen
FlClash v0.9.2 parity oracle under `test/support`, which renders against the
package that revision was written on.)

The local patches this tree carried, and what each became:

| Patch | With upstream | Where it lives now |
| --- | --- | --- |
| Bar buttons stood alone, the confirmation out of the capsule group and the presence overlay | The first two bar buttons share a `TonalButtonGroup`, each under `BarItemPresence`; the confirmation is the last of them and never folds | — (upstream's layout) |
| A notice banner let presses through and was a live region | A visible banner takes the presses beneath it; it is not announced | — |
| Toggle and checkbox rows merged with their control (`MergeSemantics`) | The switch is a semantics node of its own, named by nothing | — |
| Accent ink chosen by measured contrast (≥ 4.5:1 on `primary`) | Ink follows upstream's tone threshold; 28 of the 72 accent/mode/style combinations measure under 4.5:1 | — |
| Point menus end-aligned on a bar anchor; an unresolved anchor opened at the end | The point placement clamps to the screen margin | — |
| An input row showed its stored value as trailing text | `ListItem.input` shows the title alone | `InputListItem` (`components/settings_controls.dart`) passes the value back as `trailing` |
| The proxy display settings mounted a `labelOnly` navigation bar | — | `ListItem.options` rows (`components/proxies_setting.dart`) |
| `PressRegion.onPressedChanged`, `statesController`/`pressTint` on cards and rows | — | `tool_icon.dart` keeps one `WidgetStatesController`; `start_toggle.dart` tracks its own press |
| `sectionsTopPadding`, `listCaptionPaddingOf` | Removed | `sectionsTopPaddingOf` (`box_scaffold.dart`) for sheets that cannot be a `SectionsView`; `context.listInsets.page(top: infoSectionContentGap)` for a block under an `InfoHeader` |
| `PrismApp` derived the `ViewScope` and took a `bannerKey` | Neither | `app_view_scope.dart` through `PrismApp.builder`; the banner host is reached by `_BannerBridge` under it |
| `ThemeData.elevatedColorScheme` | Removed (the elevated scheme is derived) | — |
| The page error as a caption line | — | FlClash's `ErrorBanner` in `BoxPage`, on `SectionsView.banner` |
| The paged sheet's pop path, `open_container`'s mounted guard, `sheet_navigator`'s null-safe walk, the shader asset path | Upstream's own | — (the shader path is the mechanical rewrite above) |

The rule going forward: a kit file stays upstream's bytes. What the app needs
beyond Prism's public API is written outside `lib/ui`, in the app's own files.

The tests that pinned the dropped patches went with them
(`theme_contrast_test.dart`, `keyed_animated_list_test.dart`,
`widgets/navigation_dock_label_only_test.dart`, and the banner and toggle-row
cases of `accessibility_semantics_test.dart`); `app_bar_confirmation_test.dart`
and the popup anchor cases were rewritten on upstream's behaviour.

## 2026-12-21: the bar-item paint gate restored

The table above records the presence overlay's paint gate as taken over by
upstream. It was not: upstream gates a lifted bar item with `IgnorePointer`
alone, which stops taps but still paints. That left the bug the gate was
written for — a page's bar buttons painted over whatever page came next, "the
three icons on every tools page" — and it came back with this sync.

So three kit files carry a local patch again, restored from `c4c591b7` and
`cb127895` against `821e7a1eda`:

- `bar_item_presence.dart` — `_mayPaint` (the source tab's ticker off, or any
  carrying route not current, means paint nothing), read live at paint time
  through `_LiftedItem.shouldPaint`; `_RenderLiftedItem.paint` no longer falls
  back to the last placement when the source box cannot be located;
  `BarPresenceRouteObserver` and the route epoch that repaints a gate a dialog
  changed without moving the route; and `LiftedBarItemScope`.
- `app.dart` — `PrismApp` installs the observer on its navigator.
- `popup.dart` — a popup anchored inside a lifted item resolves no rect, as
  the lifted copy is laid out at the overlay's origin and painted at the slot;
  the anchor tracker falls back to the end of the bar (and retries after the
  frame) instead of pinning the popup to the top-left origin.

`bar_presence_route_test.dart` pins both halves again, and `popup_test.dart`
pins the end-of-bar fallback a lifted anchor takes.
`tools/diagnostics/prism_diff.py --record` was re-run, so the baseline knows.

## Why vendored

The kit is vendored the way FlClash vendors it, as source inside the app rather
than a pub.dev package, so the app-level files FlClash lays over the kit sit in
the same tree:

- FlClash's own modules alongside the kit: the page scaffold (`scaffold/`),
  `list_item.dart`, the glyph set (`icons/app_glyphs.dart`), the fonts barrel,
  QR rendering (`qr_code.dart`) and the module barrel `ui.dart`.
- This app's module beside them: the JSON-schema editor (`json/`,
  `json/engine/`).
- Shader assets move from `packages/prism_ui/shaders/...` to `shaders/...` because
  the kit is compiled into the app rather than resolved from a package namespace.

## Ownership

The vendored layer is **owned by this project**, and since 2026-12-20 it is kept
as upstream ships it: a kit file is not edited in place (the two mechanical
rewrites above are the only difference). A need Prism's public API does not
meet is met outside `lib/ui`. Upstream remains the source of every kit file;
the next sync replaces the tree again.

## Sync aid (CI-gated baseline)

`tools/diagnostics/prism_diff.py` records the tree and answers "what changed
since the last sync", so the next upstream pass is reviewable instead of
guesswork. CI runs `--strict` on code changes, so any unrecorded drift fails
the PR; a deliberate kit patch must re-record the baseline in the same change:

```sh
python tools/diagnostics/prism_diff.py --record   # after a sync or a recorded local patch: rewrite the baseline
python tools/diagnostics/prism_diff.py            # added / removed / changed vs the baseline
python tools/diagnostics/prism_diff.py --json     # the same report as JSON
python tools/diagnostics/prism_diff.py --strict   # CI gate: exits 1 on any difference
```

`tools/prism_baseline.json` is the committed inventory (path → sha256 plus the
upstream commit read from this document). A kit edit that is not accompanied by
a baseline re-record is drift, not an upstream sync; the recorded local
patches above are the only sanctioned exceptions.

## License obligations

`lib/ui` and `lib/ui/hct`, `lib/ui/shapes`, `lib/ui/sliver_list` derive from GPL-3.0
and MIT/Apache-2.0 sources. Do not remove:

- the repository `NOTICE` file;
- the `LicenseRegistry` entries registered in `flutter/lib/main.dart`;
- the per-file copyright headers carried over by the vendored files.
