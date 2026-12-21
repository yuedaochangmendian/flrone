import 'dart:convert' as convert;

import 'package:flutter/services.dart';

import '../widgets.dart';
import '../components/form.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';

/// The typed protocol forms: one schema per protocol, fields at sing-box JSON paths, rendered by a
/// generic engine and saved through the `nodeCreate`/`nodeUpdate` platform duty (the Go stored
/// normalizer/validator is the save gate). Blocks mirror the stored document's shared blocks:
/// tls, transport and quic.
///
/// Synthetic keys (`__state`, `__must`) carry menu state the JSON has no room for; they are stripped
/// before the document is saved.
class ProtocolFormPage extends ConsumerStatefulWidget {
  const ProtocolFormPage({super.key, required this.id, this.draft});
  final int id;
  final Json? draft;
  @override
  ConsumerState<ProtocolFormPage> createState() => _ProtocolFormPageState();
}

class _ProtocolFormPageState extends ConsumerState<ProtocolFormPage> {
  Json? _root;
  String? _error;
  bool _loading = true, _saving = false, _attempted = false;
  // The sheet's dismiss guard asks before discarding edits.
  bool _dirty = false;
  late final TextEditingController _name = TextEditingController();
  final _controllers = <String, TextEditingController>{};
  // Row-level parse errors for the json / headers / intlist inputs (path -> message).
  final _rowErrors = <String, String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  TextEditingController _controller(String path, {required String text}) {
    final controller = _controllers.putIfAbsent(
      path,
      () => TextEditingController(text: text),
    );
    return controller;
  }

  @override
  void dispose() {
    _name.dispose();
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  bool get _draft => widget.draft != null;

  Future<void> _load() async {
    setState(() {
      _error = null;
      _loading = true;
    });
    try {
      final data = _draft
          ? json(widget.draft!)
          : json(await ref.read(boxControllerProvider).nodeConfig(widget.id));
      if (!mounted) return;
      _name.text = data['name']?.toString() ?? '';
      for (final controller in _controllers.values) {
        controller.dispose();
      }
      _controllers.clear();
      _rowErrors.clear();
      final decoded = convert.jsonDecode(data['json']?.toString() ?? '{}');
      final document = json(decoded);
      // The stored type carries the Hysteria version; protocol_version is only
      // the form's selector. Seed it so a document without the key still shows
      // its credential rows, and save converts it back to `type`.
      final hysteriaType = document['type']?.toString();
      if ((hysteriaType == 'hysteria' || hysteriaType == 'hysteria2') &&
          (document['protocol_version'] == null ||
              document['protocol_version'].toString().isEmpty)) {
        document['protocol_version'] = hysteriaType == 'hysteria2' ? '2' : '1';
      }
      setState(() {
        _root = document;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = BoxController.describe(error);
          _loading = false;
        });
      }
    }
  }

  String get _type => _root?['type']?.toString() ?? '';

  /// Inbound nodes carry the listen side instead of the outbound server side; the shared
  /// vless form then edits `decryption` where an outbound edits `encryption`.
  bool get _inbound => _get('listen') != null || _get('listen_port') != null;

  /// A draft opened for review (an imported node) carries an existing server and
  /// is titled "Review node"; a blank template is still a "New node".
  String get _formTitle {
    if (!_draft) return 'Edit settings';
    final server = _root?['server']?.toString() ?? '';
    return server.isEmpty ? 'New node' : 'Review node';
  }

  /// The form reads a dotted path; missing segments read as null (and as '' in text fields).
  /// A numeric segment indexes a list, so a stored array member (wireguard
  /// `peers[0].address`) is addressable with the same dotted syntax.
  Object? _get(String path) {
    Object? current = _root;
    for (final segment in path.split('.')) {
      if (current is Map) {
        current = current[segment];
      } else if (current is List) {
        final index = int.tryParse(segment);
        if (index == null || index < 0 || index >= current.length) return null;
        current = current[index];
      } else {
        return null;
      }
    }
    return current;
  }

  void _set(String path, Object? value) {
    final root = _root;
    if (root == null) return;
    _dirty = true;
    final segments = path.split('.');
    Object current = root;
    for (var i = 0; i < segments.length - 1; i++) {
      final segment = segments[i];
      final nextIsList = int.tryParse(segments[i + 1]) != null;
      Object? next;
      if (current is Map) {
        next = current[segment];
        if (next == null) {
          next = nextIsList ? <dynamic>[] : <String, dynamic>{};
          current[segment] = next;
        }
      } else if (current is List) {
        final index = int.tryParse(segment);
        if (index == null || index < 0) return;
        while (current.length <= index) {
          current.add(null);
        }
        next = current[index];
        if (next == null) {
          next = nextIsList ? <dynamic>[] : <String, dynamic>{};
          current[index] = next;
        }
      } else {
        return;
      }
      if (next is! Map && next is! List) {
        // A stored intermediate of an unexpected type: leave it untouched
        // rather than clobbering the original value with an empty object.
        return;
      }
      current = next;
    }
    final last = segments.last;
    if (current is Map) {
      if (value == null) {
        current.remove(last);
      } else {
        current[last] = value;
      }
    } else if (current is List) {
      final index = int.tryParse(last);
      if (index == null || index < 0) return;
      while (current.length <= index) {
        current.add(null);
      }
      if (value == null) {
        current.removeAt(index);
      } else {
        current[index] = value;
      }
    }
  }

  String _text(String path) => _get(path)?.toString() ?? '';

  /// A document edited as raw JSON can carry a quoted number (`"443"`);
  /// read it as the number it spells instead of throwing on the cast mid-build.
  int _int(String path) {
    final value = _get(path);
    if (value is num) return value.toInt();
    return int.tryParse(value?.toString().trim() ?? '') ?? 0;
  }

  bool _bool(String path) => _get(path) == true;
  List<String> _lines(String path) =>
      (_get(path) as List? ?? const []).map((e) => '$e').toList();

  /// A raw JSON object at [path] shown as compact text; empty when absent or not an object.
  String _jsonText(String path) {
    final value = _get(path);
    return value is Json ? convert.jsonEncode(value) : '';
  }

  // ------------------------------------------------------------------------------------------------ blocks

  List<_Field> _chainBlock() => [
    _Field('name', 'Name', 'name'),
    _Field('list', 'Proxy chain', 'chain'),
  ];

  List<_Field> _tlsBlock({required bool mustTls}) => [
    // The must-TLS screens hide the switch; the save keeps the block on regardless.
    if (!mustTls) _Field('tls.enabled', 'Enabled', 'bool'),
    _Field('tls.server_name', 'Server name', 'text'),
    _Field('tls.insecure', 'Allow insecure', 'bool'),
    _Field('tls.alpn', 'ALPN', 'lines', hint: 'One protocol per line'),
    _Field('tls.utls.enabled', 'uTLS', 'bool'),
    _Field(
      'tls.utls.fingerprint',
      'uTLS fingerprint',
      'choice',
      choices: _utlsChoices,
      showIf: ('tls.utls.enabled', 'true'),
    ),
    _Field('tls.reality.enabled', 'Reality', 'bool'),
    _Field(
      'tls.reality.public_key',
      'Reality public key',
      'text',
      showIf: ('tls.reality.enabled', 'true'),
    ),
    _Field(
      'tls.reality.short_id',
      'Reality short ID',
      'text',
      showIf: ('tls.reality.enabled', 'true'),
    ),
    _Field(
      'tls.reality.mldsa65_verify',
      'Reality ML-DSA-65 verify',
      'text',
      hint: 'Base64-encoded ML-DSA-65 public key',
      showIf: ('tls.reality.enabled', 'true'),
    ),
    _Field(
      'tls.reality.key_share',
      'Reality key share',
      'choice',
      choices: const [
        ('', 'Default'),
        ('hybrid', 'hybrid'),
        ('classical', 'classical'),
      ],
      hint: 'hybrid = X25519MLKEM768, classical = X25519',
      showIf: ('tls.reality.enabled', 'true'),
    ),
    _Field(
      'tls.reality.version',
      'Reality version',
      'text',
      hint: 'Format X.Y.Z, e.g. 1.2.3',
      showIf: ('tls.reality.enabled', 'true'),
    ),
    _Field('tls.ech.enabled', 'ECH', 'bool'),
    _Field(
      'tls.ech.config',
      'ECH config',
      'lines',
      showIf: ('tls.ech.enabled', 'true'),
    ),
  ];

  List<_Field> _transportBlock() => [
    _Field(
      'transport.type',
      'Transport type',
      'choice',
      // The pinned kernel has no mKCP transport: option.V2RayTransportOptions
      // rejects any type outside http/ws/quic/grpc/httpupgrade and the
      // registered plugins (xhttp), so a profile that used it could never
      // start. It is not offered; a stored profile that already carries
      // `mkcp` keeps showing that value as its current choice (the picker
      // appends an unknown current value) so the user can switch it away.
      choices: const [
        ('tcp', 'TCP'),
        ('ws', 'WebSocket'),
        ('http', 'HTTP'),
        ('grpc', 'gRPC'),
        ('httpupgrade', 'HTTPUpgrade'),
        ('xhttp', 'XHTTP'),
      ],
    ),
    _Field(
      'transport.host',
      'Host',
      'text',
      showIf: ('transport.type', 'ws,http,httpupgrade,xhttp'),
    ),
    _Field(
      'transport.path',
      'Path',
      'text',
      showIf: ('transport.type', 'ws,http,httpupgrade,xhttp'),
    ),
    _Field(
      'transport.method',
      'Method',
      'text',
      showIf: ('transport.type', 'http'),
    ),
    _Field(
      'transport.headers',
      'Headers',
      'headers',
      showIf: ('transport.type', 'ws,http,httpupgrade,xhttp'),
    ),
    _Field(
      'transport.service_name',
      'Service name',
      'text',
      showIf: ('transport.type', 'grpc'),
    ),
    _Field(
      'transport.idle_timeout',
      'Idle timeout',
      'text',
      showIf: ('transport.type', 'http,grpc'),
    ),
    _Field(
      'transport.ping_timeout',
      'Ping timeout',
      'text',
      showIf: ('transport.type', 'http,grpc'),
    ),
    _Field(
      'transport.max_early_data',
      'Max early data',
      'int',
      showIf: ('transport.type', 'ws'),
    ),
    _Field(
      'transport.early_data_header_name',
      'Early data header',
      'text',
      showIf: ('transport.type', 'ws'),
    ),
    // XHTTP (sing-box V2RayXHTTPOptions). Every key is omitted when left empty so
    // the core defaults apply; x_padding_bytes accepts a range such as 100-1000.
    _Field(
      'transport.mode',
      'Mode',
      'choice',
      choices: const [
        ('', 'Default (auto)'),
        ('auto', 'auto'),
        ('packet-up', 'packet-up'),
        ('stream-up', 'stream-up'),
        ('stream-one', 'stream-one'),
      ],
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.x_padding_bytes',
      'X-Padding bytes',
      'text',
      hint: 'Range, e.g. 100-1000',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.no_grpc_header',
      'No gRPC header',
      'bool',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.no_sse_header',
      'No SSE header',
      'bool',
      showIf: ('transport.type', 'xhttp'),
    ),
    // V2RayXHTTPOptions' congestion knob is `quic_congestion` (there is no
    // `congestion_controller`; additionalProperties is false). The UI enumerates
    // the core-accepted set; empty -> omitted -> core default.
    _Field(
      'transport.quic_congestion',
      'Congestion controller',
      'choice',
      choices: const [
        ('', 'Default (BBR)'),
        ('bbr', 'bbr'),
        ('reno', 'reno'),
        ('force-brutal', 'force-brutal'),
      ],
      showIf: ('transport.type', 'xhttp'),
    ),
    // quic_up is the uplink bandwidth budget in BYTES per second (the kernel
    // feeds it straight to BrutalSender). Empty omits it for the core default;
    // force-brutal requires at least 65536 bytes/s.
    _Field(
      'transport.quic_up',
      'QUIC up (bytes/s)',
      'int',
      hint: 'Uplink bandwidth in bytes per second (>= 65536 for force-brutal)',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.xmux',
      'XHTTP extra JSON (xmux)',
      'json',
      hint: '{"max_connections":"4-8"}',
      showIf: ('transport.type', 'xhttp'),
    ),
    // XHTTP advanced knobs from V2RayXHTTPOptions (padding/session/seq/uplink).
    // Empty means omitted so the kernel default applies.
    _Field(
      'transport.x_padding_obfs_mode',
      'X-Padding obfs mode',
      'bool',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.x_padding_key',
      'X-Padding key',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.x_padding_header',
      'X-Padding header',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.x_padding_placement',
      'X-Padding placement',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.x_padding_method',
      'X-Padding method',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.uplink_http_method',
      'Uplink HTTP method',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.session_placement',
      'Session placement',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.session_key',
      'Session key',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.session_id_table',
      'Session ID table',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.session_id_length',
      'Session ID length',
      'text',
      hint: 'Range, e.g. 10-20',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.seq_placement',
      'Seq placement',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.seq_key',
      'Seq key',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.uplink_data_placement',
      'Uplink data placement',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    _Field(
      'transport.uplink_data_key',
      'Uplink data key',
      'text',
      showIf: ('transport.type', 'xhttp'),
    ),
    // mKCP (V2RayKCPOptions) is no longer offered as a transport type: the
    // pinned kernel has no such transport and refuses the config at decode.
    // These fields stay for a profile that already carries `mkcp` — they show
    // what the node has, so the user can see why it cannot start and switch the
    // transport type away. A new profile never reaches them.
    _Field('transport.mtu', 'MTU', 'int', showIf: ('transport.type', 'mkcp')),
    _Field('transport.tti', 'TTI', 'int', showIf: ('transport.type', 'mkcp')),
    _Field(
      'transport.uplink_capacity',
      'Uplink capacity',
      'int',
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.downlink_capacity',
      'Downlink capacity',
      'int',
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.congestion',
      'Congestion',
      'bool',
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.read_buffer_size',
      'Read buffer size',
      'int',
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.write_buffer_size',
      'Write buffer size',
      'int',
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.header_type',
      'Header type',
      'choice',
      choices: const [
        ('', 'Default'),
        ('none', 'none'),
        ('srtp', 'srtp'),
        ('utp', 'utp'),
        ('wechat-video', 'wechat-video'),
        ('dtls', 'dtls'),
        ('wireguard', 'wireguard'),
      ],
      showIf: ('transport.type', 'mkcp'),
    ),
    _Field(
      'transport.seed',
      'Seed',
      'text',
      showIf: ('transport.type', 'mkcp'),
    ),
  ];

  /// The dial fields every outbound carries, flat at the document root (DialFields export).
  List<_Field> _dialBlock() => [
    _Field('bind_interface', 'Bind interface', 'text'),
    _Field('inet4_bind_address', 'IPv4 bind address', 'text'),
    _Field('inet6_bind_address', 'IPv6 bind address', 'text'),
    _Field('connect_timeout', 'Connect timeout', 'text'),
    _Field('tcp_fast_open', 'TCP fast open', 'bool'),
    _Field('tcp_multi_path', 'Multipath TCP', 'bool'),
    _Field('udp_fragment', 'UDP fragment', 'bool'),
    _Field('reuse_addr', 'Reuse address', 'bool'),
  ];

  List<_Field> _quicBlock() => [
    _Field('quic.idle_timeout', 'Idle timeout', 'text'),
    _Field('quic.keep_alive_period', 'Keep alive period', 'text'),
    _Field('quic.stream_receive_window', 'Stream receive window', 'text'),
    _Field(
      'quic.connection_receive_window',
      'Connection receive window',
      'text',
    ),
    _Field('quic.max_concurrent_streams', 'Max concurrent streams', 'int'),
    _Field('quic.initial_packet_size', 'Initial packet size', 'int'),
  ];

  /// The Smart group fields every smart group carries (`SmartOutboundOptions`;
  /// smart-loadbalance keeps them too). Paths come from docs-site examples 01-05.
  List<_Field> _smartGroupBlock() => [
    _Field('providers', 'Providers', 'lines'),
    _Field('outbounds', 'Outbounds', 'lines'),
    _Field('exclude', 'Exclude', 'text'),
    _Field('include', 'Include', 'text'),
    _Field('url', 'URL', 'text'),
    _Field('expected_status', 'Expected status', 'text'),
    _Field('interval', 'Interval', 'text'),
    _Field('idle_timeout', 'Idle timeout', 'text'),
    _Field('timeout', 'Timeout', 'text'),
    _Field('tolerance', 'Tolerance', 'int'),
    _Field('max_failed_times', 'Max failed times', 'int'),
    _Field('policy_priority', 'Policy priority', 'text'),
    _Field(
      'interrupt_exist_connections',
      'Interrupt existing connections',
      'bool',
    ),
    _Field('prefer_asn', 'Prefer ASN', 'bool'),
    _Field('use_lightgbm', 'Use LightGBM', 'bool'),
    _Field('collect_data', 'Collect data', 'bool'),
    _Field('sample_rate', 'Sample rate', 'number'),
  ];

  /// smart-loadbalance's `balance` block (docs-site example 07).
  List<_Field> _smartBalanceBlock() => [
    _Field(
      'balance.strategy',
      'Strategy',
      'choice',
      choices: const [
        ('', 'Default'),
        ('smart', 'smart'),
        ('least-connections', 'least-connections'),
        ('round-robin', 'round-robin'),
        ('weighted-round-robin', 'weighted-round-robin'),
        ('weighted-random', 'weighted-random'),
        ('random', 'random'),
        ('consistent-hashing', 'consistent-hashing'),
      ],
    ),
    _Field(
      'balance.affinity',
      'Affinity',
      'choice',
      choices: const [
        ('', 'Default'),
        ('none', 'none'),
        ('target', 'target'),
        ('site', 'site'),
        ('source', 'source'),
        ('source-site', 'source-site'),
      ],
    ),
    _Field('balance.affinity_ttl', 'Affinity TTL', 'text'),
    _Field('balance.max_nodes', 'Max nodes', 'int'),
    _Field('balance.min_quality', 'Min quality', 'number'),
    _Field(
      'balance.max_connections_per_node',
      'Max connections per node',
      'int',
    ),
  ];

  /// smart-loadbalance's `region` block (docs-site examples 07-08).
  List<_Field> _smartRegionBlock() => [
    _Field(
      'region.mode',
      'Mode',
      'choice',
      choices: const [
        ('', 'Default'),
        ('auto', 'auto'),
        ('destination', 'destination'),
        ('priority', 'priority'),
        ('off', 'off'),
      ],
    ),
    _Field('region.priority', 'Priority', 'lines'),
    _Field('region.allow', 'Allow', 'lines'),
    _Field('region.deny', 'Deny', 'lines'),
    _Field('region.weights', 'Weights', 'json'),
    _Field(
      'region.fallback',
      'Fallback',
      'choice',
      choices: const [
        ('', 'Default'),
        ('auto', 'auto'),
        ('priority', 'priority'),
        ('none', 'none'),
      ],
    ),
    _Field('region.min_nodes', 'Min nodes', 'int'),
    _Field('region.sticky', 'Sticky TTL', 'text'),
    _Field('region.switch_margin', 'Switch margin', 'number'),
    _Field('region.unknown', 'Unknown', 'text'),
    _Field('region.rules', 'Rules', 'jsonarray'),
    _Field('region.destination.map', 'Destination map', 'json'),
    _Field('region.destination.disable_tld', 'Disable TLD', 'bool'),
    _Field('region.destination.disable_resolve', 'Disable DNS resolve', 'bool'),
  ];

  /// smart-loadbalance's `region.detect` block (exit probes).
  List<_Field> _smartDetectBlock() => [
    _Field('region.detect.disable_name', 'Disable name detection', 'bool'),
    _Field(
      'region.detect.exit',
      'Exit probe mode',
      'choice',
      choices: const [
        ('', 'Default'),
        ('fallback', 'fallback'),
        ('prefer', 'prefer'),
        ('off', 'off'),
      ],
    ),
    _Field('region.detect.exit_url', 'Exit probe URL', 'text'),
    _Field('region.detect.exit_ttl', 'Exit result TTL', 'text'),
    _Field('region.detect.exit_timeout', 'Exit probe timeout', 'text'),
    _Field('region.detect.exit_concurrency', 'Exit probe concurrency', 'int'),
  ];

  /// smart-loadbalance's `region.probe` block (per-target region probes).
  List<_Field> _smartProbeBlock() => [
    _Field('region.probe.disabled', 'Disable probes', 'bool'),
    _Field('region.probe.interval', 'Probe interval', 'text'),
    _Field('region.probe.targets', 'Probe targets', 'int'),
    _Field('region.probe.regions', 'Probe regions', 'int'),
  ];

  /// smart-loadbalance's `region.outbounds` block (generated region outbounds).
  List<_Field> _smartRegionOutboundsBlock() => [
    _Field('region.outbounds.enabled', 'Enabled', 'bool'),
    _Field('region.outbounds.regions', 'Regions', 'lines'),
    _Field('region.outbounds.auto', 'Auto', 'bool'),
    _Field('region.outbounds.tag', 'Tag', 'text'),
    _Field('region.outbounds.hidden', 'Hidden', 'bool'),
    _Field('region.outbounds.icon', 'Icon', 'text'),
    _Field('region.outbounds.fallback', 'Fallback', 'bool'),
    _Field(
      'region.outbounds.members',
      'Members',
      'choice',
      choices: const [
        ('', 'Default'),
        ('regions', 'regions'),
        ('nodes', 'nodes'),
      ],
    ),
  ];

  /// The utls fingerprint menu's "Default" is the empty fingerprint.
  List<(String, String)> get _utlsChoices => const [
    ('', 'Default'),
    ('chrome', 'chrome'),
    ('firefox', 'firefox'),
    ('edge', 'edge'),
    ('safari', 'safari'),
    ('360', '360'),
    ('qq', 'qq'),
    ('ios', 'ios'),
    ('android', 'android'),
    ('random', 'random'),
    ('randomized', 'randomized'),
    ('unsafe', 'unsafe'),
  ];

  // ------------------------------------------------------------------------------------------------ schemas

  bool get _supported =>
      _type == 'chain' ||
      const [
        'shadowsocks',
        'vmess',
        'vless',
        'trojan',
        'tuic',
        'hysteria',
        'hysteria2',
        'direct',
        'socks',
        'http',
        'anytls',
        'shadowtls',
        'snell',
        'naive',
        'ssh',
        'anyx',
        'quicx',
        'nowhere',
        'smart',
        'smart-loadbalance',
        'smart-region',
      ].contains(_type);

  List<_Section> _schemas() => switch (_type) {
    'chain' => [_Section(null, _chainBlock())],
    'shadowsocks' => [
      ..._basic(),
      _Section(null, [
        _Field(
          'method',
          'Method',
          'choice',
          choices: [
            for (final method in const [
              'none',
              '2022-blake3-aes-128-gcm',
              '2022-blake3-aes-256-gcm',
              '2022-blake3-chacha20-poly1305',
              'aes-128-gcm',
              'aes-192-gcm',
              'aes-256-gcm',
              'chacha20-ietf-poly1305',
              'xchacha20-ietf-poly1305',
              'aes-128-ctr',
              'aes-192-ctr',
              'aes-256-ctr',
              'aes-128-cfb',
              'aes-192-cfb',
              'aes-256-cfb',
              'rc4-md5',
              'chacha20-ietf',
              'xchacha20',
            ])
              (method, method),
          ],
        ),
        _Field('password', 'Password', 'password'),
        _Field('plugin', 'Plugin', 'text'),
        _Field('plugin_opts', 'Plugin options', 'text'),
        _Field('udp_over_tcp', 'UDP over TCP', 'bool'),
      ]),
    ],
    'vmess' => [
      ..._basic(),
      _Section(null, [
        _Field('uuid', 'UUID', 'text', required: true),
        _Field(
          'security',
          'Encryption',
          'choice',
          choices: const [
            ('auto', 'auto'),
            ('none', 'none'),
            ('zero', 'zero'),
            ('aes-128-gcm', 'aes-128-gcm'),
            ('chacha20-poly1305', 'chacha20-poly1305'),
          ],
        ),
        _Field('alter_id', 'Alter ID', 'int'),
        _Field(
          'packet_encoding',
          'Packet encoding',
          'choice',
          choices: const [
            ('', 'Default'),
            ('packetaddr', 'packetaddr'),
            ('xudp', 'xudp'),
          ],
        ),
        _Field('global_padding', 'Global padding', 'bool'),
        _Field('authenticated_length', 'Authenticated length', 'bool'),
      ]),
      _Section('Transport', _transportBlock()),
      _Section('TLS', _tlsBlock(mustTls: false)),
    ],
    'vless' => [
      ..._basic(),
      _Section(null, [
        _Field('uuid', 'UUID', 'text', required: true),
        _Field(
          'flow',
          'Flow',
          'choice',
          choices: const [
            ('none', 'none'),
            ('xtls-rprx-vision', 'xtls-rprx-vision'),
          ],
        ),
        if (_inbound)
          _Field('decryption', 'Decryption', 'text')
        else
          _Field('encryption', 'Encryption', 'text'),
      ]),
      _Section('Transport', _transportBlock()),
      _Section('TLS', _tlsBlock(mustTls: false)),
    ],
    'trojan' => [
      ..._basic(),
      _Section(null, [
        _Field('password', 'Password', 'password', required: true),
      ]),
      _Section('Transport', _transportBlock()),
      _Section('TLS', _tlsBlock(mustTls: true)),
    ],
    'tuic' => [
      ..._basic(),
      _Section(null, [
        _Field('uuid', 'UUID', 'text', required: true),
        _Field('password', 'Password', 'password'),
        _Field(
          'congestion_control',
          'Congestion control',
          'choice',
          choices: const [
            ('', 'Default'),
            ('cubic', 'cubic'),
            ('new_reno', 'new_reno'),
            ('bbr', 'bbr'),
          ],
        ),
        _Field(
          'udp_relay_mode',
          'UDP relay mode',
          'choice',
          choices: const [
            ('', 'Default'),
            ('native', 'native'),
            ('quic', 'quic'),
          ],
        ),
        _Field('udp_over_stream', 'UDP over stream', 'bool'),
        _Field('zero_rtt_handshake', 'Zero RTT handshake', 'bool'),
        _Field('heartbeat', 'Heartbeat', 'text'),
      ]),
      _Section('TLS', _tlsBlock(mustTls: true)),
      _Section('QUIC', _quicBlock()),
    ],
    'hysteria' || 'hysteria2' => [
      ..._basic(),
      _Section(null, [
        _Field(
          'protocol_version',
          'Protocol version',
          'choice',
          choices: const [('1', 'Hysteria 1'), ('2', 'Hysteria 2')],
        ),
        _Field(
          'auth_type',
          'Auth type',
          'choice',
          choices: const [
            ('', 'Default'),
            ('base64', 'base64'),
            ('string', 'string'),
          ],
          showIf: ('protocol_version', '1'),
        ),
        _Field('auth', 'Auth', 'password', showIf: ('protocol_version', '1')),
        _Field(
          'password',
          'Password',
          'password',
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'obfs.type',
          'Obfuscation',
          'choice',
          choices: const [
            ('', 'None'),
            ('salamander', 'salamander'),
            ('gecko', 'gecko'),
          ],
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'obfs.password',
          'Obfuscation password',
          'password',
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'up_mbps',
          'Up (Mbps)',
          'int',
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'down_mbps',
          'Down (Mbps)',
          'int',
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'server_ports',
          'Server ports',
          'lines',
          showIf: ('protocol_version', '2'),
        ),
        _Field(
          'hop_interval',
          'Hop interval',
          'text',
          showIf: ('protocol_version', '2'),
        ),
      ]),
      _Section('TLS', _tlsBlock(mustTls: true)),
      _Section('QUIC', _quicBlock()),
    ],

    'direct' => [..._basic(), _Section('Dial', _dialBlock())],
    'socks' => [
      ..._basic(),
      _Section(null, [
        _Field('username', 'Username', 'text'),
        _Field('password', 'Password', 'password'),
        _Field('uot', 'UDP over TCP', 'bool'),
      ]),
    ],
    'http' => [
      ..._basic(),
      _Section(null, [
        _Field('username', 'Username', 'text'),
        _Field('password', 'Password', 'password'),
        _Field('path', 'Path', 'text'),
        _Field('headers', 'Headers', 'headers'),
      ]),
    ],
    'anytls' => [
      ..._basic(),
      _Section(null, [
        _Field('password', 'Password', 'password'),
        _Field(
          'idle_session_check_interval',
          'Idle session check interval',
          'text',
        ),
        _Field('idle_session_timeout', 'Idle session timeout', 'text'),
        _Field('min_idle_session', 'Min idle session', 'int'),
      ]),
    ],
    'shadowtls' => [
      ..._basic(),
      _Section(null, [
        _Field('version', 'Version', 'int'),
        _Field('password', 'Password', 'password'),
      ]),
    ],
    'snell' => [
      ..._basic(),
      _Section(null, [
        _Field('version', 'Version', 'int'),
        _Field('psk', 'PSK', 'password'),
        _Field('userkey', 'User key', 'password'),
        _Field('network', 'Network', 'text'),
        _Field('obfs_mode', 'Obfuscation mode', 'text'),
        _Field('obfs_host', 'Obfuscation host', 'text'),
        _Field('mode', 'Mode', 'text'),
        _Field('reuse', 'Reuse connections', 'bool'),
      ]),
    ],
    'naive' => [
      ..._basic(),
      _Section(null, [
        _Field('username', 'Username', 'text'),
        _Field('password', 'Password', 'password'),
        _Field('quic', 'QUIC', 'bool'),
        _Field(
          'quic_congestion_control',
          'Congestion control',
          'choice',
          choices: const [
            ('', 'Default'),
            ('cubic', 'cubic'),
            ('new_reno', 'new_reno'),
            ('bbr', 'bbr'),
          ],
        ),
        _Field('insecure_concurrency', 'Insecure concurrency', 'int'),
        _Field('udp_over_tcp', 'UDP over TCP', 'bool'),
      ]),
      _Section('TLS', [
        _Field('tls.server_name', 'Server name', 'text'),
        _Field('tls.certificate', 'Certificate', 'lines'),
        _Field('tls.fragment', 'TLS fragment', 'bool'),
        _Field('tls.ech.enabled', 'ECH', 'bool'),
        _Field(
          'tls.ech.config',
          'ECH config',
          'lines',
          showIf: ('tls.ech.enabled', 'true'),
        ),
      ]),
    ],

    'ssh' => [
      ..._basic(),
      _Section(null, [
        _Field('user', 'User', 'text'),
        _Field('password', 'Password', 'password'),
        _Field('private_key', 'Private key', 'password'),
        _Field('private_key_passphrase', 'Private key passphrase', 'password'),
        _Field('host_key', 'Host key', 'text'),
        _Field('host_key_algorithms', 'Host key algorithms', 'text'),
        _Field('client_version', 'Client version', 'text'),
      ]),
    ],

    'anyx' => [
      ..._basic(),
      _Section(null, [
        _Field('password', 'Password', 'password', required: true),
        _Field('client_metadata', 'Client metadata', 'text'),
        _Field(
          'network',
          'Network',
          'choice',
          choices: const [('', 'Default'), ('tcp', 'tcp'), ('udp', 'udp')],
        ),
      ]),
      _Section('Encryption', [
        _Field(
          'encryption.method',
          'Method',
          'choice',
          choices: const [
            ('', 'Default'),
            ('none', 'none'),
            ('aes-128-gcm', 'aes-128-gcm'),
            ('aes-192-gcm', 'aes-192-gcm'),
            ('aes-256-gcm', 'aes-256-gcm'),
            ('chacha20-ietf-poly1305', 'chacha20-ietf-poly1305'),
            ('xchacha20-ietf-poly1305', 'xchacha20-ietf-poly1305'),
            ('2022-blake3-aes-128-gcm', '2022-blake3-aes-128-gcm'),
            ('2022-blake3-aes-256-gcm', '2022-blake3-aes-256-gcm'),
            ('2022-blake3-chacha20-poly1305', '2022-blake3-chacha20-poly1305'),
          ],
        ),
        _Field('encryption.password', 'Encryption password', 'password'),
      ]),
      _Section('Padding', [
        _Field('padding_scheme', 'Padding scheme', 'lines'),
        _Field('padding_scheme_interval', 'Padding scheme interval', 'text'),
      ]),
      _Section('Session', [
        _Field('disable_reuse', 'Disable reuse', 'bool'),
        _Field('idle_session_min_timeout', 'Idle session min timeout', 'text'),
        _Field('idle_session_timeout', 'Idle session timeout', 'text'),
        _Field('min_idle_session', 'Min idle session', 'int'),
      ]),
      _Section('Transport', _transportBlock()),
      _Section('TLS', _tlsBlock(mustTls: false)),
      _Section('Dial', _dialBlock()),
    ],

    'quicx' => [
      ..._basic(),
      _Section(null, [
        _Field('password', 'Password', 'password', required: true),
        _Field('heartbeat', 'Heartbeat', 'text'),
        _Field(
          'bbr_profile',
          'BBR profile',
          'choice',
          choices: const [
            ('', 'Default'),
            ('conservative', 'conservative'),
            ('standard', 'standard'),
            ('aggressive', 'aggressive'),
          ],
        ),
        _Field(
          'network',
          'Network',
          'choice',
          choices: const [('', 'Default'), ('tcp', 'tcp'), ('udp', 'udp')],
        ),
        _Field('qlog_directory', 'qlog directory', 'text'),
        _Field('qlog_max_size', 'qlog max size', 'text'),
      ]),
      _Section('TLS', _tlsBlock(mustTls: true)),
      _Section('QUIC', _quicBlock()),
      _Section('Dial', _dialBlock()),
    ],

    'nowhere' => [
      ..._basic(),
      _Section(null, [
        _Field('password', 'Password', 'password', required: true),
        _Field('pin', 'Pin', 'text'),
        _Field(
          'net',
          'Network',
          'choice',
          choices: const [('', 'Default'), ('tcp', 'tcp'), ('udp', 'udp')],
        ),
        _Field('morph', 'Morph', 'bool'),
        _Field(
          'quic_congestion_control',
          'Congestion control',
          'choice',
          choices: const [
            ('', 'Default'),
            ('bbr', 'bbr'),
            ('bbr_standard', 'bbr_standard'),
            ('bbr2', 'bbr2'),
            ('bbr2_variant', 'bbr2_variant'),
            ('cubic', 'cubic'),
            ('reno', 'reno'),
          ],
        ),
      ]),
      _Section('Transport', [
        _Field(
          'up',
          'Up',
          'choice',
          choices: const [('', 'Default'), ('tcp', 'tcp'), ('udp', 'udp')],
        ),
        _Field(
          'down',
          'Down',
          'choice',
          choices: const [('', 'Default'), ('tcp', 'tcp'), ('udp', 'udp')],
        ),
        _Field('mux', 'Mux', 'int'),
        _Field('pool', 'Pool size', 'int'),
        _Field('prewarm_on_start', 'Prewarm on start', 'bool'),
        _Field('max_concurrent_dials', 'Max concurrent dials', 'int'),
        _Field('warm_backoff_initial', 'Warm backoff initial', 'text'),
        _Field('warm_backoff_max', 'Warm backoff maximum', 'text'),
      ]),
      _Section('TLS', _tlsBlock(mustTls: true)),
      _Section('QUIC', _quicBlock()),
      _Section('Dial', _dialBlock()),
    ],

    'smart' => [
      _Section(null, [_Field('name', 'Name', 'name')]),
      _Section('Group', _smartGroupBlock()),
    ],

    'smart-loadbalance' => [
      _Section(null, [_Field('name', 'Name', 'name')]),
      _Section('Group', _smartGroupBlock()),
      _Section('Balance', _smartBalanceBlock()),
      _Section('Region', _smartRegionBlock()),
      _Section('Region detection', _smartDetectBlock()),
      _Section('Region probes', _smartProbeBlock()),
      _Section('Region outbounds', _smartRegionOutboundsBlock()),
    ],

    'smart-region' => [
      _Section(null, [_Field('name', 'Name', 'name')]),
      _Section('Region', [
        _Field('group', 'Group', 'text'),
        _Field('region', 'Region', 'text'),
        _Field('fallback', 'Fallback', 'bool'),
        _Field('hidden', 'Hidden', 'bool'),
        _Field('icon', 'Icon', 'text'),
      ]),
    ],

    _ => [],
  };

  List<_Section> _basic() => [
    _Section('General', [
      _Field('name', 'Name', 'name'),
      _Field('server', 'Server', 'text', required: true),
      _Field('server_port', 'Server port', 'int', required: true),
    ]),
  ];

  // ------------------------------------------------------------------------------------------------ validation

  /// The first row-level parse error whose field is currently visible. Hidden rows
  /// (e.g. an xmux left invalid after switching transport away) do not block save.
  MapEntry<String, String>? get _activeRowError {
    for (final entry in _rowErrors.entries) {
      for (final section in _schemas()) {
        for (final field in section.fields) {
          if (field.path == entry.key && _visible(field)) return entry;
        }
      }
    }
    return null;
  }

  ({String path, String message})? get _issue {
    final rowError = _activeRowError;
    if (rowError != null) {
      return (path: rowError.key, message: rowError.value);
    }
    for (final section in _schemas()) {
      for (final field in section.fields) {
        if (field.kind == 'name' || field.kind == 'chain') continue;
        final visible = _visible(field);
        if (!visible) continue;
        if (field.required) {
          final empty = switch (field.kind) {
            'bool' => false,
            'int' => _int(field.path) == 0,
            _ => _text(field.path).trim().isEmpty,
          };
          if (empty) {
            return (
              path: field.path,
              message: '${context.tr(field.label)}: ${context.tr('Required')}',
            );
          }
        }
        if (field.kind == 'int' &&
            (field.path == 'server_port' || field.path == 'settings.port')) {
          final port = _int(field.path);
          if (port < 1 || port > 65535) {
            return (
              path: field.path,
              message: context.tr('Port must be between 1 and 65535'),
            );
          }
        }
      }
    }
    return null;
  }

  bool _visible(_Field field) {
    final showIf = field.showIf;
    if (showIf == null) return true;
    final (path, values) = showIf;
    final current = _get(path)?.toString() ?? '';
    return values.split(',').contains(current);
  }

  void _changed(String _) {
    _dirty = true;
    if (_attempted) setState(() {});
  }

  // ------------------------------------------------------------------------------------------------ save

  Future<void> _save() async {
    if (_saving || _loading) return;
    if (_issue != null) {
      setState(() => _attempted = true);
      return;
    }
    final root = _root;
    if (root == null) return;
    final box = ref.read(boxControllerProvider);
    final draft = widget.draft;
    setState(() => _saving = true);
    try {
      // The must-TLS protocols keep the block on; the synthetic keys never reach storage.
      if (const [
        'trojan',
        'tuic',
        'hysteria',
        'hysteria2',
        'quicx',
        'nowhere',
      ].contains(_type)) {
        _set('tls.enabled', true);
      }
      // protocol_version is the form's selector only. The stored contract keys
      // the version by the type name (hysteria / hysteria2), so fold it back
      // before the save gate sees the document.
      if (_type == 'hysteria' || _type == 'hysteria2') {
        root['type'] = _text('protocol_version') == '2'
            ? 'hysteria2'
            : 'hysteria';
        root.remove('protocol_version');
      }
      void strip(Json node) {
        for (final key in node.keys.toList()) {
          if (key.startsWith('__')) {
            node.remove(key);
            continue;
          }
          if (node[key] is Json) strip(node[key] as Json);
        }
      }

      strip(root);
      if (draft != null) {
        await box.nodeCreate({
          'groupId': draft['groupId'],
          'name': _name.text.trim(),
          'content': convert.jsonEncode(root),
        });
      } else {
        await box.nodeUpdate(
          widget.id,
          _name.text.trim(),
          convert.jsonEncode(root),
        );
      }
      if (mounted) context.safeNestedPop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _saving = false;
          _attempted = true;
          _error = BoxController.describe(error);
        });
      }
    }
  }

  // ------------------------------------------------------------------------------------------------ build

  /// A reference-style parameter row: leading icon, the parameter name, and the
  /// current value stacked underneath. Tapping the row edits it.
  Widget _valueRow(_Field field) {
    final secret = field.kind == 'password' || field.kind == 'secret';
    final String value;
    switch (field.kind) {
      case 'name':
        value = _name.text;
      case 'int':
        value = _int(field.path) > 0 ? '${_int(field.path)}' : '';
      case 'bool':
        value = context.tr(_bool(field.path) ? 'On' : 'Off');
      default:
        value = _text(field.path);
    }
    final shown = secret && value.isNotEmpty
        ? '•' * (value.length > 24 ? 24 : value.length)
        : value;
    return ListItem(
      title: Text(context.tr(field.label)),
      trailing: Text(
        shown.isEmpty ? '—' : shown,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.listValueStyle,
      ),
      minVerticalPadding: 4,
      onTap: () => _editValue(field),
    );
  }

  Future<void> _editValue(_Field field) async {
    if (field.kind == 'bool') {
      setState(() {
        _set(field.path, !_bool(field.path));
        _changed('');
      });
      return;
    }
    final secret = field.kind == 'password' || field.kind == 'secret';
    final current = field.kind == 'name' ? _name.text : _text(field.path);
    // Prism's own text-input dialog (ui/input.dart); no Material widgets here.
    final result = await showAppDialog<String>(
      context,
      child: InputDialog(
        title: context.tr(field.label),
        value: current,
        obscureText: secret,
        keyboardType: switch (field.kind) {
          'int' => TextInputType.number,
          'number' => TextInputType.numberWithOptions(decimal: true),
          _ => null,
        },
        inputFormatters: field.kind == 'int'
            ? [FilteringTextInputFormatter.digitsOnly]
            : null,
        hintText: field.hint == null ? null : context.tr(field.hint!),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      if (field.kind == 'name') {
        _name.text = result;
      } else if (field.kind == 'int') {
        _set(field.path, int.tryParse(result.trim()));
      } else if (field.kind == 'number') {
        final trimmed = result.trim();
        final parsed = num.tryParse(trimmed);
        if (trimmed.isEmpty) {
          _set(field.path, null);
        } else if (parsed != null) {
          _set(field.path, parsed);
        } else {
          _rowErrors[field.path] = context.tr('Invalid number');
        }
      } else {
        _set(field.path, result.trim().isEmpty ? null : result);
      }
      _changed(result);
    });
  }

  Widget _fieldRow(_Field field) {
    final invalid =
        (_attempted && _issue?.path == field.path) ||
        _rowErrors.containsKey(field.path);
    switch (field.kind) {
      case 'name':
        return _valueRow(field);
      case 'bool':
        return _valueRow(field);
      case 'choice':
        final choices = field.choices ?? const <(String, String)>[];
        final current = _text(field.path);
        // A config can carry a value the form's option list predates (a flow
        // or transport type written by a newer build, for one). Keep it as a
        // selectable current value instead of offering a sheet that can only
        // overwrite it, and show it ellipsized in the row.
        final known = choices.any((choice) => choice.$1 == current);
        final effective = current.isNotEmpty && !known
            ? <(String, String)>[...choices, (current, current)]
            : choices;
        final label = effective
            .firstWhere(
              (choice) => choice.$1 == current,
              orElse: () => (current, current),
            )
            .$2;
        return ListItem(
          title: Text(context.tr(field.label)),
          trailing: Text(
            label.isEmpty ? '—' : context.tr(label),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.listValueStyle,
          ),
          minVerticalPadding: 4,
          onTap: () async {
            final picked = await showOptionSheet<String>(
              context: context,
              title: context.tr(field.label),
              options: effective,
              selected: current,
            );
            if (picked == null || !mounted) return;
            setState(() {
              switch (field.path) {
                case 'tls.utls.fingerprint':
                  _set('tls.utls.fingerprint', picked.isEmpty ? null : picked);
                  _set('tls.utls.enabled', picked.isNotEmpty ? true : null);
                default:
                  _set(field.path, picked.isEmpty ? null : picked);
              }
              _changed('');
            });
          },
        );
      case 'int':
        return _valueRow(field);
      case 'lines':
        final controller = _controller(
          field.path,
          text: _lines(field.path).join('\n'),
        );
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            hintText: field.hint == null ? null : context.tr(field.hint!),
            onChanged: (value) {
              _set(
                field.path,
                value
                    .split('\n')
                    .map((line) => line.trim())
                    .where((line) => line.isNotEmpty)
                    .toList(),
              );
              _changed(value);
            },
          ),
        );
      case 'list':
        final controller = _controller(
          field.path,
          text: _lines(field.path).join(','),
        );
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            onChanged: (value) {
              _set(
                field.path,
                value
                    .split(',')
                    .map((item) => item.trim())
                    .where((item) => item.isNotEmpty)
                    .toList(),
              );
              _changed(value);
            },
          ),
        );
      case 'intlist':
        // A numeric array (wireguard peer.reserved): keep integer elements so a
        // JSON round-trip cannot degrade []uint8 into a string array.
        final controller = _controller(
          field.path,
          text: _lines(field.path).join(','),
        );
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            onChanged: (value) {
              final items = <int>[];
              var valid = true;
              for (final token in value.split(',')) {
                final trimmed = token.trim();
                if (trimmed.isEmpty) continue;
                final parsed = int.tryParse(trimmed);
                if (parsed == null) {
                  valid = false;
                  break;
                }
                items.add(parsed);
              }
              setState(() {
                if (valid) {
                  _rowErrors.remove(field.path);
                } else {
                  _rowErrors[field.path] = context.tr('Invalid number');
                }
              });
              if (valid) {
                _set(field.path, items.isEmpty ? null : items);
              }
              _changed(value);
            },
          ),
        );
      case 'chain':
        return ListItem(
          title: Text(context.tr(field.label)),
          subtitle: Text(
            context.tr('Choose proxy hops from the current group'),
          ),
          onTap: () async {
            List<Json> nodes;
            try {
              nodes = await ref.read(boxControllerProvider).groupNodes();
            } catch (error) {
              if (mounted) ref.read(boxControllerProvider).report(error);
              return;
            }
            if (!mounted) return;
            final selected = <int>[
              for (final value in (_get(field.path) as List? ?? const []))
                if (value is num) value.toInt(),
            ];
            // A hop has to be a fixed server: ChainBuilder refuses chain-in-chain,
            // so a chain proxy stays out of the list. The profile being edited
            // is out too.
            final hops = [
              for (final node in nodes)
                if (node['type'] != 'Chain Proxy' &&
                    (node['id'] as num?)?.toInt() != widget.id)
                  node,
            ];
            final picked = await showAppDialog<List<int>>(
              context,
              child: StatefulBuilder(
                builder: (dialogContext, setDialogState) => AlertDialog(
                  title: dialogContext.tr('Proxy chain'),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: Text(dialogContext.tr('Cancel')),
                    ),
                    TextButton(
                      onPressed: () =>
                          Navigator.pop(dialogContext, List<int>.of(selected)),
                      child: Text(dialogContext.tr('Save')),
                    ),
                  ],
                  // Prism's own checkbox row, consistent with the app's
                  // ListItem primitives.
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      if (hops.isEmpty)
                        ListItem(title: Text(dialogContext.tr('No results')))
                      else
                        for (final node in hops)
                          ListItem.checkbox(
                            value: selected.contains(
                              (node['id'] as num?)?.toInt(),
                            ),
                            title: Text(node['tag'].toString()),
                            subtitle:
                                selected.contains((node['id'] as num?)?.toInt())
                                ? Text(
                                    '#${selected.indexOf((node['id'] as num).toInt()) + 1}',
                                  )
                                : null,
                            onChanged: (value) => setDialogState(() {
                              final id = (node['id'] as num).toInt();
                              selected.remove(id);
                              if (value == true) selected.add(id);
                            }),
                          ),
                    ],
                  ),
                ),
              ),
            );
            if (picked == null || !mounted) return;
            setState(() {
              _set(field.path, picked);
              _changed('');
            });
          },
        );
      case 'json':
        // A raw JSON object (the XHTTP xmux block): the model keeps the last
        // decoded object, and unparseable text is flagged invalid instead of
        // silently succeeding.
        final controller = _controller(field.path, text: _jsonText(field.path));
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            hintText: field.hint == null ? null : context.tr(field.hint!),
            onChanged: (value) {
              final trimmed = value.trim();
              var valid = true;
              if (trimmed.isEmpty) {
                _set(field.path, null);
              } else {
                try {
                  final decoded = convert.jsonDecode(trimmed);
                  if (decoded is Json) {
                    _set(field.path, decoded);
                  } else {
                    valid = false;
                  }
                } on FormatException {
                  valid = false;
                }
              }
              setState(() {
                if (valid) {
                  _rowErrors.remove(field.path);
                } else {
                  _rowErrors[field.path] = context.tr('Not valid JSON');
                }
              });
              _changed(value);
            },
          ),
        );
      case 'jsonarray':
        // A raw JSON array (the smart region rules): the model keeps the last
        // decoded list, and unparseable text is flagged invalid instead of
        // silently succeeding.
        final value = _get(field.path);
        final controller = _controller(
          field.path,
          text: value is List ? convert.jsonEncode(value) : '',
        );
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            onChanged: (text) {
              final trimmed = text.trim();
              var valid = true;
              if (trimmed.isEmpty) {
                _set(field.path, null);
              } else {
                try {
                  final decoded = convert.jsonDecode(trimmed);
                  if (decoded is List) {
                    _set(field.path, decoded);
                  } else {
                    valid = false;
                  }
                } on FormatException {
                  valid = false;
                }
              }
              setState(() {
                if (valid) {
                  _rowErrors.remove(field.path);
                } else {
                  _rowErrors[field.path] = context.tr('Not valid JSON');
                }
              });
              _changed(text);
            },
          ),
        );
      case 'headers':
        final map = _get(field.path);
        final text = map is Json
            ? map.entries.map((e) => '${e.key}: ${e.value}').join('\n')
            : '';
        final controller = _controller(field.path, text: text);
        return FormRow(
          title: context.tr(field.label),
          invalid: invalid,
          trailing: FormRowTextField(
            controller: controller,
            onChanged: (value) {
              final headers = <String, dynamic>{};
              var valid = true;
              for (final line in value.split('\n')) {
                if (line.trim().isEmpty) continue;
                final separator = line.indexOf(':');
                final key = separator > 0
                    ? line.substring(0, separator).trim()
                    : '';
                if (key.isEmpty || headers.containsKey(key)) {
                  // A line without a "Key: value" shape, or a duplicate key, used
                  // to be dropped/merged silently; flag it instead of diverging.
                  valid = false;
                  break;
                }
                headers[key] = line.substring(separator + 1).trim();
              }
              setState(() {
                if (valid) {
                  _rowErrors.remove(field.path);
                } else {
                  _rowErrors[field.path] = context.tr(
                    'Invalid or duplicate header (one Key: value per line)',
                  );
                }
              });
              if (valid) {
                _set(field.path, headers.isEmpty ? null : headers);
              }
              _changed(value);
            },
          ),
        );
      default:
        return _valueRow(field);
    }
  }

  Widget _sectionWidget(
    int index,
    int total,
    _Section section,
    String? fallbackTitle,
  ) {
    bool isMux(_Field f) =>
        f.path == 'multiplex' || f.path.startsWith('multiplex.');
    final visibleFields = [
      for (final field in section.fields)
        if (_visible(field)) field,
    ];
    bool isReality(_Field f) => f.path.startsWith('tls.reality.');
    final bodyFields = [
      for (final f in visibleFields)
        if (!isMux(f) && !isReality(f)) f,
    ];
    final realityFields = [
      for (final f in visibleFields)
        if (!isMux(f) && isReality(f)) f,
    ];
    final muxFields = [
      for (final f in visibleFields)
        if (isMux(f)) f,
    ];
    final title = section.title ?? fallbackTitle;
    final parts = <Widget>[
      if (bodyFields.isNotEmpty) _sectionBody(title, bodyFields, index == 0),
      if (realityFields.isNotEmpty)
        _sectionBody(
          'Reality settings',
          realityFields,
          bodyFields.isEmpty && index == 0,
        ),
      if (muxFields.isNotEmpty)
        _sectionBody(
          'Multiplex',
          muxFields,
          bodyFields.isEmpty && realityFields.isEmpty && index == 0,
        ),
    ];
    if (parts.length == 1) return parts.first;
    return Column(children: parts);
  }

  Widget _sectionBody(String? title, List<_Field> fields, bool atTop) {
    final rows = [for (final f in fields) _fieldRow(f)];
    final display = title == 'General' ? 'Server settings' : title;
    return generateSection(
      title: display == null ? null : context.tr(display),
      atTop: atTop,
      items: rows,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        title: context.tr('Edit settings'),
        isLoading: true,
        body: const SizedBox.shrink(),
      );
    }
    if (!_supported) {
      return Scaffold(
        title: context.tr('Edit settings'),
        body: NullStatus(
          label: context.tr('No typed form for this protocol'),
          description: context.tr(
            'Use the node editor to change the configuration text.',
          ),
          illustration: NullStatusIllustration.rules,
        ),
      );
    }
    final issue = _attempted ? _issue : null;
    final schemas = _schemas();
    final visibleSections = [
      for (final section in schemas)
        if (section.fields.any(_visible)) section,
    ];
    final firstUntitled = visibleSections.indexWhere((s) => s.title == null);
    return BoxEditGuard(
      dirty: _dirty && !_saving,
      busy: _saving,
      child: BoxPage(
        title: _formTitle,
        confirmationAction: IconButtonData(
          glyph: AppGlyphs.check,
          tooltip: context.tr('Save'),
          isLoading: _saving,
          onPressed: _saving ? null : _save,
        ),
        error: _error ?? issue?.message ?? _activeRowError?.value,
        loading: _saving,
        absorbing: _saving,
        children: [
          for (var i = 0; i < visibleSections.length; i++)
            _sectionWidget(
              i,
              visibleSections.length,
              visibleSections[i],
              i == firstUntitled ? 'Protocol' : null,
            ),
        ],
      ),
    );
  }
}

/// One typed field at a sing-box JSON [path]; [showIf] keeps the row for the listed values of
/// another path (comma separated).
class _Field {
  const _Field(
    this.path,
    this.label,
    this.kind, {
    this.choices,
    this.required = false,
    this.hint,
    this.showIf,
  });
  final String path;
  final String label;
  final String kind;
  final List<(String, String)>? choices;
  final bool required;
  final String? hint;
  final (String, String)? showIf;
}

class _Section {
  const _Section(this.title, this.fields);
  final String? title;
  final List<_Field> fields;
}
