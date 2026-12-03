// The barrel of the app's own widgets. The shared page chrome itself lives in
// box_scaffold.dart and is re-exported below; the rest is re-exports of the
// component and prism-UI libraries app code reaches for by habit.
//
// Page libraries are deliberately absent: page-to-page access is a direct
// import of the page file, and the page libraries app_exports.dart carries
// are the only barrel exports of them. The barrel test pins both halves of
// that split.
//
// Prism is the UI authority: this barrel exports the app's shared chrome,
// components and Prism UI. The framework comes from Prism's single
// `package:flutter/widgets.dart` export in ui/prism_ui.dart.
export 'box_scaffold.dart';
export 'box.dart';
export 'l10n.dart';
export 'components/option_sheet.dart';
export 'components/settings_controls.dart';
export 'ui/ui.dart';
export 'ui/icons/icons.dart';
