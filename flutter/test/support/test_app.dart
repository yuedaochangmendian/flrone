import 'package:flutter/foundation.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flrone/app_view_scope.dart';
import 'package:flrone/ui/ui.dart';

class TestUiLocalizations implements UiLocalizations {
  const TestUiLocalizations();

  @override
  String get back => 'Back';
  @override
  String get cancel => 'Cancel';
  @override
  String get clearSearch => 'Clear search';
  @override
  String get close => 'Close';
  @override
  String get copy => 'Copy';
  @override
  String get cut => 'Cut';
  @override
  String get dialog => 'Dialog';
  @override
  String get hidePassword => 'Hide password';
  @override
  String get more => 'More';
  @override
  String get noSearchResults => 'No search results';
  @override
  String get paste => 'Paste';
  @override
  String get reset => 'Reset';
  @override
  String get select => 'Select';
  @override
  String get search => 'Search';
  @override
  String get selectAll => 'Select all';
  @override
  String get showLess => 'Show less';
  @override
  String get showMore => 'Show more';
  @override
  String get showPassword => 'Show password';
  @override
  String get sort => 'Sort';
  @override
  String get submit => 'Submit';
}

class _Delegate extends LocalizationsDelegate<UiLocalizations> {
  const _Delegate();

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<UiLocalizations> load(Locale locale) =>
      SynchronousFuture(const TestUiLocalizations());

  @override
  bool shouldReload(_Delegate old) => false;
}

const testDelegates = <LocalizationsDelegate<dynamic>>[
  _Delegate(),
  GlobalWidgetsLocalizations.delegate,
];

class TestApp extends StatelessWidget {
  const TestApp({
    super.key,
    required this.child,
    this.homeBuilder = _identity,
    this.locale,
    this.theme,
    this.darkTheme,
    this.themeMode,
    this.remoteFocus = false,
    this.liquidGlass,
  });

  final Widget child;
  final Widget Function(Widget child) homeBuilder;
  final Locale? locale;
  final ThemeData? theme;
  final ThemeData? darkTheme;
  final ThemeMode? themeMode;
  final bool remoteFocus;
  final LiquidGlassQuality? liquidGlass;

  static Widget _identity(Widget child) => child;

  @override
  Widget build(BuildContext context) => PrismApp(
    locale: locale,
    theme: theme,
    darkTheme: darkTheme,
    themeMode: themeMode ?? ThemeMode.system,
    localizationsDelegates: testDelegates,
    remoteFocus: remoteFocus,
    liquidGlass: liquidGlass,
    // The app shell's own scope: PrismApp no longer derives it, so a test's
    // pages, sheets and docks branch on what the app's do.
    builder: withAppViewScope,
    home: homeBuilder(child),
  );
}

/// An app with only what a widget test asks of it, on the real PrismApp.
class HostApp extends StatelessWidget {
  const HostApp({
    super.key,
    this.navigatorKey,
    this.home,
    this.onGenerateRoute,
    this.builder,
    this.theme,
    this.darkTheme,
    this.themeMode = ThemeMode.system,
    this.locale,
    this.remoteFocus = false,
    this.debugShowCheckedModeBanner = false,
  });

  final GlobalKey<NavigatorState>? navigatorKey;
  final Widget? home;
  final RouteFactory? onGenerateRoute;

  /// Stands between the app's view scope and the navigator, where a test adds
  /// what only it asks of the host.
  final TransitionBuilder? builder;
  final ThemeData? theme;
  final ThemeData? darkTheme;
  final ThemeMode themeMode;
  final Locale? locale;
  final bool remoteFocus;
  final bool debugShowCheckedModeBanner;

  @override
  Widget build(BuildContext context) => PrismApp(
    navigatorKey: navigatorKey,
    home: home,
    onGenerateRoute: onGenerateRoute,
    // The app shell's own scope, outside whatever the test itself wraps the
    // navigator in: PrismApp no longer derives it.
    builder: (context, child) => withAppViewScope(
      context,
      builder == null ? child : builder!(context, child),
    ),
    theme: theme,
    darkTheme: darkTheme,
    themeMode: themeMode,
    locale: locale,
    remoteFocus: remoteFocus,
    localizationsDelegates: testDelegates,
    debugShowCheckedModeBanner: debugShowCheckedModeBanner,
  );
}

/// A card route that settles over two seconds, for a test that needs the route
/// still moving while it feeds a batch.
///
/// A plain [PageRoute] would not do: [CardRouteMixin.canTransitionTo] only
/// accepts card routes, so only a card route drives the covered page's
/// `secondaryAnimation` (and with it [isRouteMoving]).
class SlowCardRoute<T> extends PageRoute<T> with CardRouteMixin<T> {
  SlowCardRoute({required this.builder, super.settings});

  /// Critically damped over two seconds from rest: no overshoot, and a partial
  /// pump leaves the route visibly moving.
  static final _spring = SpringDescription.withDurationAndBounce(
    duration: const Duration(seconds: 2),
  );

  final WidgetBuilder builder;

  // Like the app's own card routes, which paint their page at rest off screen
  // instead of letting HeroController hold the first frame offstage.
  @override
  set offstage(bool value) {}

  @override
  Widget buildCardPage(BuildContext context) => builder(context);

  @override
  SpringDescription get openSpring => _spring;

  @override
  SpringDescription get closeSpring => _spring;

  @override
  double get openLaunchSpeed => 0;

  @override
  double get closeLaunchSpeed => 0;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);
}

/// A plain page route with a fade, for a test about what is under or over it.
class HostPageRoute<T> extends PageRoute<T> {
  HostPageRoute({
    required this.builder,
    super.settings,
    super.fullscreenDialog,
  });

  final WidgetBuilder builder;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  @override
  bool get maintainState => true;

  @override
  Duration get transitionDuration => const Duration(milliseconds: 300);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => builder(context);

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => FadeTransition(opacity: animation, child: child);
}
