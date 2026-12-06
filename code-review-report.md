# Code Review — Flrone (session diff)

Base: `1282ee5f` → `HEAD` `1dde4b12` · 37 commits · 43 files · +23,686/−421 (≈21,225 lines are generated `sing-box.michongs.json`).
Reviewed with `code-review-skill` (Dart/Flutter · Kotlin/Android · Go guides). Focus: newest un-reviewed hand-written changes (notification permission row `1dde4b12`, About legal links `5e19109e`), plus scope-level notes on the broader diff.

## Findings
| Sev | File:line | Finding | Fix |
|---|---|---|---|
| 🟡 important | `flutter/lib/pages/settings.dart` `_NotificationPermissionRowState.onPressed` | After opening system settings, `_load()` runs immediately (startActivity returns at launch, not on return), so the row shows **stale** permission until the page is reopened. | Refresh on app resume via `WidgetsBindingObserver.didChangeAppLifecycleState == resumed` (or `AppLifecycleListener`) instead of right after `openNotificationSettings()`. |
| 💡 suggestion | `settings.dart` NotificationPermissionRow | On Android 13+ `granted=false` only offers “open settings”; nothing ever requests `POST_NOTIFICATIONS`. | Add a one-time runtime request (`ActivityCompat.requestPermissions`) on first VPN start/notification-enable, or an explicit “Allow” action. |
| 🟢 nit | `flutter/lib/pages/about_page.dart` “Legal & support” rows | Link labels are literal English (`'Privacy policy'`, `'Support / feedback'`…) not `context.tr(...)`, unlike the rest of settings → untranslated in zh UI. | Wrap labels (and subtitles) in `context.tr`. |
| 🟢 nit | `about_page.dart` Rate link | Play package id `com.throneflclash` hardcoded; drift when `applicationId` changes. | Derive from `applicationId`/BuildConfig via bridge. |
| 🟢 nit | whole diff | +23k lines dominated by generated `flutter/assets/schema/sing-box.michongs.json` (21,225). | Mark it generated (`.gitattributes linguist-generated`) or review separately; keep PRs small. |
| 💡 suggestion | (prior audit) `services/connectivity_checker.dart:1466` | Plaintext `http://91.108.56.100/` reachability probe (no data); Dart HttpClient ignores Android cleartext policy. | Use https / data-free TLS endpoint. |
| 📚 learning | `platform_api.dart` | `notifications.state` returns `sdk`, unused in Dart. | Harmless; keep wire minimal or document. |
| 🎉 praise | Kotlin `FlronePlatformBridge` / `settings.dart` | Clean guarded bridge (`runCatching`+`Logs.w`), combines POST_NOTIFICATIONS + channel-enabled into one boolean, localized row, pure Prism, analyze/i18n/Kotlin-compile all green. | — |
| 🎉 praise | Go import/SSRF/network | Import leniency has tests; SSRF guards (`ImportedRemoteUrl`/`UrlSafety`), `network_security_config` cleartext-denied-by-default are solid. | — |

## Language notes
- **Dart/Flutter** (`reference/dart.md`): controllers disposed; `mounted` guards present; new `ConsumerStatefulWidget` is fine — add lifecycle observer for the permission refresh (above). No `setState`-in-build or async-in-build issues.
- **Kotlin/Android** (`reference/kotlin.md`): permission/intent reads use app context correctly; `Intent.FLAG_ACTIVITY_NEW_TASK` set for `startActivity` from non-activity context; failures logged not thrown.
- **Go** (`reference/go.md`): import codec changes return errors rather than panicking; unknown-field retention is intentional (accept-and-preserve).

## Decision
💬 **Comment** — no 🔴 blocking issues. One 🟡 (`NotificationPermissionRow` stale-on-resume) worth fixing before the next release; rest are nits/suggestions.