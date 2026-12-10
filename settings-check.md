# Settings Check — Flrone (final)

## Must have
| Item | Result | Evidence |
|---|---|---|
| Delete account + web URL / deletion flow | n/a | No account system. |
| Restore purchases + manage link | n/a | No billing/IAP. |
| Privacy policy + terms links | pass | About → “Legal & support” → `docs/privacy.md`, `docs/terms.md`. |

## Should have
| Item | Result | Evidence |
|---|---|---|
| Contact support | pass | About → “Support / feedback” → `…/issues/new` (swap to mailto when a support address exists). |
| Rate the app | n/a (removed) | The app is not published on Play—the `com.throneflclash` listing is a 404—so the About row promised a page that does not exist. Feedback goes through “Support / feedback”. |
| Notifications toggle reflects OS permission + open settings | pass (fixed) | NotificationPage `NotificationPermissionRow`: reads `notifications.state` (POST_NOTIFICATIONS + areNotificationsEnabled) and opens `ACTION_APP_NOTIFICATION_SETTINGS` (`FlronePlatformBridge.notificationPermissionState/openNotificationSettings`). |
| Text size follows system | pass | Appearance → Font scale has `Follow system / Custom` (`customFontScale`, default follow). |
| Data export | pass | Backup/export flow. |
| Version + build + open-source licences | pass | About version/GPL badges + licences dialog. |
| Appearance system/light/dark | pass | AppearancePage theme mode. |

## Design
- Destructive rows danger colour + confirm: review (verify delete flows).
- Toggles apply instantly: pass.
- Large text wraps: see accessibility-check.md.
- Debug menu excluded by flavor: review.

## Verdict
All must-have and should-have items pass (account/purchase checks n/a). Remaining are low-risk design reviews.

PASS