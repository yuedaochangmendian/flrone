# Promote Notification and Proxied apps to the settings list

## Why

Both configured something other than the page that held them:

- The notification rows sat under **Appearance**, because upstream groups them
  there (`settings_appearance.xml`). What they set is the service notification —
  permission, group name, direct speed, action buttons — not how the app looks.
- The per-app list sat under **TUN**, in upstream's `apps` category. Which apps
  use the tunnel is not a tunnel parameter.

Each was two taps down inside a page whose own subject was unrelated.

## What Changes

- A `NotificationPage` carries the four rows; the Appearance page loses that
  section and its now-unused import.
- The TUN page loses its `Apps` section.
- `settingsEntries` gains two `ToolEntry` rows between Appearance and Inbound:
  Notification (always) and Proxied apps (still gated by `caps.of('perApp')`, so a
  host that answers perApp=false hides it exactly as before).
- Colours follow the page each came from — pink from Appearance, teal from TUN.

## Tests

- The notification tests mount `NotificationPage` instead of `AppearancePage`.
- The per-app manifest test asserts on the Tools list rather than opening TUN.
- `Notification` leaves the "entries with no host counterpart are gone" list: it
  now has a page of its own behind it.
- A new case pins the placement: both entries present on the Tools list, and
  `Proxied apps` absent from the TUN page.

## Verification

`flutter analyze --fatal-infos` clean; **1708 tests pass**.
