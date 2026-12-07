// The Routing screen: one native sing-box route object (t10).
//
// `settings.dart` and `configuration.dart` open [RoutingPage], so the class
// name and its no-argument constructor stay; the page itself is the native
// route-object editor. The engine switches the route screen keeps still live
// in route_engine_settings_page.dart, which this file re-exports.

import '../widgets.dart';
import 'route_object_page.dart';

export 'route_engine_settings_page.dart'
    show RouteEngineSettingsPage, routeDateTime;

class RoutingPage extends StatelessWidget {
  const RoutingPage({super.key});

  @override
  Widget build(BuildContext context) => const RouteObjectPage();
}
