// The Routing screen: one global rule table. `settings.dart` and
// `configuration.dart` open [RoutingPage], so the name and the no-argument
// constructor stay as they were; the rule list and its toolbar now live in
// [GlobalRulesPage] (the former profile editor, with the profile metadata gone).
//
// The engine settings screen, the rule-set status caption and the shared
// date/naming helpers moved to route_engine_settings_page.dart: the rule editor
// hosts the settings entry, so keeping them in the page that hosts the editor
// was one side of an import cycle. This file re-exports them, so the
// historical `routing_page.dart` import path keeps its whole surface.

import '../widgets.dart';
import 'route_profile_editor_page.dart';

export 'route_engine_settings_page.dart'
    show RouteEngineSettingsPage, routeDateTime;

/// The routing screen. Thin shell over the single global rule list so the
/// existing entry points keep opening the same page.
class RoutingPage extends StatelessWidget {
  const RoutingPage({super.key});

  @override
  Widget build(BuildContext context) => const GlobalRulesPage();
}
