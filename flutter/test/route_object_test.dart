// The native sing-box route document (t10): the pure helpers the Routing screen
// uses for validation and summary text. No Throne rule aliases are exercised
// here because none exist in the model.

import 'package:flrone/data/route_object.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> validRoute() => <String, dynamic>{
  'rule_set': <Object?>[
    <String, dynamic>{
      'type': 'remote',
      'tag': 'geoip-cn',
      'format': 'binary',
      'url': 'https://example.test/geoip-cn.srs',
    },
  ],
  'rules': <Object?>[
    <String, dynamic>{'action': 'sniff'},
  ],
  'final': 'proxy',
  'default_domain_resolver': <String, dynamic>{'server': 'dns-direct'},
};

void main() {
  test('a complete native route validates', () {
    final route = validRoute();
    expect(validateRouteObject(route), isNull);
  });

  test('a retired geo condition is refused instead of mapped', () {
    final route = validRoute();
    route['rules'] = <Object?>[
      <String, dynamic>{
        'action': 'route',
        'outbound': 'direct',
        'geosite': <String>['cn'],
      },
    ];
    expect(validateRouteObject(route), contains('Retired geo condition'));
  });

  test('a rule may not reference an undefined provider', () {
    final route = validRoute();
    route['rules'] = <Object?>[
      <String, dynamic>{
        'action': 'route',
        'outbound': 'proxy',
        'rule_set': <String>['missing'],
      },
    ];
    expect(validateRouteObject(route), contains('undefined rule set'));
  });

  test('the kernel can derive a bundled tag but not an unknown one', () {
    final route = validRoute();
    route['rules'] = [
      {
        'type': 'logical',
        'mode': 'or',
        'outbound': 'proxy',
        'rules': [
          {
            'rule_set': ['geoip-cn', 'catalog-only'],
          },
        ],
      },
    ];
    expect(
      validateRouteObject(route, catalog: {'geoip-cn', 'catalog-only'}),
      isNull,
    );
    expect(
      validateRouteObject(route, catalog: {'other'}),
      contains('undefined rule set catalog-only'),
    );
    expect(routeRuleSets(route), hasLength(1));
  });

  test('duplicate provider tags are refused', () {
    final route = validRoute();
    route['rule_set'] = <Object?>[
      <String, dynamic>{
        'type': 'remote',
        'tag': 'same',
        'url': 'https://example.test/a.srs',
      },
      <String, dynamic>{
        'type': 'remote',
        'tag': 'same',
        'url': 'https://example.test/b.srs',
      },
    ];
    route['rules'] = <Object?>[];
    expect(validateRouteObject(route), contains('Duplicate rule set tag'));
  });

  test('a remote provider needs an http(s) URL', () {
    final route = validRoute();
    route['rule_set'] = <Object?>[
      <String, dynamic>{
        'type': 'remote',
        'tag': 'set',
        'url': 'file:///rules.srs',
      },
    ];
    route['rules'] = <Object?>[];
    expect(validateRouteObject(route), contains('http(s)'));
  });

  test('an empty route-options rule is refused', () {
    final route = validRoute();
    route['rules'] = <Object?>[
      <String, dynamic>{
        'action': 'route-options',
        'rule_set': <String>['geoip-cn'],
      },
    ];
    expect(validateRouteObject(route), contains('needs at least one option'));
  });

  test('no_drop with method=drop is refused like the kernel refuses it', () {
    final route = validRoute();
    route['rules'] = <Object?>[
      <String, dynamic>{'action': 'reject', 'method': 'drop', 'no_drop': true},
    ];
    expect(validateRouteObject(route), contains('no_drop'));
  });

  test('a logical rule validates its nested rules', () {
    final route = validRoute();
    route['rules'] = <Object?>[
      <String, dynamic>{
        'type': 'logical',
        'mode': 'and',
        'rules': <Object?>[
          <String, dynamic>{
            'domain_suffix': <String>['a.test'],
          },
        ],
        'action': 'route',
        'outbound': 'proxy',
      },
    ];
    expect(validateRouteObject(route), isNull);
  });

  test('the default resolver reads both wire spellings', () {
    expect(
      routeDefaultResolver(<String, dynamic>{
        'default_domain_resolver': 'dns-direct',
      }),
      ('dns-direct', ''),
    );
    expect(
      routeDefaultResolver(<String, dynamic>{
        'default_domain_resolver': <String, dynamic>{
          'server': 'dns-remote',
          'strategy': 'prefer_ipv4',
        },
      }),
      ('dns-remote', 'prefer_ipv4'),
    );
    expect(routeDefaultResolverObject('dns-direct', ''), <String, dynamic>{
      'server': 'dns-direct',
    });
  });

  test('profile tags are stable and parse back', () {
    expect(routeProfileTag(7), 'route-7');
    expect(routeProfileID('route-7'), 7);
    expect(routeProfileID('proxy'), isNull);
    expect(routeProfileID('route-0'), isNull);
  });

  test('the outbound picker keeps proxy/direct and fixed nodes only', () {
    final choices = routeOutboundChoices(<Map<String, dynamic>>[
      <String, dynamic>{'id': 7, 'tag': 'Node Seven'},
      <String, dynamic>{'id': 3, 'tag': 'Selector', 'isSelector': true},
    ]);
    expect(choices, <(String, String)>[
      ('Proxy', 'proxy'),
      ('Direct', 'direct'),
      ('Node Seven (#7)', 'route-7'),
    ]);
  });

  test('a rule summary uses native tokens', () {
    final rule = <String, dynamic>{
      'action': 'route',
      'outbound': 'proxy',
      'domain_suffix': <String>['cn.test', 'cn2.test'],
      'rule_set': <String>['geosite-cn'],
    };
    expect(routeRuleActionText(rule), 'route → proxy');
    expect(
      routeRuleConditionsText(rule),
      contains('domain_suffix: cn.test +1'),
    );
    expect(routeRuleConditionsText(rule), contains('rule_set: geosite-cn'));
  });

  test('route lists and provider details read the native shape', () {
    final route = validRoute();
    expect(routeRuleSets(route), hasLength(1));
    expect(routeProviderTagLabel(routeRuleSets(route).first), 'geoip-cn');
    expect(
      routeProviderDetail(routeRuleSets(route).first),
      contains('example.test'),
    );
    expect(
      routeRuleSetUse(<String, dynamic>{
        'rule_set': <String>['a', 'b'],
      }),
      <String>['a', 'b'],
    );
  });
}
