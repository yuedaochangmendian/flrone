// The rule-set picker offers the bett-rules catalog, not only the providers the
// table already declares. Order and de-duplication are the contract: a declared
// provider stays first, a catalog name appears once, and an already-chosen tag
// neither knows is still offered so the rule never looks unselected.

import 'package:flrone/data/route_object.dart' as route;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the catalog is offered alongside the declared providers', () {
    final values = route.routeRuleSetPickerValues(
      declared: ['geoip-cn'],
      catalog: {'geosite-cn', 'geosite-apple-cn'},
      selected: const [],
    );
    expect(values, ['geoip-cn', 'geosite-cn', 'geosite-apple-cn']);
  });

  test('a tag both declared and in the catalog appears once', () {
    final values = route.routeRuleSetPickerValues(
      declared: ['geosite-cn'],
      catalog: {'geosite-cn', 'geoip-cn'},
      selected: const ['geosite-cn'],
    );
    expect(values, ['geosite-cn', 'geoip-cn']);
  });

  test('a selected tag neither knows is still offered', () {
    final values = route.routeRuleSetPickerValues(
      declared: const [],
      catalog: const {},
      selected: const ['retired-provider'],
    );
    expect(values, ['retired-provider']);
  });

  test('an empty catalog still offers the declared providers', () {
    // The runtime srslist.h may be absent before the host materializes it.
    final values = route.routeRuleSetPickerValues(
      declared: ['geoip-cn'],
      catalog: const {},
      selected: const [],
    );
    expect(values, ['geoip-cn']);
  });
}
