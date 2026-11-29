// The barrel of the app's own widgets. The shared page chrome itself lives in
// box_scaffold.dart and is re-exported below; the rest is re-exports of the
// component, page and prism-UI libraries app code reaches for by habit.
//
// Prism's widgets take the names Material uses for the same ideas; ours are the
// prism ones, so Material's are hidden here rather than shadowing them. The
// import and the export below carry the same hide list on purpose — the barrel
// test asserts the two never drift. The library body itself no longer
// references Material names (its widgets moved to box_scaffold.dart), so the
// import is kept only as the export's counterpart.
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

// The export is the barrel's whole contract: the same names Material uses are
// hidden here so app code importing widgets.dart sees prism's widgets, the
// app's shared chrome from box_scaffold.dart, and the component, page and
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
