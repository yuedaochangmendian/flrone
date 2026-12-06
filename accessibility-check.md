# Accessibility Check — Flrone (Flutter UI)

Scope (screens): 首页状态/仪表盘、配置列表、节点编辑(ProtocolForm)、设置/外观、连接页、自动选择、关于/授权。
Method: static source review (no device render). Rules per skill; `not checked` where a device/tool is required.

| Screen / Area | Rule | Result | Evidence / Fix |
|---|---|---|---|
| 全局 | Text scales | pass (static) | Screens read `MediaQuery.textScalerOf` and scale heights: `components/status_panel.dart:783,812`, `pages/dashboard_page.dart:663`, `box_scaffold.dart:426`, `app.dart:504`, `pages/about_page.dart:342`, `components/intranet_panel.dart:121,200`. Need device recheck at max size. |
| 全局 | Contrast | not checked: needs render | Theme-driven colors (`context.colorScheme`), no hardcoded low-contrast pairs found; verify light/dark visually. |
| 全局 | Screen readers | pass (static) / recheck | `Semantics`/`semanticLabel` used (69 refs: `ui/connected_button.dart`, `ui/loading.dart`, `components/speed_gauge.dart`, `ui/navigation_dock.dart`); icon actions carry `tooltip:` (171 refs). Verify traversal with TalkBack. |
| 全局 | Touch targets | review | Most actions use IconButton/Prism buttons (≥48dp). Custom `GestureDetector/InkWell` only 23 sites (`ui/popup.dart`, `ui/switch.dart`, `ui/paged_sheet.dart`, …) — verify each ≥48dp spacing. |
| 状态卡 | Colour not sole signal | pass | 状态/质量 chips show text + icon (`components/status_panel.dart`), not colour-only. |
| 状态卡 / 仪表盘 / 配置 | Motion | pass (static) | Reduce-motion respected: `components/status_panel.dart:1353`, `components/dashboard_editor.dart:87,189`, `pages/configurations.dart:604,677`. |
| 节点编辑(表单) | Forms: label/error/keyboard | pass (static) | `components/form.dart` FormRow label + `protocol_form_page.dart` inline `_rowErrors`, numeric fields use `TextInputType.number` / digitsOnly. |
| 全局 | Time-limited content | pass (static) | No auto-dismissing critical content found; toasts/sheets user-dismissable. |
| 全局 | Sound/haptics as only signal | pass (static) | No sound/haptic-only status; visual text always present. |
| 全局 | Truncation at large text | review (low) | `maxLines:1`/ellipsis (176 refs, e.g. `status_panel.dart`, `configuration_card.dart`, `proxy_card.dart`) — acceptable for secondary values, but verify primary labels don't clip at max scale. |

Follow-ups (needs device / tool):
1. Large-text pass at max system font on 首页/配置/节点编辑/设置 (confirm nothing clipped/overlapped).
2. Contrast audit light+dark (body 4.5:1, large/icons 3:1).
3. TalkBack traversal of home status card, config list, and node form (primary actions labelled, order matches visual).
4. Spot-check custom tap targets (`ui/popup.dart`, `ui/switch.dart`) are ≥48dp.

Summary: no confirmed high-severity failure in static review; text-scaling and reduce-motion are explicitly handled across the main screens. 3 device checks (`large text`, `contrast`, `TalkBack`) remain `not checked`.

PASS (static)