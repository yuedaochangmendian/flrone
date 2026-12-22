// The one-file diagnostics bundle: what the Logs page's "Export diagnostics"
// writes when a report needs more than the log tail alone.
//
// The bundle is a single structured text file, not a zip. dart:io ships only
// raw zlib/gzip codecs — no zip container writer — and the existing save path
// (`document.save` → SAF) carries UTF-8 text, so a hand-rolled archive (central
// directory + CRC32) would be a new binary format with nothing on the user's
// side to open it. The sections below are the structure.
//
// Redaction is layered:
//   1. The settings section is a strict allow-list: only the non-sensitive,
//     non-location keys below are ever included; everything else is omitted.
//   2. Free-text sections (the log tail, the crash record) pass through
//     [scrubDiagnosticsLine], which drops URL credentials, whole URLs and
//     secret-shaped key/value pairs — the classes the native LogRedactor
//     targets, kept in Dart so the guarantee is testable without a device —
//     and then through the host's LogRedactor via `text.redact`.
//   3. Structured metadata sections (app, device, config, memory, settings)
//     keep their fixed labels and values: the host LogRedactor's BASE64 rule
//     turns mixed-case identifiers such as `versionName` or `configFingerprint`
//     into `<key>`, which would erase the very facts the bundle exists to carry.
//     The bundle is saved with `redact: false`; the caller must not run a
//     blanket host pass over it.
//
// Every section degrades independently: a fact the host or the core cannot
// answer becomes an `unavailable` note and never fails the export.

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import '../box.dart';
import '../core/kernel_memory.dart';
import '../data/configuration_document_status.dart';
import '../data/configuration_store.dart' show profilesDocumentVersion;
import 'subscription_transport.dart' show SubscriptionHttpTransport;

/// The bytes the log tail may occupy in the bundle (from the newest end).
const int diagnosticsLogTailBytes = 512 * 1024;

/// The newest log lines the bundle keeps, whatever their byte size.
const int diagnosticsLogTailLines = 4000;

/// Hard ceiling for the whole bundle; the tail shrinks to respect it.
const int diagnosticsBundleMaxBytes = 4 * 1024 * 1024;

/// The settings keys the bundle includes. Everything not listed here is
/// omitted — an allow-list cannot be defeated by a key the redactor has never
/// seen, which is why the deny-list shape was not used for this section. Only
/// booleans, integers and enum strings qualify: no server, credential or rule
/// content.
const Set<String> diagnosticsSettingsAllowList = {
  // General / service
  'serviceMode',
  'rememberEnable',
  'hideFromRecentApps',
  'meteredNetwork',
  'networkChangeResetConnections',
  'wakeResetConnections',
  'skipDeleteConfirmation',
  'updateCheckAuto',
  'startWithoutRuleSets',
  'allowBetaUpdate',
  'showDirectSpeed',
  'showGroupInNotification',
  'showProxySpeed',
  'showTrafficTotal',
  // Inbound / TUN
  'inboundSocksPort',
  'disableMixedInbound',
  'randomInboundPort',
  'inboundAuth',
  'coreDnsInPort',
  'allowLan',
  'appendHttpProxy',
  'vpnMtu',
  'vpnIpv6',
  'enableTunRouting',
  'vpnAllowBypass',
  // Routing / WARP / DNS on-off switches and enum picks only
  'adblockEnable',
  'enableWarp',
  'remoteDnsDisableIpv6',
  'directDnsDisableIpv6',
  'enableDnsRouting',
  'fakeDns',
  'fakeipDisableIpv6',
  'dnsUseHosts',
  'dnsPredefinedEnable',
  'dnsPersistCache',
  'dnsReverseMapping',
  // Logs
  'logLevel',
};

/// Words whose `key: value` / `key=value` shape in free text names a secret.
/// `\b` keeps it off mid-word matches ("bypass" is not read as "pass"), while
/// the trailing `[\w-]*` still catches derivatives (authorize, passwords…).
/// No lookbehind and no inline flags: Dart's RegExp rejects both; the case
/// fold goes through the constructor.
final RegExp _secretKey = RegExp(
  // Optional quotes around the key cover JSON-shaped crash/log lines
  // ("password": "…"), and the word-character prefix covers names such as
  // webdavPassword or inboundPassword. The bare `pass` alternative is
  // boundary-anchored and separate: putting it in the prefixed group would
  // read the allow-listed `vpnAllowBypass` as a secret.
  r'\b"?'
  r'((?:[\w-]*(?:passphrase|password|passwd|secret|token|psk|bduss|stoken|credential|api[_-]?key|auth)[\w-]*)|(?:inbound|webdav|remote|local|socks|http|proxy|api)pass[\w-]*|pass)'
  r'"?\s*([:=]\s*)'
  r'("[^"]*"|\[[^\]]*\]|\{[^}]*\}|\S+)',
  caseSensitive: false,
);

/// The scrub a free-text bundle line goes through before it is written: the
/// subscription transport's error redaction (URL credentials, then whole URLs)
/// followed by the secret-shaped key/value pairs.
String scrubDiagnosticsLine(String line) {
  final scrubbed = SubscriptionHttpTransport.redact(line);
  return scrubbed.replaceAllMapped(_secretKey, (match) {
    final key = match[1] ?? '';
    final separator = match[2] ?? '=';
    return '$key$separator<redacted>';
  });
}

/// Renders one settings value the way the bundle writes it: booleans, numbers
/// and plain strings as-is, lists as comma-joined items, anything else omitted.
String? diagnosticsSettingValue(Object? value) {
  if (value is bool || value is num) return '$value';
  if (value is String && value.isNotEmpty) return value;
  if (value is List && value.isNotEmpty) {
    final items = [
      for (final item in value)
        if (item is bool || item is num || item is String) '$item',
    ];
    return items.isEmpty ? null : items.join(', ');
  }
  return null;
}

/// The `[memory]` section's lines from the `memoryMetrics` reply: the MemStats
/// fields, the scheduler's goroutine count and the instance facts. Public
/// because the renderer carries the wire contract (heap/goroutines/instance
/// facts) and is pinned by tests without a core.
String diagnosticsMemoryLines(KernelRuntimeMetrics metrics) => [
  'heapAllocBytes: ${metrics.heapAlloc}',
  'heapInuseBytes: ${metrics.heapInuse}',
  'heapIdleBytes: ${metrics.heapIdle}',
  'heapReleasedBytes: ${metrics.heapReleased}',
  'sysBytes: ${metrics.sys}',
  'gcCycles: ${metrics.numGC}',
  'goroutines: ${metrics.goroutines}',
  'instanceStarted: ${metrics.instanceStarted}',
  'instanceIdle: ${metrics.instanceIdle}',
  'activeConnections: ${metrics.activeConnections}',
].join('\n');

/// Builds the bundle text. The log tail is passed in by the page — it owns the
/// merged rows and the exact line format its own export uses.
class DiagnosticsBundleBuilder {
  DiagnosticsBundleBuilder({
    required this.box,
    this.logTail = '',
    this.now,
    this.localeName,
  });

  /// The controller the page already holds: version facts, settings, document
  /// status, the action bus and the host channel all read through it.
  final BoxController box;

  /// The log tail lines in the logs page's export format
  /// (`HH:mm:ss.SSS message`), oldest first.
  final String logTail;

  final DateTime Function()? now;

  /// Test seam; production reads `Platform.localeName`.
  final String? localeName;

  /// `Flrone-diagnostics-20261130-124500.log` — the `.log` suffix gets the
  /// save dialog's text/plain treatment, like the plain log export.
  static String fileName(DateTime at) {
    String two(int value) => value.toString().padLeft(2, '0');
    return 'Flrone-diagnostics-'
        '${at.year}${two(at.month)}${two(at.day)}-'
        '${two(at.hour)}${two(at.minute)}${two(at.second)}.log';
  }

  /// The whole bundle text. Never throws: a failing section degrades to an
  /// `unavailable` note, and only the log tail's capping can lose content.
  Future<String> build() async {
    final at = now?.call() ?? DateTime.now();
    var tail = _tail(logTail, diagnosticsLogTailBytes);
    var bundle = await _assemble(at, tail);
    final bytes = _byteLength(bundle);
    if (bytes > diagnosticsBundleMaxBytes) {
      // The tail is the only section that may shrink: give it what the rest
      // of the bundle leaves of the ceiling, and rebuild once.
      final budget = math.max(
        0,
        diagnosticsBundleMaxBytes - (bytes - _byteLength(tail)),
      );
      tail = _tail(logTail, budget);
      bundle = await _assemble(at, tail);
    }
    // Every free-text section went through the host's own redactor as it was
    // assembled, so the caller saves with `redact: false`. A blanket pass at save
    // time would redact [settings] too, and its long camelCase keys are exactly
    // what the BASE64 rule turns into <key> — the section that names the setting
    // behind a failure was the one it destroyed.
    return bundle;
  }

  Future<String> _assemble(DateTime at, String tail) async {
    // Structured sections (app/device/config/memory/settings) keep their fixed
    // labels and values: the host LogRedactor's BASE64 rule would rewrite
    // mixed-case labels such as `versionName` or `heapAllocBytes` to `<key>`.
    // Only free text (the crash record and the log tail) goes through the host
    // redactor, which covers what the Dart scrub does not: bare public IPs,
    // domains, UUIDs and base64 blobs.
    final logs = tail.split('\n').map(scrubDiagnosticsLine).join('\n');
    Future<String> host(String name, Future<String> Function() body) async =>
        box.textRedact(await _section(name, body));
    return [
      _header(at),
      await _section('app', _appSection),
      await _section('device', _deviceSection),
      await _section('config', _configSection),
      await _section('memory', _memorySection),
      await host('crash', _crashSection),
      await _section('settings', _settingsSection, scrub: false),
      '[logs]\n${await box.textRedact(logs)}\n',
    ].join('\n');
  }

  // --- sections ------------------------------------------------------------

  String _header(DateTime at) => [
    '# Flrone diagnostics bundle',
    'generated: ${at.toIso8601String()}',
    'note: credentials, subscription URLs and tokens are excluded; sections '
        'the app cannot read say so instead of failing the export',
    '',
  ].join('\n');

  /// One section under its heading; a failure becomes the section's body, with
  /// its own text scrubbed (a transport error can quote a URL). Every section
  /// except [scrub] == false goes through the line scrub here, which keeps the
  /// exemption a property of the assembly order rather than of the content.
  Future<String> _section(
    String name,
    Future<String> Function() body, {
    bool scrub = true,
  }) async {
    String content;
    try {
      content = await body();
    } catch (error) {
      content = 'unavailable: ${scrubDiagnosticsLine('$error')}';
    }
    if (scrub) {
      content = content.split('\n').map(scrubDiagnosticsLine).join('\n');
    }
    return '[$name]\n$content\n';
  }

  /// versionName comes from the host's `ready` payload; the rest (versionCode,
  /// flavor) from `diagnostics.facts`.
  Future<String> _appSection() async {
    final lines = <String>[
      'versionName: ${box.version}',
      'coreVersion: ${box.coreVersion}',
      'coreRef: ${box.coreRef}',
      'locale: ${localeName ?? Platform.localeName}',
    ];
    final facts = await _facts();
    for (final key in ['versionCode', 'flavor']) {
      final value = facts[key];
      if (value != null) lines.add('$key: $value');
    }
    return lines.join('\n');
  }

  Future<String> _deviceSection() async {
    final facts = await _facts();
    final lines = <String>[];
    for (final key in ['manufacturer', 'model', 'sdk', 'abi']) {
      final value = facts[key];
      if (value != null && '$value'.isNotEmpty) lines.add('$key: $value');
    }
    if (lines.isEmpty) {
      return 'unavailable: the host did not report device facts';
    }
    return lines.join('\n');
  }

  /// Applied-config fingerprint/revision and the document row counts: enough
  /// to see "the running config predates the edit" without any config content.
  Future<String> _configSection() async {
    final status = await box.profileDocumentStatus();
    final counts = switch (status) {
      ConfigurationDocumentOk(:final profiles, :final groups) =>
        'profiles: $profiles\ngroups: $groups',
      _ => 'profiles: unavailable\ngroups: unavailable',
    };
    final facts = await _facts();
    return [
      counts,
      'schemaVersion: $profilesDocumentVersion',
      'configFingerprint: ${facts['configFingerprint'] ?? 'none'}',
      'appliedFingerprint: ${facts['appliedFingerprint'] ?? 'none'}',
    ].join('\n');
  }

  Future<String> _memorySection() async =>
      diagnosticsMemoryLines(await box.memoryMetrics());

  /// The newest durable crash record, if one is kept.
  Future<String> _crashSection() async {
    final list = await box.call('crashes.list');
    final records = [if (list is List) ...list];
    if (records.isEmpty) return 'none kept';
    final name = '${jsonOf(records.first)['name'] ?? ''}';
    if (name.isEmpty) return 'none kept';
    final record = jsonOf(await box.call('crashes.read', {'name': name}));
    // The record's stack trace is free text: scrub it here; the [crash]
    // section is one of the two that still goes through the host redactor.
    return [
      'record: $name',
      for (final line in '${record['content']}'.split('\n'))
        scrubDiagnosticsLine(line),
    ].join('\n');
  }

  Future<String> _settingsSection() async {
    final settings = jsonOf(box.settings);
    final lines = <String>[];
    for (final key in diagnosticsSettingsAllowList) {
      if (!settings.containsKey(key)) continue;
      final value = diagnosticsSettingValue(settings[key]);
      if (value != null) lines.add('$key: $value');
    }
    lines.sort();
    return lines.isEmpty
        ? 'unavailable: no settings were readable'
        : lines.join('\n');
  }

  // --- tail capping ---------------------------------------------------------

  /// The newest [diagnosticsLogTailLines] lines that fit in [budget] bytes,
  /// oldest first: drop from the head until both caps hold. The lines arrive
  /// as the page's export writes them; the bundle scrubs and host-redacts the
  /// free-text tail before writing it.
  String _tail(String tail, int budget) {
    var lines = tail.isEmpty ? const <String>[] : tail.split('\n');
    if (lines.length > diagnosticsLogTailLines) {
      lines = lines.sublist(lines.length - diagnosticsLogTailLines);
    }
    while (lines.isNotEmpty && _byteLength(lines.join('\n')) > budget) {
      lines = lines.sublist(1);
    }
    return lines.join('\n');
  }

  // --- host facts -----------------------------------------------------------

  /// `diagnostics.facts` is one host read for everything Dart cannot derive
  /// (versionCode, flavor, device build facts, the applied-config stamps).
  /// Cached: the three sections share one call.
  Future<Map<String, dynamic>> _facts() async {
    if (_factsCache != null) return _factsCache!;
    _factsCache = jsonOf(await box.call('diagnostics.facts'));
    return _factsCache!;
  }

  Map<String, dynamic>? _factsCache;
}

int _byteLength(String text) => utf8.encode(text).length;

/// `json` without importing the box barrel again: same normalization contract
/// (StandardMessageCodec maps arrive as `Map<Object?, Object?>`).
Map<String, dynamic> jsonOf(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) {
    return {
      for (final entry in value.entries)
        '${entry.key}': _normalized(entry.value),
    };
  }
  return <String, dynamic>{};
}

Object? _normalized(Object? value) {
  if (value is Map) return jsonOf(value);
  if (value is List) return [for (final item in value) _normalized(item)];
  return value;
}
