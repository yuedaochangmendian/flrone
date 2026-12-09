# Give the Go settings mirror a reader, and say what it is

## Why

`settings_schema.go`'s `settingSpecs` had no consumer. A complete scan of the Go
tree found only its declaration: no settings action, no bridge-key handling, no
reader of `bridgeKey` / `rowKeys` / `autoRestartable` anywhere.

That is not a missing wire. The host resolves a bridge key to its rows before
anything crosses, and the builder reads the resolved rows through
`configSettingDefinitionsByKey`; Go has no settings action to serve. So the table
cannot be "used" in the runtime sense — it is a mirror of `SettingsSchema.kt`,
kept so the two languages cannot drift apart unnoticed.

An unread mirror is still a liability: it can rot silently, and the next audit
reports it as dead code. The resolution is to give it a reader and to say plainly
what it is.

## What Changes

- `settings_schema_mirror_test.go` consumes the table and pins the invariants that
  make it a faithful mirror: unique bridge keys, an apply level in 0..3, a
  non-empty row list, exactly one row for a direct codec, and a direct row's kind
  equal to its stored column's kind. Split and computed codecs are out of scope —
  `clashApiPort` legitimately crosses as an Int over the signed
  `core_box_clash_api` pair. Host-only rows with no Go definition are skipped; the
  registry contract covers those.
- The generated header states the table's role and names both gates. The note
  lives in the generator's template, so a regeneration keeps it.
- `docs/naming.md` records the same, with an explicit instruction not to add a Go
  consumer: there is no bridge-key path in Go to serve.

## Verification

- The new test passes, and it is not vacuous: perturbing `currentRouteId` from
  `kindLong` to `kindInt` in a scratch tree fails it with
  "row current_route_id is stored as kind 4 but the mirror says 1"; restoring the
  file passes again.
- `go vet` clean; the full mobile suite green with the release build tags.
- `gen_settings_schema.py --check` matches source (139 keys);
  `settings_defaults_contract.py` and `action_contract.py` OK.
