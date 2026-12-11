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
| Last synced from | `753da5f87ec0982ccef9dc7ee2be3edd0db462a9` (4 commits past `ace24eed`, 2026-12-09) |
| Files taken | 149 (`lib/**/*.dart`) |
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

One deliberate local extension now lives in `navigation_dock.dart`:
`NavigationDockDestination.glyph` is optional and `FloatingNavigationBar` has a
`labelOnly` mode (a 15sp label token, no glyph column). The proxy display
settings mount that bar directly for their option rows, so the lens, springs,
drag/fling, haptics, RTL and selected-label tint stay the dock's rather than a
second imitation. The bottom dock still passes glyphs and is unchanged; a
future upstream sync must preserve this hunk.

A second local extension lives in `list_item.dart`: the plain `ListItem`
constructor accepts the same `statesController` the `.open` constructor already
took, and the default-action row forwards it to its press surface. The toolbox
reset (`ToolEntry.action`) is an action row whose leading icon listens for
press/focus exactly like the open rows beside it; without the publication it
would sit in their group with no press feedback. A future upstream sync must
preserve this hunk.

## Why vendored

The kit was vendored rather than consumed from pub.dev because the app adds product
features inside the same layer and needs to change kit internals:

- The app-authored modules that live alongside the kit: the JSON-schema editor
  (`json/`, `json/engine/`), QR rendering (`qr_code.dart`, `qr_matrix.dart`), the
  page scaffold (`scaffold/`), the glyph set (`icons/app_glyphs.dart`), the fonts
  barrel, and the module barrel `ui.dart`.
- Shader assets move from `packages/prism_ui/shaders/...` to `shaders/...` because
  the kit is compiled into the app rather than resolved from a package namespace.

## Ownership

The vendored layer is **owned by this project**. There is no drift gate and no
requirement to keep any file byte-identical to upstream. Files may be rewritten,
merged, split or deleted as the app requires. Upstream remains a reference for
fixes worth taking, not an authority over the tree's shape.

## Sync aid (not a gate)

`tools/diagnostics/prism_diff.py` records the tree and answers "what changed
since the last sync", so the next upstream pass is reviewable instead of
guesswork. It never blocks anything:

```sh
python tools/diagnostics/prism_diff.py --record   # after a sync: rewrite the baseline
python tools/diagnostics/prism_diff.py            # added / removed / changed vs the baseline
python tools/diagnostics/prism_diff.py --json     # the same report as JSON
python tools/diagnostics/prism_diff.py --strict   # one-off check, exits 1 on any difference
```

`tools/prism_baseline.json` is the committed inventory (path → sha256 plus the
upstream commit read from this document). CI does not run the script: by the
ownership rule above, drift is expected and legitimate.

## License obligations

`lib/ui` and `lib/ui/hct`, `lib/ui/shapes`, `lib/ui/sliver_list` derive from GPL-3.0
and MIT/Apache-2.0 sources. Do not remove:

- the repository `NOTICE` file;
- the `LicenseRegistry` entries registered in `flutter/lib/main.dart`;
- the per-file copyright headers carried over by the vendored files.
