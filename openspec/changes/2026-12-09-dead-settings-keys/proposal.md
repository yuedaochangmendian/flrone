# Remove the eleven settings keys nothing reads, and re-align the test-URL baseline

## Why

A four-way audit (Kotlin reads outside the plumbing layer, Go struct fields and
accessors, Dart literal reads, and the DataStore derived getters) found eleven keys
that are stored, exposed to the bridge and listed in the backup key sets, but read
by nothing that changes behaviour. Two of them even had visible toggles.

The audit also caught four false positives worth recording, because each is a way
this question gets answered wrongly:

- `compoundTest*` are read in Dart, which a Kotlin+Go join misses entirely.
- `deviceName` is read by `DataStore.effectiveDeviceName()`, inside the very file a
  plumbing exclusion drops.
- `proxyApps`, `bypassMode`, `individual`, `httpProxyBypass`, `utlsFingerprint` are
  camelCase keys in a snake_case registry, so a snake-only key-to-field map loses
  them; all five are consumed in Go.
- `includePackage` / `excludePackage` / `httpProxyBypassDomain` look write-never in
  Kotlin because Go produces them into `tunSpecJson`.

Separately, the JVM suite exposed three pins that the Throne defaults commit
(a49a702c, 2026-12-08) left a month stale: the probe's fallback URL, the URL-test
timeout and the simple-download URL.

## What Changes

Removed, with no consumer and no behaviour to preserve:

- `groupLayoutMode`, `compactProfileRows`, `compactGroupCards` — the working
  compact-card control is `proxyCardSize`; these three were upstream key-list
  leftovers that only ever appeared in key sets.
- `wifiPermissionAsked`, `previewHintDismissedVersion` — one-shot UI state nothing
  reads.
- `logExportRedact` — export redaction is unconditionally on in all three export
  paths. Keeping a switch that could turn it off would let a user export secrets;
  the key is gone and redaction stays always-on.
- `subClear`, `subShowChangePopup` — visible toggles with no implementation behind
  them; the rows, the keys and their translations are removed.
- `routeAutoUpdateLast` — bookkeeping the interval scheduler never consults.
- `serviceCheckDisabled`, `backupParts` — the two previously deferred keys; the
  reasons not to implement them stand (ConnectivityStore owns selection; the
  upstream part ids are unknown).

Re-aligned to the shipped defaults, which two independent sources agree on:

- `DEFAULT_TEST_URL` (the probe's fallback) https -> http, matching both
  `SettingsRegistry.TEST_URL` and Go's `test_url` default. An empty setting used to
  probe a different URL than the settings screen named.
- The baseline test's URL-test timeout 3000 -> 5000 and simple-download URL
  https/1mb -> http/5mb, with a comment naming the registry as the authority.

## Verification

- `settings_key_lists_contract.py`: 47 Android-only, 18 device-local (+4 Dart-only)
  — the three-way agreement still holds after the removals.
- `action_contract.py` 38/38/38; `settings_defaults_contract.py` OK.
- `:app:compileOssReleaseKotlin` clean; **897 JVM tests pass** (was 2 failing).
- `flutter analyze --fatal-infos` clean; **1702 Flutter tests pass**.
- Go mobile suite green with the release build tags.
- A scoped residual sweep of all four source roots reports complete with zero hits.
