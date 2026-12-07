// The future-only DNS document: the kernel's own "dns" object, authored in Dart.
//
// Ground truth is the regenerated kernel schema
// (flutter/assets/schema/sing-box.json, `$defs.DNS` / `$defs.DNSServer` /
// `$defs.DNSRule` / `$defs.DNSRuleAction`) for MiChongs sing-box xiaobaf14g.2.
// [dnsOptionKeys], [dnsServerTypes], [dnsRuleActions], [dnsDomainStrategies] and
// [dnsRejectRcodes] are that schema's key sets spelled out so this library stays
// plain Dart; test/dns_document_test.dart asserts they still equal the schema,
// so a kernel change fails a test instead of silently truncating the UI.
//
// There is no compatibility path for the retired raw "dns_object" setting: an
// old value is migrated forward once by [DnsDocument.migrateLegacy] (unknown
// legacy option keys dropped, everything the current surface can hold kept) and
// the legacy key is never read again. A value the migration cannot parse is
// ignored.
//
// The document is stored as one JSON string under the settings-bridge key
// [dnsDocumentKey]. The host keeps keys it does not know in its UI preferences
// document and echoes them back in the settings wire, so the document round trips
// without a second storage. The kernel builder reads its DNS inputs from the
// settings rows it knows; [DnsDocument.kernelSettings] is the one-way projection
// of the document onto those rows, so the running core keeps following the
// document while the builder grows its document input. The projection never
// feeds back: the document is the only source of truth.

import 'dart:convert';

/// The settings-bridge key the document is stored under.
const dnsDocumentKey = 'dnsDocument';

/// The settings-bridge key the retired raw DNS object lived under. Read once, by
/// [DnsDocument.migrateLegacy], and never again.
const dnsLegacyObjectKey = 'dnsObject';

/// The `$defs.DNS` option keys other than `servers` and `rules`, in schema order.
const dnsOptionKeys = <String>[
  'final',
  'reverse_mapping',
  'default_reject_rcode',
  'allow_resolver_discovery',
  'strategy',
  'timeout',
  'disable_cache',
  'disable_expire',
  'round_robin_cache',
  'cache_capacity',
  'min_cache_ttl',
  'max_cache_ttl',
  'optimistic',
  'client_subnet',
  'tcp_concurrent',
];

/// The `$defs.DNSServer` union's `type` constants, in schema order.
const dnsServerTypes = <String>[
  'dhcp',
  'easytier',
  'fakeip',
  'group',
  'h3',
  'hosts',
  'https',
  'local',
  'mdns',
  'openconnect',
  'openvpn',
  'quic',
  'resolved',
  'tailscale',
  'tcp',
  'tls',
  'udp',
];

/// The `$defs.DNSRuleAction` action constants, in schema order.
const dnsRuleActions = <String>[
  'route',
  'evaluate',
  'respond',
  'route-options',
  'reject',
  'predefined',
];

/// The `$defs.DomainStrategy` enum, in schema order.
const dnsDomainStrategies = <String>[
  '',
  'as_is',
  'prefer_ipv4',
  'prefer_ipv6',
  'ipv4_only',
  'ipv6_only',
];

/// The `$defs.DNSRejectRCode` enum; the empty string is the kernel default.
const dnsRejectRcodes = <String>[
  '',
  'NOERROR',
  'FORMERR',
  'SERVFAIL',
  'NXDOMAIN',
  'NOTIMP',
  'NOTIMPL',
  'REFUSED',
  'YXDOMAIN',
  'YXRRSET',
  'NXRRSET',
  'NOTAUTH',
  'NOTZONE',
  'DSOTYPENI',
  'BADSIG',
  'BADKEY',
  'BADTIME',
  'BADMODE',
  'BADNAME',
  'BADALG',
  'BADTRUNC',
  'BADCOOKIE',
];

/// Server types whose dialer needs a `server` address.
const dnsServerAddressTypes = <String>{
  'udp',
  'tcp',
  'tls',
  'https',
  'h3',
  'quic',
};

/// Server types that resolve through another component, and the key naming it.
const dnsServerEndpointKeys = <String, String>{
  'resolved': 'service',
  'tailscale': 'endpoint',
  'easytier': 'endpoint',
  'openvpn': 'endpoint',
  'openconnect': 'endpoint',
};

/// The conventional tags the kernel's structured DNS inputs name. A document
/// that keeps them projects onto `remote_dns` / `direct_dns`.
const dnsRemoteTag = 'dns-remote';
const dnsDirectTag = 'dns-direct';

const _durationPattern = r'^-?(\d+(\.\d+)?(ns|us|µs|μs|ms|s|m|h))+$';

/// Whether [value] is empty or a Go-style duration the kernel accepts.
bool isValidDnsDuration(String value) =>
    value.isEmpty || RegExp(_durationPattern).hasMatch(value.trim());

/// One validation finding. An [error] blocks a save; a warning is advice.
class DnsIssue {
  const DnsIssue(this.message, {this.error = true});

  final String message;
  final bool error;

  @override
  String toString() => message;
}

/// One `dns.servers` entry: `type`, `tag`, and that type's own options.
class DnsServer {
  DnsServer({
    required this.type,
    required this.tag,
    Map<String, Object?>? fields,
  }) : fields = <String, Object?>{...?fields};

  /// Reads one server object; `type` and `tag` are lifted out of [fields].
  factory DnsServer.fromJson(Map<String, Object?> json) {
    final fields = <String, Object?>{};
    for (final entry in json.entries) {
      if (entry.key == 'type' || entry.key == 'tag') continue;
      if (entry.value != null) fields[entry.key] = entry.value;
    }
    return DnsServer(
      type: json['type']?.toString() ?? 'udp',
      tag: json['tag']?.toString() ?? '',
      fields: fields,
    );
  }

  final String type;
  final String tag;
  final Map<String, Object?> fields;

  DnsServer copyWith({
    String? type,
    String? tag,
    Map<String, Object?>? fields,
  }) => DnsServer(
    type: type ?? this.type,
    tag: tag ?? this.tag,
    fields: fields ?? this.fields,
  );

  /// The address a row shows: the server, the endpoint, the group members, or
  /// the FakeIP range.
  String get address {
    final server = fields['server']?.toString() ?? '';
    if (server.isNotEmpty) {
      final port = fields['server_port'];
      return port == null ? server : '$server:$port';
    }
    final endpoint = fields['endpoint'] ?? fields['service'];
    if (endpoint != null) return endpoint.toString();
    final group = fields['servers'];
    if (group is List && group.isNotEmpty) return group.join(', ');
    final range = fields['inet4_range'];
    if (range != null) return range.toString();
    final path = fields['path'];
    if (path != null) return path.toString();
    return '';
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'type': type,
    'tag': tag,
    ...fields,
  };

  List<DnsIssue> validate() {
    final issues = <DnsIssue>[];
    if (tag.trim().isEmpty) {
      issues.add(const DnsIssue('Every DNS server needs a tag.'));
    }
    if (type.trim().isEmpty) {
      issues.add(const DnsIssue('Every DNS server needs a type.'));
    }
    final kind = type.toUpperCase();
    if (dnsServerAddressTypes.contains(type) &&
        (fields['server']?.toString().trim() ?? '').isEmpty) {
      issues.add(DnsIssue('The $kind DNS server needs a server address.'));
    }
    final port = _int(fields['server_port']);
    if (fields['server_port'] != null &&
        (port == null || port < 1 || port > 65535)) {
      issues.add(
        DnsIssue('The $kind DNS server port must be between 1 and 65535.'),
      );
    }
    if (type == 'group' && !_hasValues(fields['servers'])) {
      issues.add(
        const DnsIssue('A group DNS server needs at least one member server.'),
      );
    }
    if (type == 'hosts' &&
        !_hasValues(fields['predefined']) &&
        (fields['path']?.toString() ?? '').isEmpty) {
      issues.add(
        const DnsIssue(
          'A hosts DNS server needs either predefined entries or a file path.',
        ),
      );
    }
    if (type == 'fakeip' && (fields['inet4_range']?.toString() ?? '').isEmpty) {
      issues.add(
        const DnsIssue(
          'A FakeIP DNS server needs an IPv4 range (the kernel default is 198.18.0.0/15).',
          error: false,
        ),
      );
    }
    final endpointKey = dnsServerEndpointKeys[type];
    if (endpointKey != null &&
        (fields[endpointKey]?.toString() ?? '').isEmpty) {
      issues.add(DnsIssue('The $kind DNS server needs a $endpointKey.'));
    }
    return issues;
  }

  static int? _int(Object? value) => switch (value) {
    final int number => number,
    final num number => number.toInt(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  static bool _hasValues(Object? value) => switch (value) {
    final List list => list.isNotEmpty,
    final Map map => map.isNotEmpty,
    null => false,
    _ => value.toString().trim().isNotEmpty,
  };
}

/// One `dns.rules` entry: the match conditions and the action in one map, the
/// shape the kernel decodes.
class DnsRule {
  DnsRule({Map<String, Object?>? fields})
    : fields = <String, Object?>{...?fields};

  factory DnsRule.fromJson(Map<String, Object?> json) => DnsRule(
    fields: <String, Object?>{
      for (final entry in json.entries)
        if (entry.value != null) entry.key: entry.value,
    },
  );

  final Map<String, Object?> fields;

  String get action => fields['action']?.toString() ?? dnsRuleActions.first;

  /// A one-line summary for the rule list: the leading conditions and server.
  String get summary {
    final parts = <String>[];
    for (final key in const <String>[
      'domain',
      'domain_suffix',
      'domain_keyword',
      'domain_regex',
      'query_type',
      'rule_set',
      'ip_cidr',
      'clash_mode',
      'source_ip_cidr',
      'protocol',
      'network',
    ]) {
      final value = fields[key];
      if (value == null) continue;
      final text = value is List ? value.take(2).join(', ') : value.toString();
      if (text.isEmpty) continue;
      parts.add('$key: $text');
      if (parts.length == 2) break;
    }
    final server = fields['server']?.toString() ?? '';
    if (parts.isEmpty) return server.isEmpty ? 'Any query' : server;
    return parts.join('  ');
  }

  Map<String, Object?> toJson() => <String, Object?>{...fields};

  DnsRule copyWith(Map<String, Object?> next) => DnsRule(fields: next);

  List<DnsIssue> validate(Set<String> tags) {
    final issues = <DnsIssue>[];
    if (action.trim().isEmpty) {
      issues.add(const DnsIssue('Every DNS rule needs an action.'));
    }
    const serverless = <String>{
      'reject',
      'respond',
      'predefined',
      'route-options',
    };
    final server = fields['server']?.toString() ?? '';
    final tag = fields['tag']?.toString() ?? '';
    if (!serverless.contains(action) && server.isEmpty && tag.isEmpty) {
      issues.add(DnsIssue('A $action rule needs the server it applies to.'));
    }
    if (server.isNotEmpty && !tags.contains(server)) {
      issues.add(
        DnsIssue(
          'The rule names "$server", which is not a configured DNS server.',
        ),
      );
    }
    final ttl = fields['rewrite_ttl'];
    if (ttl != null) {
      final value = ttl is int ? ttl : int.tryParse(ttl.toString());
      if (value == null || value < 0) {
        issues.add(
          const DnsIssue(
            'The rewritten TTL must be a non-negative number of seconds.',
          ),
        );
      }
    }
    return issues;
  }
}

/// The whole `dns` object: servers, rules, and the keys of [dnsOptionKeys].
class DnsDocument {
  DnsDocument({
    List<DnsServer>? servers,
    List<DnsRule>? rules,
    Map<String, Object?>? options,
  }) : servers = servers ?? <DnsServer>[],
       rules = rules ?? <DnsRule>[],
       options = <String, Object?>{...?options};

  /// Reads a kernel DNS object. Keys this build does not know survive in
  /// [options], so a document written by a newer build is not truncated here.
  factory DnsDocument.fromJson(Map<String, Object?> json) {
    final servers = <DnsServer>[];
    final rules = <DnsRule>[];
    final options = <String, Object?>{};
    for (final entry in json.entries) {
      switch (entry.key) {
        case 'servers':
          for (final server in _objects(entry.value)) {
            servers.add(DnsServer.fromJson(server));
          }
        case 'rules':
          for (final rule in _objects(entry.value)) {
            rules.add(DnsRule.fromJson(rule));
          }
        case final String key:
          if (entry.value != null) options[key] = entry.value;
      }
    }
    return DnsDocument(servers: servers, rules: rules, options: options);
  }

  static Iterable<Map<String, Object?>> _objects(Object? value) sync* {
    if (value is! List) return;
    for (final item in value) {
      if (item is Map) yield Map<String, Object?>.from(item);
    }
  }

  final List<DnsServer> servers;
  final List<DnsRule> rules;
  final Map<String, Object?> options;

  /// The tags configured here, in order.
  Set<String> get tags => <String>{for (final server in servers) server.tag};

  /// The kernel's `dns` object.
  Map<String, Object?> toJson() => <String, Object?>{
    'servers': <Object?>[for (final server in servers) server.toJson()],
    'rules': <Object?>[for (final rule in rules) rule.toJson()],
    ...options,
  };

  /// The document as the settings row stores it.
  String toSettingValue() => jsonEncode(toJson());

  /// A deep-enough copy: the lists and the option map are new, and every
  /// server and rule gets its own field map, so an edit never mutates the one
  /// the page holds.
  DnsDocument copy() => DnsDocument(
    servers: <DnsServer>[
      for (final server in servers)
        server.copyWith(fields: <String, Object?>{...server.fields}),
    ],
    rules: <DnsRule>[
      for (final rule in rules)
        rule.copyWith(<String, Object?>{...rule.fields}),
    ],
    options: <String, Object?>{...options},
  );

  /// A one-time forward migration of the retired raw `dns_object` value.
  ///
  /// Answers null for an absent or unparseable value: an old object this build
  /// cannot read is ignored rather than half-imported. Legacy objects carried
  /// option keys the current kernel has dropped (`independent_cache` and its
  /// generation); those are filtered out, everything the current surface can
  /// hold is kept.
  static DnsDocument? migrateLegacy(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    if (decoded is! Map) return null;
    final document = DnsDocument.fromJson(Map<String, Object?>.from(decoded));
    document.options.removeWhere((key, _) => !dnsOptionKeys.contains(key));
    return document;
  }

  // ------------------------------------------------------------------ options

  String get finalServer => options['final']?.toString() ?? '';
  String get strategy => options['strategy']?.toString() ?? '';
  String get timeout => options['timeout']?.toString() ?? '';
  String get defaultRejectRcode =>
      options['default_reject_rcode']?.toString() ?? '';
  String get clientSubnet => options['client_subnet']?.toString() ?? '';
  int? get cacheCapacity => _int(options['cache_capacity']);
  int? get minCacheTtl => _int(options['min_cache_ttl']);
  int? get maxCacheTtl => _int(options['max_cache_ttl']);
  bool get disableCache => options['disable_cache'] == true;
  bool get disableExpire => options['disable_expire'] == true;
  bool get roundRobinCache => options['round_robin_cache'] == true;
  bool get reverseMapping => options['reverse_mapping'] == true;
  bool get allowResolverDiscovery =>
      options['allow_resolver_discovery'] == true;
  bool get tcpConcurrent => options['tcp_concurrent'] == true;

  /// `optimistic` is a boolean or `{enabled, timeout}`; both spellings read alike.
  bool get optimisticEnabled => switch (options['optimistic']) {
    true => true,
    final Map value => value['enabled'] == true,
    _ => false,
  };

  String get optimisticTimeout => switch (options['optimistic']) {
    final Map value => value['timeout']?.toString() ?? '',
    _ => '',
  };

  /// Writes `optimistic` in the object spelling the kernel reads when a timeout
  /// is set, and as the plain boolean otherwise.
  void setOptimistic({required bool enabled, String timeout = ''}) {
    if (!enabled) {
      options.remove('optimistic');
      return;
    }
    options['optimistic'] = timeout.trim().isEmpty
        ? true
        : <String, Object?>{'enabled': true, 'timeout': timeout.trim()};
  }

  static int? _int(Object? value) => switch (value) {
    final int number => number,
    final num number => number.toInt(),
    final String text => int.tryParse(text.trim()),
    _ => null,
  };

  // --------------------------------------------------------------- validation

  List<DnsIssue> validate() {
    final configured = tags;
    final issues = <DnsIssue>[];
    final seen = <String>{};
    for (final server in servers) {
      issues.addAll(server.validate());
      if (server.tag.isNotEmpty && !seen.add(server.tag)) {
        issues.add(
          DnsIssue('The server tag "$server.tag" is used more than once.'),
        );
      }
    }
    for (final rule in rules) {
      issues.addAll(rule.validate(configured));
    }
    if (finalServer.isNotEmpty && !configured.contains(finalServer)) {
      issues.add(
        DnsIssue(
          'The default server "$finalServer" is not a configured DNS server.',
        ),
      );
    }
    if (!dnsDomainStrategies.contains(strategy)) {
      issues.add(DnsIssue('"$strategy" is not a kernel domain strategy.'));
    }
    if (!isValidDnsDuration(timeout)) {
      issues.add(
        DnsIssue('"$timeout" is not a kernel duration (2s, 500ms, 1m30s).'),
      );
    }
    if (!isValidDnsDuration(optimisticTimeout)) {
      issues.add(
        DnsIssue(
          '"$optimisticTimeout" is not a kernel duration (2s, 500ms, 1m30s).',
        ),
      );
    }
    for (final entry in <String, int?>{
      'cache_capacity': cacheCapacity,
      'min_cache_ttl': minCacheTtl,
      'max_cache_ttl': maxCacheTtl,
    }.entries) {
      final value = entry.value;
      if (value != null && value < 0) {
        issues.add(DnsIssue('"${entry.key}" cannot be negative.'));
      }
    }
    return issues;
  }

  /// The first blocking finding, or null when the document can be saved.
  String? get error {
    for (final issue in validate()) {
      if (issue.error) return issue.message;
    }
    return null;
  }

  // --------------------------------------------------------------- projection

  /// The kernel's current structured DNS settings, derived from the document.
  ///
  /// The kernel builder still composes `dns` from these rows, so a document edit
  /// keeps the running core in step. Only values the document states are
  /// emitted, and only the two conventional tags ([dnsRemoteTag] /
  /// [dnsDirectTag]) can project: a server tagged otherwise stays in the
  /// document alone. This is a projection, never a read path.
  Map<String, Object?> kernelSettings() {
    final settings = <String, Object?>{};
    final remote = _find(dnsRemoteTag);
    if (remote != null) settings['remoteDns'] = _serverUri(remote);
    final direct = _find(dnsDirectTag);
    if (direct != null) settings['directDns'] = _serverUri(direct);
    final finalTag = finalServer;
    if (finalTag == dnsRemoteTag) {
      settings['dnsFinalOut'] = 'remote';
    } else if (finalTag == dnsDirectTag || finalTag == 'local') {
      settings['dnsFinalOut'] = 'direct';
    }
    final capacity = cacheCapacity;
    if (capacity != null) settings['dnsCacheCapacity'] = capacity;
    if (timeout.isNotEmpty) settings['dnsQueryTimeout'] = timeout;
    settings['dnsDisableCache'] = disableCache;
    settings['dnsDisableExpire'] = disableExpire;
    settings['dnsReverseMapping'] = reverseMapping;
    settings['dnsOptimistic'] = optimisticEnabled;
    settings['dnsOptimisticTimeout'] = optimisticEnabled
        ? optimisticTimeout
        : '';
    settings['fakeDns'] = servers.any((server) => server.type == 'fakeip');
    DnsServer? hosts;
    for (final server in servers) {
      if (server.type == 'hosts') {
        hosts = server;
        break;
      }
    }
    settings['dnsUseHosts'] = hosts != null;
    final predefined = hosts?.fields['predefined'];
    if (predefined is Map && predefined.isNotEmpty) {
      settings['dnsPredefinedEnable'] = true;
      settings['dnsPredefinedRules'] = <String>[
        for (final entry in predefined.entries)
          for (final address in _strings(entry.value)) '$address ${entry.key}',
      ];
    }
    return settings;
  }

  DnsServer? _find(String tag) {
    for (final server in servers) {
      if (server.tag == tag) return server;
    }
    return null;
  }

  static List<String> _strings(Object? value) => switch (value) {
    final List list => <String>[for (final item in list) item.toString()],
    null => const <String>[],
    _ => <String>[value.toString()],
  };

  /// The URI spelling the kernel's `remote_dns` / `direct_dns` rows take.
  static String _serverUri(DnsServer server) {
    final host = server.fields['server']?.toString() ?? '';
    final port = server.fields['server_port'];
    final address = port == null ? host : '$host:$port';
    switch (server.type) {
      case 'https':
        final path = server.fields['path']?.toString() ?? '';
        final suffix = path.isEmpty ? '/dns-query' : path;
        return 'https://$address$suffix';
      case 'h3':
        return 'h3://$address';
      case 'quic':
        return 'quic://$address';
      case 'tls':
        return 'tls://$address';
      case 'tcp':
        return 'tcp://$address';
      case 'udp':
        return port == null ? host : 'udp://$address';
      case 'local':
        return 'local';
      default:
        return host;
    }
  }
}

/// The document a fresh install starts from: the two conventional servers, FakeIP
/// and the local resolver, with the kernel's default final and cache rows.
DnsDocument defaultDnsDocument() => DnsDocument(
  servers: <DnsServer>[
    DnsServer(
      type: 'https',
      tag: dnsRemoteTag,
      fields: <String, Object?>{'server': 'dns.google', 'detour': 'proxy'},
    ),
    DnsServer(
      type: 'https',
      tag: dnsDirectTag,
      fields: <String, Object?>{'server': 'dns.alidns.com'},
    ),
    DnsServer(type: 'local', tag: 'local'),
    DnsServer(
      type: 'fakeip',
      tag: 'fakeip',
      fields: <String, Object?>{'inet4_range': '198.18.0.0/15'},
    ),
  ],
  rules: <DnsRule>[
    DnsRule(
      fields: <String, Object?>{
        'query_type': <String>['A', 'AAAA'],
        'action': 'route',
        'server': 'fakeip',
      },
    ),
  ],
  options: <String, Object?>{
    'final': dnsDirectTag,
    'strategy': '',
    'timeout': '2s',
    'cache_capacity': 4096,
    'optimistic': false,
    'reverse_mapping': false,
    'disable_cache': false,
    'disable_expire': false,
  },
);
