# Regenerate the settings schema, and repair the golden checker's stale contract

## Why

Two drifts surfaced while renaming the utls fingerprint row key, both pre-existing:

1. `tools/gen_settings_schema.py` no longer matched the committed
   `settings_schema.go`. Running it emitted eleven rows the file lacked —
   `compoundTest*`, `currentRouteId`, `routeAutoUpdate` and others added to
   `SettingsRegistry.kt` in earlier rounds without regenerating. Two of its
   emissions were also wrong:
   - `compoundTest*` carried `Apply.Reload`, so ticking a checkbox in the compound
     test screen would rebuild the running core for a preference the config never
     reads. The Kotlin declaration was the source, not the generator.
   - `currentRouteId` emitted `kindInt` against a `Long` column, which the defaults
     contract rejected. Go's `settingKind` had no 64-bit member, so the table could
     not state the truth.
2. `tools/diagnostics/config_golden.py --check` failed on every fixture. It required
   `global_route_rules.json`, a file no fixture carries since the routing document
   became a version-2 library named `route_object.json`; and it required a frozen
   `expected.json` in the main suite, which has had none since the Kotlin oracle was
   deleted with ConfigGenerator.

## What Changes

- `compoundTestUrl` / `Speed` / `Services` / `RemoveUnavailable` / `ServiceIds` drop
  `Apply.Reload`. They are UI choices the orchestrator reads when a test starts.
- `settingKind` gains `kindLong`, in the generator's template so a regeneration keeps
  it. A direct-codec row now reports its **column's** width, resolved from the
  registry, rather than the bridge helper's: `currentRouteId` crosses as an Int and
  is stored as a Long, and the table now says Long.
- `settings_defaults_contract.py` maps the new kind.
- `settings_schema.go` regenerated: 139 keys, 126 direct rows (was 116).
- `config_golden.py` reads `route_object.json` and validates the version-2 library
  (non-empty `profiles`, unique non-negative ids, an object `route` each). The main
  suite no longer demands an expectation: its gate is kernel acceptance in
  `config_build_golden_test.go`. The test suite keeps its frozen byte comparison.

## Correction to an earlier claim

The previous round's report said the rename was proven by a byte-for-byte golden
comparison. That is true only for the **test** suite's ten cases. The main suite
stopped comparing bytes when the Kotlin oracle was deleted; it validates that the
pinned kernel accepts the built config. The rename is still covered — by kernel
acceptance across every main fixture and by the test suite's byte comparison — but
the earlier wording overstated what the main gate does.

## Verification

- `gen_settings_schema.py --check`: matches source, 139 keys.
- `settings_defaults_contract.py` OK (126 direct rows / 88 matched, was 116 / 83).
- `settings_key_lists_contract.py` 47 / 18; `action_contract.py` 38/38/38.
- `config_golden.py --check` and `--suite test --check`: both pass.
- Go mobile suite green; `:app:compileOssReleaseKotlin` and the 897-test JVM suite
  green; `flutter analyze --fatal-infos` clean and 1702 Flutter tests pass.
