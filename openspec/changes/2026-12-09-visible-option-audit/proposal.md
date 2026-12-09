# Remove the last visible option with nothing behind it

## Why

An audit of every visible settings control — 99 instances across seven pages —
asked one question of each: does anything read this key and change behaviour?

The join had to go through the schema's `bridgeKey` -> `rowKeys` map, because the
UI speaks camelCase bridge keys while the registry and the Go builder speak
snake_case row keys. Comparing a UI key directly against a row key reports almost
everything as dead: the first attempt flagged 85 of 99, including settings whose
consumers were written in this very session.

Through the authoritative mapping, four candidates remained, and three were false
positives the join could not see (a Kotlin entry form its regex missed):
`networkChangeResetConnections` is read in `SagerNet.kt:194`,
`showGroupInNotification` in `ServiceNotification.kt:73`, and
`startWithoutRuleSets` in `DeferredRuleSets.kt:37` and Go `config_inputs.go:344`.

One was real: **`alwaysShowAddress`**. `SettingsSchema.kt:228` records its removal
— "nothing in this fork renders a node address from it (the status card always
shows the egress IP), so the General toggle promised a change that could never
happen". The bridge entry and the General page row were deleted then; the
**Appearance page copy survived**, a visible switch wired to no key at all.

## What Changes

- The Appearance page's `Profiles` section is removed. It held only this switch.
- Its translation and three stale test-fixture keys go with it.

## Also checked, nothing found

- No no-op handlers (`onTap: () {}`, `onPressed: () {}`, `onChanged: (_) {}`).
- No TODO / FIXME / "not implemented" / "coming soon" markers in the UI.
- No handler whose whole body is a banner — the pattern the notification's reset
  button used to have.
- The capability gate is intact: `tools_page.dart` watches `capabilitiesProvider`,
  so a screen whose backend is absent is not drawn.

## Verification

- `flutter analyze --fatal-infos` clean; **1707 tests pass**.
- A complete scoped sweep finds the key and its label nowhere in code; the two
  remaining mentions are the comments that record the removal.
