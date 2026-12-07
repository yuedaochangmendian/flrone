// The DNS document and its schema binding: the key sets, the round trip, the
// validation, the one-time legacy migration and the kernel projection.
//
// The schema is the real bundled asset, parsed the way the editors parse it, so a
// kernel update that changes the DNS surface fails here instead of leaving the
// page silently short of fields.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/data/dns_document.dart';
import 'package:flrone/data/dns_schema.dart';
import 'package:flrone/ui/json/engine/schema_document.dart';
import 'package:flrone/ui/json/engine/schema_store.dart';

/// The bundled asset, parsed exactly as the editors parse it.
SchemaDocument schemaDocument() {
  final text = File('assets/schema/sing-box.json').readAsStringSync();
  final document = SchemaStore.parse(text);
  if (document == null) throw StateError('the bundled schema must parse');
  return document;
}

Map<String, dynamic> defs(SchemaDocument document) =>
    SchemaDocument.obj(document.root[r'$defs'])!;

Map<String, dynamic> defOf(SchemaDocument document, String name) =>
    SchemaDocument.obj(defs(document)[name])!;

/// A server of [type] with the minimum the kernel needs for it.
DnsServer serverOf(String type) => switch (type) {
  'udp' || 'tcp' || 'tls' || 'https' || 'h3' || 'quic' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{'server': 'dns.example', 'server_port': 853},
  ),
  'group' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{
      'servers': <String>['udp'],
    },
  ),
  'hosts' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{
      'predefined': <String, Object?>{'example.com': '1.2.3.4'},
    },
  ),
  'fakeip' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{'inet4_range': '198.18.0.0/15'},
  ),
  'resolved' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{'service': 'systemd-resolved'},
  ),
  'tailscale' || 'easytier' || 'openvpn' || 'openconnect' => DnsServer(
    type: type,
    tag: type,
    fields: <String, Object?>{'endpoint': 'ep'},
  ),
  _ => DnsServer(type: type, tag: type),
};

void main() {
  final document = schemaDocument();
  final schema =
      DnsSchema.fromDocument(document) ??
      (throw StateError('the schema must expose the DNS definitions'));

  test('every kernel DNS server type has a form, in schema order', () {
    // The asset carries the kernel's whole union.
    final raw = jsonDecode(
      File('assets/schema/sing-box.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    final union = ((raw[r'$defs'] as Map)['DNSServer'] as Map)['oneOf'] as List;
    final kernelTypes = <String>[
      for (final variant in union)
        if ((variant as Map)['properties']['type']['const']
            case final String name)
          name,
    ];
    expect(kernelTypes, dnsServerTypes);
    // The editor's schema store drops the types the Android core cannot run
    // (SchemaStore._unsupported), so the form offers the rest.
    expect(
      schema.serverTypes.map((variant) => variant.name),
      dnsServerTypes.where(
        (type) => !const <String>{'dhcp', 'tailscale'}.contains(type),
      ),
    );
    for (final variant in schema.serverTypes) {
      expect(variant.fields, isNotEmpty, reason: variant.name);
      expect(
        variant.fields.map((field) => field.key),
        isNot(contains('tag')),
        reason: 'the editor owns the tag row',
      );
    }
  });

  test('every kernel DNS rule action has a form, in schema order', () {
    expect(schema.ruleActions.map((variant) => variant.name), dnsRuleActions);
    for (final variant in schema.ruleActions) {
      expect(variant.fields, isNotEmpty, reason: variant.name);
    }
  });

  test('the option keys are the schema DNS definition', () {
    final properties = SchemaDocument.obj(
      defOf(document, 'DNS')['properties'],
    )!;
    final keys = <String>[
      for (final key in properties.keys)
        if (key != 'servers' && key != 'rules') key,
    ];
    expect(dnsOptionKeys, keys);
    expect(
      schema.options.map((field) => field.key),
      keys.where((key) => key != 'optimistic'),
      reason: 'the optimistic option is its own section',
    );
  });

  test('the strategy and rcode pickers are the schema enums', () {
    final strategy = schema.options.firstWhere(
      (field) => field.key == 'strategy',
    );
    expect(strategy.kind, DnsFieldKind.text);
    expect(strategy.choices, dnsDomainStrategies);
    final rcode = schema.options.firstWhere(
      (field) => field.key == 'default_reject_rcode',
    );
    expect(rcode.kind, DnsFieldKind.text);
    expect(rcode.choices, dnsRejectRcodes);
    expect(rcode.choices, contains('NXDOMAIN'));
  });

  test('the field kinds follow the schema', () {
    final udp = schema.serverTypes.firstWhere(
      (variant) => variant.name == 'udp',
    );
    DnsField field(String key) =>
        udp.fields.firstWhere((candidate) => candidate.key == key);
    expect(field('server').kind, DnsFieldKind.text);
    expect(field('server_port').kind, DnsFieldKind.integer);
    expect(field('udp_gso').kind, DnsFieldKind.boolean);
    expect(field('connect_timeout').kind, DnsFieldKind.duration);
    expect(field('domain_resolver').kind, DnsFieldKind.object);
    final hosts = schema.serverTypes.firstWhere(
      (variant) => variant.name == 'hosts',
    );
    expect(
      hosts.fields
          .firstWhere((candidate) => candidate.key == 'predefined')
          .kind,
      DnsFieldKind.object,
    );
    final group = schema.serverTypes.firstWhere(
      (variant) => variant.name == 'group',
    );
    expect(
      group.fields.firstWhere((candidate) => candidate.key == 'servers').kind,
      DnsFieldKind.list,
    );
    final fakeip = schema.serverTypes.firstWhere(
      (variant) => variant.name == 'fakeip',
    );
    expect(
      fakeip.fields
          .firstWhere((candidate) => candidate.key == 'inet4_range')
          .kind,
      DnsFieldKind.text,
    );
    final queryType = schema.ruleFilters.firstWhere(
      (candidate) => candidate.key == 'query_type',
    );
    expect(queryType.kind, DnsFieldKind.list);
  });

  test('the match filters cover the kernel rule conditions', () {
    final keys = schema.ruleFilters.map((field) => field.key).toSet();
    for (final expected in const <String>[
      'domain',
      'domain_suffix',
      'domain_keyword',
      'domain_regex',
      'query_type',
      'query_dnssec',
      'ip_cidr',
      'ip_is_private',
      'rule_set',
      'inbound',
      'clash_mode',
      'protocol',
      'network',
      'source_ip_cidr',
      'process_name',
      'response_rcode',
      'invert',
    ]) {
      expect(keys, contains(expected), reason: expected);
    }
    expect(keys, isNot(contains('action')));
  });

  test(
    'every server type and rule action round trips through the settings row',
    () {
      final built = DnsDocument(
        servers: <DnsServer>[for (final type in dnsServerTypes) serverOf(type)],
        rules: <DnsRule>[
          for (final action in dnsRuleActions)
            DnsRule(
              fields: <String, Object?>{
                'action': action,
                if (action == 'route' || action == 'evaluate') 'server': 'udp',
              },
            ),
        ],
        options: <String, Object?>{
          'final': 'udp',
          'strategy': 'prefer_ipv4',
          'timeout': '2s',
          'cache_capacity': 4096,
          'disable_cache': false,
          'round_robin_cache': true,
          'optimistic': <String, Object?>{'enabled': true, 'timeout': '30s'},
        },
      );
      expect(built.error, isNull);
      final restored = DnsDocument.migrateLegacy(built.toSettingValue())!;
      expect(restored.toJson(), built.toJson());
      expect(restored.servers.map((server) => server.type), dnsServerTypes);
      expect(restored.rules.map((rule) => rule.action), dnsRuleActions);
    },
  );

  test('optimistic reads both kernel spellings and writes the right one', () {
    final plain = DnsDocument(options: <String, Object?>{'optimistic': true});
    expect(plain.optimisticEnabled, isTrue);
    expect(plain.optimisticTimeout, '');
    final timed = DnsDocument(
      options: <String, Object?>{
        'optimistic': <String, Object?>{'enabled': true, 'timeout': '30s'},
      },
    );
    expect(timed.optimisticEnabled, isTrue);
    expect(timed.optimisticTimeout, '30s');
    final next = timed.copy()..setOptimistic(enabled: true, timeout: '');
    expect(next.options['optimistic'], isTrue);
    next.setOptimistic(enabled: false);
    expect(next.options.containsKey('optimistic'), isFalse);
  });

  test('the validation catches what would break the kernel build', () {
    expect(defaultDnsDocument().error, isNull);
    final duplicate = DnsDocument(
      servers: <DnsServer>[serverOf('udp'), serverOf('udp')],
    );
    expect(duplicate.error, contains('more than once'));
    expect(
      DnsDocument(
        servers: <DnsServer>[DnsServer(type: 'udp', tag: 'a')],
      ).error,
      contains('server address'),
    );
    expect(
      DnsDocument(
        servers: <DnsServer>[
          DnsServer(
            type: 'udp',
            tag: 'a',
            fields: <String, Object?>{'server': '1.1.1.1'},
          ),
        ],
        rules: <DnsRule>[
          DnsRule(fields: <String, Object?>{'action': 'route'}),
        ],
      ).error,
      contains('needs the server'),
    );
    expect(
      DnsDocument(
        servers: <DnsServer>[
          DnsServer(
            type: 'udp',
            tag: 'a',
            fields: <String, Object?>{'server': '1.1.1.1'},
          ),
        ],
        rules: <DnsRule>[
          DnsRule(
            fields: <String, Object?>{'action': 'route', 'server': 'missing'},
          ),
        ],
      ).error,
      contains('not a configured DNS server'),
    );
    expect(
      DnsDocument(
        servers: <DnsServer>[
          DnsServer(
            type: 'udp',
            tag: 'a',
            fields: <String, Object?>{'server': '1.1.1.1'},
          ),
        ],
        options: <String, Object?>{'final': 'missing'},
      ).error,
      contains('not a configured DNS server'),
    );
    expect(
      DnsDocument(options: <String, Object?>{'timeout': 'soon'}).error,
      contains('not a kernel duration'),
    );
    expect(
      DnsDocument(options: <String, Object?>{'cache_capacity': -1}).error,
      contains('cannot be negative'),
    );
    expect(
      DnsDocument(
        servers: <DnsServer>[DnsServer(type: 'group', tag: 'g')],
      ).error,
      contains('at least one member'),
    );
    expect(
      DnsDocument(
        servers: <DnsServer>[DnsServer(type: 'hosts', tag: 'h')],
      ).error,
      contains('predefined entries'),
    );
    // A missing FakeIP range is advice, not a refusal: the kernel has a default.
    final fakeip = DnsDocument(
      servers: <DnsServer>[DnsServer(type: 'fakeip', tag: 'f')],
    );
    expect(fakeip.error, isNull);
    expect(
      fakeip.validate().map((issue) => issue.message),
      contains(contains('198.18.0.0/15')),
    );
  });

  test('the legacy raw object is migrated forward once and its retired keys dropped', () {
    const legacy =
        '{"servers":[{"tag":"dns-direct","type":"https","server":"dns.alidns.com"},'
        '{"tag":"fakeip","type":"fakeip","inet4_range":"198.18.0.0/15"}],'
        '"rules":[{"clash_mode":"Global","action":"route","server":"dns-direct"}],'
        '"final":"dns-direct","timeout":"2s","independent_cache":true,"cache_capacity":2048}';
    final migrated = DnsDocument.migrateLegacy(legacy)!;
    expect(migrated.servers.map((server) => server.tag), <String>[
      'dns-direct',
      'fakeip',
    ]);
    expect(migrated.rules, hasLength(1));
    expect(migrated.options.containsKey('independent_cache'), isFalse);
    expect(migrated.options['cache_capacity'], 2048);
    expect(migrated.options['final'], 'dns-direct');
    // An unreadable or absent value is ignored, never half-imported.
    expect(DnsDocument.migrateLegacy('{not json'), isNull);
    expect(DnsDocument.migrateLegacy('[]'), isNull);
    expect(DnsDocument.migrateLegacy(''), isNull);
    expect(DnsDocument.migrateLegacy(null), isNull);
  });

  test('the kernel projection follows the conventional tags and options', () {
    final document = DnsDocument(
      servers: <DnsServer>[
        DnsServer(
          type: 'https',
          tag: dnsRemoteTag,
          fields: <String, Object?>{'server': 'dns.google', 'detour': 'proxy'},
        ),
        DnsServer(
          type: 'https',
          tag: dnsDirectTag,
          fields: <String, Object?>{
            'server': 'dns.alidns.com',
            'server_port': 443,
          },
        ),
        DnsServer(
          type: 'hosts',
          tag: 'hosts',
          fields: <String, Object?>{
            'predefined': <String, Object?>{
              'dns.alidns.com': <String>['223.5.5.5', '223.6.6.6'],
            },
          },
        ),
        DnsServer(
          type: 'fakeip',
          tag: 'fakeip',
          fields: <String, Object?>{'inet4_range': '198.18.0.0/15'},
        ),
      ],
      options: <String, Object?>{
        'final': dnsDirectTag,
        'timeout': '2s',
        'cache_capacity': 4096,
        'optimistic': true,
        'reverse_mapping': true,
      },
    );
    final settings = document.kernelSettings();
    expect(settings['remoteDns'], 'https://dns.google/dns-query');
    expect(settings['directDns'], 'https://dns.alidns.com:443/dns-query');
    expect(settings['dnsFinalOut'], 'direct');
    expect(settings['dnsCacheCapacity'], 4096);
    expect(settings['dnsQueryTimeout'], '2s');
    expect(settings['dnsOptimistic'], isTrue);
    expect(settings['dnsOptimisticTimeout'], '');
    expect(settings['dnsReverseMapping'], isTrue);
    expect(settings['fakeDns'], isTrue);
    expect(settings['dnsUseHosts'], isTrue);
    expect(
      settings['dnsPredefinedRules'],
      unorderedEquals(<String>[
        '223.5.5.5 dns.alidns.com',
        '223.6.6.6 dns.alidns.com',
      ]),
    );
    // Nothing else is projected: the document is the source of truth.
    expect(settings.keys, isNot(contains(dnsDocumentKey)));
  });

  test('the default document is a valid kernel DNS object', () {
    final document = defaultDnsDocument();
    expect(
      document.servers.map((server) => server.tag),
      contains(dnsRemoteTag),
    );
    expect(
      document.servers.map((server) => server.tag),
      contains(dnsDirectTag),
    );
    expect(document.error, isNull);
    final json = document.toJson();
    expect(json['servers'], isA<List<Object?>>());
    expect(json['rules'], isA<List<Object?>>());
    expect(json['final'], dnsDirectTag);
    expect(json.containsKey('servers'), isTrue);
    expect(json.containsKey('dnsDocument'), isFalse);
  });
}
