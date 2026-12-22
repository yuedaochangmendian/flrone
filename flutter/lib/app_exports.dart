// The app-level export surface: everything app code reaches for across
// feature areas — the shared chrome, components and prism UI that
// widgets.dart also exports, plus the page libraries widgets.dart no
// longer owns.
//
// The split between the two barrels is fixed, and the barrel test pins it:
//   * widgets.dart never exports a pages/ library, so widget-layer code
//     cannot pick up hidden page-to-page dependencies through it;
//   * app_exports.dart is the only barrel that carries pages/.
// Page-to-page access should still be a direct import of the page file
// when that is clearer — pages reach other pages directly; reach for this
// barrel when a file pairs shared symbols with several page libraries.
// The component libraries stay exported from both barrels: widgets.dart
// keeps them for its existing widget-layer consumers, this barrel carries
// them for cross-feature consumers.
//
// Prism is the UI authority: this barrel exports the app-level shared chrome,
// components, pages and Prism UI. The framework comes from Prism's single
// `package:flutter/widgets.dart` export in ui/prism_ui.dart.
export 'box_scaffold.dart';
export 'box.dart';
export 'l10n.dart';
export 'components/option_sheet.dart';
export 'components/settings_controls.dart';
export 'pages/core_page.dart';
export 'pages/dns_page.dart';
export 'pages/inbound_page.dart';
export 'pages/notification_page.dart';
export 'pages/presets_page.dart';
export 'pages/subscription_page.dart';
export 'pages/tun_page.dart';
export 'pages/routing_page.dart';
export 'pages/route_object_page.dart';
export 'pages/speed_test_page.dart';
export 'pages/node_tuning_page.dart';
export 'ui/ui.dart';
export 'ui/icons/icons.dart';
