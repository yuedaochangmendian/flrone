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
// Prism's widgets take the names Material uses for the same ideas; ours
// are the prism ones, so Material's are hidden here rather than shadowing
// them. The import and the export below carry the same hide list on
// purpose and it must match widgets.dart's — the barrel test asserts the
// lists never drift. The library body itself references no Material names,
// so the import is kept only as the export's counterpart.
// ignore: unused_import
import 'package:material_ui/material_ui.dart'
    hide
        AlertDialog,
        Banner,
        ButtonLayerBuilder,
        ButtonStyle,
        ButtonTheme,
        ButtonThemeData,
        Card,
        Checkbox,
        Chip,
        ColorScheme,
        Divider,
        ExpandIcon,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        LinearProgressIndicator,
        NavigationBar,
        NavigationDestination,
        OutlinedButton,
        PopupMenuItem,
        Scaffold,
        ScaffoldState,
        Scrollbar,
        SelectableText,
        SelectionArea,
        Slider,
        Switch,
        TabBarView,
        TabController,
        TextButton,
        TextField,
        TextFormField,
        Theme,
        ThemeData,
        ThemeMode;

// The export is the barrel's whole contract: the same names Material uses
// are hidden here so app code importing app_exports.dart sees prism's
// widgets, the app's shared chrome and components, and the page and
// prism-UI libraries.
export 'package:material_ui/material_ui.dart'
    hide
        AlertDialog,
        Banner,
        ButtonLayerBuilder,
        ButtonStyle,
        ButtonTheme,
        ButtonThemeData,
        Card,
        Checkbox,
        Chip,
        ColorScheme,
        Divider,
        ExpandIcon,
        FilledButton,
        IconButton,
        InputBorder,
        InputDecoration,
        LinearProgressIndicator,
        NavigationBar,
        NavigationDestination,
        OutlinedButton,
        PopupMenuItem,
        Scaffold,
        ScaffoldState,
        Scrollbar,
        SelectableText,
        SelectionArea,
        Slider,
        Switch,
        TabBarView,
        TabController,
        TextButton,
        TextField,
        TextFormField,
        Theme,
        ThemeData,
        ThemeMode;

export 'box_scaffold.dart';
export 'box.dart';
export 'l10n.dart';
export 'components/option_sheet.dart';
export 'components/settings_controls.dart';
export 'pages/settings_pages.dart';
export 'pages/routing_page.dart';
export 'pages/route_profile_editor_page.dart';
export 'pages/route_rule_editor_page.dart';
export 'pages/route_texts.dart';
export 'pages/auto_selector.dart';
export 'pages/speed_test.dart';
export 'pages/node_tuning.dart';
export 'ui/ui.dart';
export 'ui/icons/icons.dart';
