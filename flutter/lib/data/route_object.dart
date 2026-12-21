// The native sing-box route document (t10).
//
// The Routing screen edits one `route` object exactly as the kernel receives
// it: rule_set providers (inline / local / remote), native rules with every
// route action and condition, `final`, `default_domain_resolver` and
// `default_domain_match_strategy`. There is no Throne rule-row format and no
// legacy alias here: the editor never reads or writes `domain_json`-style
// columns, `sniffer` spellings or `geoip`/`geosite` conditions.
//
// The helpers in this file are pure so the editor's validation and the summary
// text can be tested without a widget tree.

import '../box_types.dart' show Json;

/// Top-level keys the app writes. Anything else is refused by the kernel too.
const routeObjectKeys = <String>{
  'rules',
  'rule_set',
  'final',
  'default_domain_resolver',
  'default_domain_match_strategy',
};

/// Retired geo conditions: geo and ASN data is used through rule_set providers.
const routeLegacyKeys = <String>{
  'geoip',
  'geosite',
  'source_geoip',
  'rule_set_ipcidr_match_source',
};

/// Every route action the pinned core accepts, in the kernel's enum order.
const routeActions = <String>[
  'route',
  'route-options',
  'bypass',
  'reject',
  'hijack-dns',
  'sniff',
  'sniff-override-destination',
  'resolve',
];

/// One editable condition: the wire key, the English label key and the
/// per-value hint.
class RouteConditionField {
  const RouteConditionField(this.key, this.label, this.hint);

  final String key;
  final String label;
  final String hint;
}

/// The list-valued match conditions shown on the rule form.
/// The conditions Throne's rule screen shows in its Match group, in its order.
/// Everything else in the catalogs belongs under Advanced. One list drives both
/// sides, so adding a condition to the group is a single edit.
const routeMatchConditionKeys = <String>[
  'domain_suffix',
  'domain',
  'ip_cidr',
  'package_name',
  'network_type',
];

const routeListConditions = <RouteConditionField>[
  // The kernel reads network_type as a list of interface types
  // (constant/network.go: wifi, cellular, ethernet, other). It was preserved on
  // save but had no row, so the condition was unreachable from the editor.
  RouteConditionField(
    'network_type',
    'Network type',
    'One per line: wifi, cellular, ethernet, other.',
  ),
  RouteConditionField(
    'domain',
    'Domain',
    'One domain per line; only that exact host matches.',
  ),
  RouteConditionField(
    'domain_suffix',
    'Domain suffix',
    'One suffix per line; google.com matches google.com and its subdomains.',
  ),
  RouteConditionField(
    'domain_keyword',
    'Domain keyword',
    'One keyword per line; the host has to contain it.',
  ),
  RouteConditionField(
    'domain_regex',
    'Domain regex',
    'One Go regular expression per line, matched against the host.',
  ),
  RouteConditionField(
    'ip_cidr',
    'IP CIDR',
    'One CIDR per line, for example 10.0.0.0/8 or 2001:db8::/32.',
  ),
  RouteConditionField(
    'source_ip_cidr',
    'Source IP CIDR',
    'One CIDR per line; the connection\'s own address has to fall inside it.',
  ),
  RouteConditionField('port', 'Port', 'One port per line.'),
  RouteConditionField(
    'port_range',
    'Port range',
    'One range per line, for example 1000:2000.',
  ),
  RouteConditionField(
    'source_port',
    'Source port',
    'One port per line; the connection\'s own source port.',
  ),
  RouteConditionField(
    'source_port_range',
    'Source port range',
    'One range per line, for example 1000:2000.',
  ),
  RouteConditionField('inbound', 'Inbound', 'One inbound tag per line.'),
  RouteConditionField(
    'package_name',
    'Apps',
    'One Android package per line, for example com.example.app.',
  ),
  RouteConditionField(
    'package_name_regex',
    'Package name regex',
    'One regular expression per line, matched against the package name.',
  ),
  RouteConditionField(
    'process_name',
    'Process name',
    'One process name per line.',
  ),
  RouteConditionField(
    'process_path',
    'Process path',
    'One absolute process path per line.',
  ),
  RouteConditionField(
    'process_path_regex',
    'Process path regex',
    'One Go regular expression per line, matched against the path.',
  ),
  RouteConditionField(
    'auth_user',
    'Auth user',
    'One inbound authentication user per line.',
  ),
  RouteConditionField('client', 'Client', 'One client identifier per line.'),
  RouteConditionField('user', 'User', 'One resolved user name per line.'),
  RouteConditionField('user_id', 'User ID', 'One numeric user id per line.'),
  RouteConditionField(
    'source_mac_address',
    'Source MAC address',
    'One MAC address per line.',
  ),
  RouteConditionField(
    'source_hostname',
    'Source hostname',
    'One hostname per line.',
  ),
  RouteConditionField(
    'preferred_by',
    'Preferred by',
    'One preferred-network tag per line.',
  ),
  RouteConditionField(
    'wifi_ssid',
    'WiFi network name',
    'One network name per line.',
  ),
  RouteConditionField(
    'wifi_bssid',
    'WiFi access point',
    'One access point address per line.',
  ),
];

const routeEnumConditions = <String, List<String>>{
  'network': ['', 'tcp', 'udp', 'icmp'],
  'protocol': [
    '',
    'http',
    'tls',
    'quic',
    'stun',
    'dns',
    'bittorrent',
    'dtls',
    'ssh',
    'rdp',
    'ntp',
  ],
  'ip_version': ['', '4', '6'],
  'domain_match_strategy': ['', 'as_is', 'prefer_fqdn', 'prefer_sniffhost'],
};

const routeBoolConditions = <String>[
  'ip_is_private',
  'source_ip_is_private',
  'network_is_expensive',
  'network_is_constrained',
  'rule_set_ip_cidr_match_source',
  'invert',
];

const routeRejectMethods = <String>['default', 'drop', 'reply'];
const routeStrategies = <String>[
  '',
  'ipv4_only',
  'ipv6_only',
  'prefer_ipv4',
  'prefer_ipv6',
];
const routeNetworkStrategies = <String>['', 'default', 'hybrid', 'fallback'];
const routeInterfaceTypes = <String>['wifi', 'cellular', 'ethernet', 'other'];
const routeFallbackDelays = <String>[
  '',
  '50ms',
  '100ms',
  '200ms',
  '300ms',
  '500ms',
  '1s',
];
const routeSniffers = <String>[
  'tls',
  'http',
  'quic',
  'dns',
  'stun',
  'bittorrent',
  'dtls',
  'ssh',
  'rdp',
  'ntp',
];
const routeTlsSpoofMethods = <String>[
  'wrong-sequence',
  'wrong-checksum',
  'wrong-ack',
  'wrong-md5',
  'wrong-timestamp',
];
const routeRuleSetTypes = <String>['inline', 'local', 'remote'];
const routeRuleSetFormats = <String>['', 'source', 'binary'];

/// DNS server tags the generated config always carries. The default resolver may
/// name any of them; a custom tag stays selectable through the free-text field.
///
/// This list used to carry `udp-dns`, `local`, `fakeip` and `hosts` as well, and
/// none of them is a tag the Go builder emits (config_build_outbound.go
/// tagDNSRemote / tagDNSDirect / tagDNSLocal / tagDNSBootstrap / tagDNSFake /
/// tagDNSHosts). Picking one wrote a resolver with a dangling `dns_server`
/// reference, which the kernel refuses for the whole config. `dns-hosts`,
/// `dns-fake` and `dns-bootstrap` exist only under a setting (DNSUseHosts,
/// FakeDNS, a name-addressed dns-local), so they are not offered either: a
/// resolver naming one of those is just as dangling while the setting is off.
/// The free-text field still accepts them for a user who knows the setting is on.
const routeDnsServerTags = <String>['dns-direct', 'dns-remote', 'dns-local'];

/// The stable outbound tag of one profile. The kernel's route outbound is
/// emitted under this tag, so a saved rule survives a rebuild.
String routeProfileTag(int id) => 'route-$id';

/// The profile id behind a `route-<id>` tag, or null for a fixed/unknown tag.
int? routeProfileID(String tag) {
  if (!tag.startsWith('route-')) return null;
  final id = int.tryParse(tag.substring('route-'.length));
  return id != null && id > 0 ? id : null;
}

List<Json> routeRules(Json route) {
  final raw = route['rules'];
  if (raw is! List) return <Json>[];
  return [
    for (final item in raw)
      if (item is Map) Json.from(item.cast<String, dynamic>()),
  ];
}

List<Json> routeRuleSets(Json route) {
  final raw = route['rule_set'];
  if (raw is! List) return <Json>[];
  return [
    for (final item in raw)
      if (item is Map) Json.from(item.cast<String, dynamic>()),
  ];
}

List<String> routeRuleSetUse(Json rule) {
  final raw = rule['rule_set'];
  if (raw is String) return raw.trim().isEmpty ? <String>[] : <String>[raw];
  if (raw is List) {
    return <String>[
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item,
    ];
  }
  return <String>[];
}

List<String> routeProviderTags(Json provider) {
  final raw = provider['tag'];
  if (raw is String) return raw.trim().isEmpty ? <String>[] : <String>[raw];
  if (raw is List) {
    return <String>[
      for (final item in raw)
        if (item is String && item.trim().isNotEmpty) item,
    ];
  }
  return <String>[];
}

String routeProviderType(Json provider) {
  final type = provider['type']?.toString().trim() ?? '';
  return type.isEmpty ? 'inline' : type;
}

String routeProviderTagLabel(Json provider) {
  final tags = routeProviderTags(provider);
  return tags.isEmpty ? '(untagged)' : tags.first;
}

String routeProviderDetail(Json provider) {
  final type = routeProviderType(provider);
  switch (type) {
    case 'remote':
      final format = (provider['format']?.toString().trim() ?? '');
      final url = provider['url']?.toString().trim() ?? '';
      return [
        type,
        if (format.isNotEmpty) format,
        url,
      ].where((p) => p.isNotEmpty).join(' · ');
    case 'local':
      final format = (provider['format']?.toString().trim() ?? '');
      final path = provider['path']?.toString().trim() ?? '';
      return [
        type,
        if (format.isNotEmpty) format,
        path,
      ].where((p) => p.isNotEmpty).join(' · ');
    default:
      final rules = provider['rules'];
      final count = rules is List ? rules.length : 0;
      return 'inline · $count rule${count == 1 ? '' : 's'}';
  }
}

String routeRuleAction(Json rule) {
  final action = rule['action']?.toString().trim() ?? '';
  return action.isEmpty ? 'route' : action;
}

String routeRuleName(Json rule, int index) {
  final name = rule['name']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  final domain = routeList(rule, 'domain_suffix').isNotEmpty
      ? routeList(rule, 'domain_suffix').first
      : routeList(rule, 'domain').isNotEmpty
      ? routeList(rule, 'domain').first
      : routeRuleSetUse(rule).isNotEmpty
      ? routeRuleSetUse(rule).first
      : '';
  if (domain.isNotEmpty) return domain;
  return '#${index + 1}';
}

List<String> routeList(Json rule, String key) {
  final raw = rule[key];
  if (raw is String) return raw.trim().isEmpty ? <String>[] : <String>[raw];
  if (raw is List) {
    return <String>[
      for (final item in raw)
        if (item != null && item.toString().trim().isNotEmpty) item.toString(),
    ];
  }
  return <String>[];
}

/// The one-line effect text of a rule, in the kernel's own tokens.
String routeRuleActionText(Json rule) {
  final action = routeRuleAction(rule);
  switch (action) {
    case 'route':
    case 'bypass':
      return '$action \u2192 ${rule['outbound']?.toString() ?? ''}';
    case 'reject':
      final method = rule['method']?.toString().trim() ?? '';
      return method.isEmpty ? action : '$action ($method)';
    case 'resolve':
      final strategy = rule['strategy']?.toString().trim() ?? '';
      return strategy.isEmpty ? action : '$action ($strategy)';
    case 'sniff':
      final sniffers = routeList(rule, 'sniffer');
      return sniffers.isEmpty ? action : '$action (${sniffers.join('/')})';
    default:
      return action;
  }
}

/// A compact condition summary for the list row.
String routeRuleConditionsText(Json rule) {
  final parts = <String>[];
  for (final field in routeListConditions) {
    final values = routeList(rule, field.key);
    if (values.isEmpty) continue;
    parts.add(
      '${field.key}: ${values.first}${values.length > 1 ? ' +${values.length - 1}' : ''}',
    );
  }
  final ruleSets = routeRuleSetUse(rule);
  if (ruleSets.isNotEmpty) {
    parts.add(
      'rule_set: ${ruleSets.first}${ruleSets.length > 1 ? ' +${ruleSets.length - 1}' : ''}',
    );
  }
  for (final entry in routeEnumConditions.entries) {
    final value = rule[entry.key]?.toString().trim() ?? '';
    if (value.isNotEmpty) parts.add('${entry.key}: $value');
  }
  for (final key in routeBoolConditions) {
    if (rule[key] == true) parts.add(key);
  }
  if (parts.isEmpty) return 'catch-all';
  return parts.join(' · ');
}

/// A new rule with the kernel's default action.
Json routeNewRule() => <String, dynamic>{'action': 'route'};

/// A new provider: remote is the common case and starts with a format the
/// kernel recognises.
Json routeNewProvider() => <String, dynamic>{
  'type': 'remote',
  'tag': '',
  'format': 'binary',
  'url': '',
};

/// The first problem in one route object, or null when it is saveable. The
/// kernel validates the final document again; this is the form's own gate so a
/// typo is reported on the field that carries it.
String? validateRouteObject(Json route, {Set<String> catalog = const {}}) {
  for (final key in route.keys) {
    if (!routeObjectKeys.contains(key)) {
      return 'Unsupported route field: $key';
    }
  }
  final legacy = routeLegacyField(route);
  if (legacy != null) {
    return 'Retired geo condition $legacy: use a rule_set provider instead';
  }
  final tags = <String>{};
  final providers = routeRuleSets(route);
  for (var index = 0; index < providers.length; index++) {
    final problem = validateProvider(providers[index], index);
    if (problem != null) return problem;
    final providerTags = routeProviderTags(providers[index]);
    final tag = providerTags.isEmpty ? null : providerTags.first;
    if (tag == null) return 'Rule set provider #${index + 1} needs a tag';
    if (!tags.add(tag)) return 'Duplicate rule set tag: $tag';
  }
  // Go derives missing catalog providers at save time. A local declaration can
  // override one, but duplicate declarations above must still be rejected.
  tags.addAll(catalog);
  final rules = routeRules(route);
  for (var index = 0; index < rules.length; index++) {
    final problem = validateRule(rules[index], tags, index);
    if (problem != null) return problem;
  }
  final finalTag = route['final']?.toString().trim() ?? '';
  if (finalTag.isEmpty) return 'Choose the final outbound';
  final resolver = route['default_domain_resolver'];
  if (resolver is String && resolver.trim().isEmpty) {
    return 'Choose the default domain resolver';
  }
  if (resolver is Map &&
      (resolver['server']?.toString().trim() ?? '').isEmpty) {
    return 'Choose the default domain resolver server';
  }
  return null;
}

String? routeLegacyField(Object? value, [String path = '']) {
  if (value is Map) {
    for (final entry in value.entries) {
      if (routeLegacyKeys.contains(entry.key)) return '"${entry.key}"';
      final nested = routeLegacyField(entry.value, '$path.${entry.key}');
      if (nested != null) return nested;
    }
  } else if (value is List) {
    for (final item in value) {
      final nested = routeLegacyField(item, path);
      if (nested != null) return nested;
    }
  }
  return null;
}

String? validateProvider(Json provider, int index) {
  final tags = routeProviderTags(provider);
  if (tags.isEmpty) return 'Rule set provider #${index + 1} needs a tag';
  final type = routeProviderType(provider);
  if (!routeRuleSetTypes.contains(type)) {
    return 'Rule set ${tags.first}: unknown type $type';
  }
  final format = provider['format']?.toString().trim() ?? '';
  if (format.isNotEmpty && !routeRuleSetFormats.contains(format)) {
    return 'Rule set ${tags.first}: unknown format $format';
  }
  switch (type) {
    case 'remote':
      final url = provider['url']?.toString().trim() ?? '';
      if (url.isEmpty) return 'Rule set ${tags.first} needs a URL';
      final uri = Uri.tryParse(url);
      if (uri == null ||
          (uri.scheme != 'http' && uri.scheme != 'https') ||
          uri.host.isEmpty) {
        return 'Rule set ${tags.first}: the URL must be http(s)';
      }
    case 'local':
      if ((provider['path']?.toString().trim() ?? '').isEmpty) {
        return 'Rule set ${tags.first} needs a path';
      }
    case 'inline':
      final raw = provider['rules'];
      if (raw is! List || raw.isEmpty) {
        return 'Rule set ${tags.first} needs at least one rule';
      }
      for (var index = 0; index < raw.length; index++) {
        final item = raw[index];
        if (item is! Map) {
          return 'Rule set ${tags.first}: inline rule is not an object';
        }
        final problem = validateRule(
          Json.from(item.cast<String, dynamic>()),
          const <String>{},
          index,
          nested: true,
        );
        if (problem != null) return 'Rule set ${tags.first}: $problem';
      }
  }
  return null;
}

/// The tags the rule-set picker offers: the table's own providers first, then
/// the whole bett-rules catalog, then anything already chosen that neither knows.
/// Offering only the declared providers hid the catalog; dropping the unknown
/// selected ones made a rule look like it had no selection.
List<String> routeRuleSetPickerValues({
  required List<String> declared,
  required Set<String> catalog,
  required List<String> selected,
}) {
  final seen = <String>{};
  final values = <String>[];
  void add(String tag) {
    if (tag.isNotEmpty && seen.add(tag)) values.add(tag);
  }

  declared.forEach(add);
  catalog.forEach(add);
  selected.forEach(add);
  return values;
}

String? validateRule(
  Json rule,
  Set<String> providers,
  int index, {
  bool nested = false,
}) {
  final action = routeRuleAction(rule);
  // A nested (headless) rule is match-only: the kernel refuses an action there,
  // so the form must not demand an outbound for it either.
  if (!nested && !routeActions.contains(action)) {
    return 'Rule #${index + 1}: unknown action $action';
  }
  if (!nested && (action == 'route' || action == 'bypass')) {
    if ((rule['outbound']?.toString().trim() ?? '').isEmpty) {
      return 'Rule #${index + 1}: choose the outbound';
    }
  }
  if (!nested && action == 'reject') {
    final method = rule['method']?.toString().trim() ?? '';
    if (method.isNotEmpty && !routeRejectMethods.contains(method)) {
      return 'Rule #${index + 1}: unknown reject method $method';
    }
    if (method == 'drop' && rule['no_drop'] == true) {
      return 'Rule #${index + 1}: no_drop cannot be used with method=drop';
    }
  }
  if (!nested && action == 'route-options' && !routeHasOption(rule)) {
    return 'Rule #${index + 1}: a route-options rule needs at least one option';
  }
  if (!nested &&
      (action == 'route' || action == 'route-options' || action == 'bypass')) {
    if (rule['tls_fragment'] == true && rule['tls_record_fragment'] == true) {
      return 'Rule #${index + 1}: tls_fragment and tls_record_fragment are mutually exclusive';
    }
  }
  if (!nested && action == 'resolve') {
    final strategy = rule['strategy']?.toString().trim() ?? '';
    if (strategy.isNotEmpty && !routeStrategies.contains(strategy)) {
      return 'Rule #${index + 1}: unknown strategy $strategy';
    }
  }
  for (final tag in routeRuleSetUse(rule)) {
    if (!providers.contains(tag)) {
      return 'Rule #${index + 1}: undefined rule set $tag';
    }
  }
  final logical = rule['type']?.toString() == 'logical';
  if (logical) {
    final mode = rule['mode']?.toString().trim() ?? '';
    if (mode != 'and' && mode != 'or') {
      return 'Rule #${index + 1}: logical mode must be and/or';
    }
    final nested = rule['rules'];
    if (nested is! List || nested.isEmpty) {
      return 'Rule #${index + 1}: a logical rule needs nested rules';
    }
    for (var nestedIndex = 0; nestedIndex < nested.length; nestedIndex++) {
      final item = nested[nestedIndex];
      if (item is! Map) {
        return 'Rule #${index + 1}: nested rule is not an object';
      }
      final problem = validateRule(
        Json.from(item.cast<String, dynamic>()),
        providers,
        index,
        nested: true,
      );
      if (problem != null) return problem;
    }
  }
  return null;
}

bool routeHasOption(Json rule) {
  const keys = <String>[
    'override_address',
    'override_port',
    'network_strategy',
    'fallback_delay',
    'udp_disable_domain_unmapping',
    'udp_connect',
    'udp_timeout',
    'tls_fragment',
    'tls_fragment_fallback_delay',
    'tls_record_fragment',
    'tls_spoof',
    'tls_spoof_method',
  ];
  return keys.any(
    (key) => rule[key] != null && rule[key] != false && rule[key] != '',
  );
}

/// Normalises the outbound tag choices for a profile list: proxy and direct
/// first, then every fixed node under its stable `route-<id>` tag.
List<(String, String)> routeOutboundChoices(List<Json> nodes) {
  final choices = <(String, String)>[('Proxy', 'proxy'), ('Direct', 'direct')];
  for (final node in nodes) {
    final id = (node['id'] as num?)?.toInt() ?? 0;
    final tag = node['tag']?.toString().trim() ?? '';
    if (id > 0 && tag.isNotEmpty) {
      choices.add(('$tag (#$id)', routeProfileTag(id)));
    }
  }
  return choices;
}

/// Reads the default domain resolver as a `(server, strategy)` pair; the kernel
/// accepts either the bare server string or an object.
(String, String) routeDefaultResolver(Json route) {
  final value = route['default_domain_resolver'];
  if (value is String) return (value.trim(), '');
  if (value is Map) {
    return (
      value['server']?.toString().trim() ?? '',
      value['strategy']?.toString().trim() ?? '',
    );
  }
  return ('', '');
}

Json routeDefaultResolverObject(String server, String strategy) {
  if (strategy.isEmpty) return <String, dynamic>{'server': server};
  return <String, dynamic>{'server': server, 'strategy': strategy};
}
