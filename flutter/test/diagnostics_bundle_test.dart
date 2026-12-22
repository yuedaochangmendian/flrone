// The diagnostics bundle's contract, pinned without a device:
//   - the redaction: a fixture full of fake credentials (a BDUSS-style cookie,
//     a WebDAV password, an inbound password, a subscription URL with basic
//     auth and a token, a secret-shaped key/value in free text) never reaches
//     the bundle text;
//   - the contents: every section the Logs page promises, from the fixed host
//     facts down to the settings allow-list;
//   - the bounds: the log tail keeps the newest lines within the line and byte
//     caps, and the whole bundle stays under its ceiling.

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/box.dart';
import 'package:flrone/core/kernel_memory.dart';
import 'package:flrone/data/configuration_document_status.dart';
import 'package:flrone/services/diagnostics_bundle.dart';

void main() {
  // The fixture: every value below is fake, and none of it may ever appear in
  // the bundle under any section.
  const bduss = 'FAKE-BDUSS-0123456789abcdefg';
  const webdavPassword = 'fake-webdav-password';
  const inboundPassword = 'fake-inbound-password';
  const subscriptionUrl =
      'https://reporter:hunter2@example.com/sub?token=abc123';
  const crashToken = 'crash-secret-9876';

  final channel = MethodChannel('test.diagnostics');
  late StreamController<dynamic> events;
  late TestDefaultBinaryMessengerBinding binding;

  /// The channel replies; overridable per test through the fields below.
  Map<String, Object?> factsReply = {
    'versionCode': 42,
    'flavor': 'oss',
    'manufacturer': 'TestMfg',
    'model': 'TestModel 7',
    'sdk': 35,
    'abi': 'arm64-v8a',
    'appliedFingerprint': '1024:1699999999|-|512:1699999998|profile=3',
    'configFingerprint': '2048:1699999999|512:1699999998|profile=3',
  };
  Object? crashesReply = const [
    {'name': 'crash-20261130-120000-00001-0001.log', 'size': 128, 'time': 1},
  ];
  String crashContent = [
    'time: 2026-11-30-12-00-00',
    'thread: main',
    'version: 9.9.9 (42)',
    'java.net.ConnectException: failed at $subscriptionUrl',
    'auth: $crashToken',
    '  at io.flrone.FlroneActivity.onCreate(FlroneActivity.kt:88)',
  ].join('\n');
  Map<String, Object?> preferencesReply = {
    // The WebDAV account is the one preference that carries a credential.
    'webdavAccount': {
      'server': 'https://dav.example.com/flrone',
      'user': 'reporter',
      'password': webdavPassword,
    },
  };
  Map<String, Object?> settingsReply = {
    'logLevel': 'info',
    'inboundPass': inboundPassword,
    'remoteDns': 'https://dns.example.com/resolve',
    'vpnAllowBypass': true,
    'inboundAuth': true,
    'inboundSocksPort': 2080,
  };

  // Every payload the bundle hands the host redactor, in order.
  List<String> redactCalls = [];

  setUp(() {
    redactCalls = [];
    binding =
        TestWidgetsFlutterBinding.ensureInitialized()
            as TestDefaultBinaryMessengerBinding;
    events = StreamController<dynamic>.broadcast();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'ready') {
        return {
          'version': '9.9.9-test',
          'coreVersion': 'core-1.2.3',
          'coreRef': 'abc1234def5678',
          'dashboard': {'status': 'Stopped'},
          'preferences': preferencesReply,
          'settings': settingsReply,
        };
      }
      if (call.method == 'text.redact') {
        final content = call.arguments['content'] as String? ?? '';
        redactCalls.add(content);
        return content;
      }
      if (call.method == 'diagnostics.facts') return factsReply;
      if (call.method == 'crashes.list') return crashesReply;
      if (call.method == 'crashes.read') {
        return {'name': call.arguments['name'], 'content': crashContent};
      }
      return null;
    });
  });

  tearDown(() async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    await events.close();
  });

  BoxController buildBox() => BoxController(
    channel: channel,
    events: events.stream,
    configurationDocumentStatusFn: () async =>
        const ConfigurationDocumentOk(profiles: 3, groups: 2),
  );

  /// The bundle for a fixed tail, built after the controller read `ready`.
  Future<String> bundle(String tail, {BoxController? controller}) async {
    final box = controller ?? buildBox();
    await box.initialize();
    return DiagnosticsBundleBuilder(
      box: box,
      logTail: tail,
      now: () => DateTime(2026, 11, 30, 12, 45, 0),
      localeName: 'en_US',
    ).build();
  }

  test('the file name is the diagnostics stamp with a text extension', () {
    expect(
      DiagnosticsBundleBuilder.fileName(DateTime(2026, 11, 30, 9, 5, 3)),
      'Flrone-diagnostics-20261130-090503.log',
    );
  });

  test('every section is present with its facts', () async {
    final text = await bundle('12:00:00.000 INFO[0001] started');
    // App facts, from `ready` and `diagnostics.facts`.
    expect(text, contains('versionName: 9.9.9-test'));
    expect(text, contains('coreVersion: core-1.2.3'));
    expect(text, contains('coreRef: abc1234def5678'));
    expect(text, contains('locale: en_US'));
    expect(text, contains('versionCode: 42'));
    expect(text, contains('flavor: oss'));
    // Device facts.
    expect(text, contains('manufacturer: TestMfg'));
    expect(text, contains('model: TestModel 7'));
    expect(text, contains('sdk: 35'));
    expect(text, contains('abi: arm64-v8a'));
    // Config facts: row counts, the schema version, the two stamps.
    expect(text, contains('profiles: 3'));
    expect(text, contains('groups: 2'));
    expect(text, contains('schemaVersion: 1'));
    expect(
      text,
      contains('configFingerprint: 2048:1699999999|512:1699999998|profile=3'),
    );
    expect(
      text,
      contains(
        'appliedFingerprint: 1024:1699999999|-|512:1699999998|profile=3',
      ),
    );
    // Settings: the allow-listed ones only.
    expect(text, contains('logLevel: info'));
    expect(text, contains('inboundSocksPort: 2080'));
    // The crash record and the log tail land under their headings.
    expect(text, contains('record: crash-20261130-120000-00001-0001.log'));
    expect(text, contains('at io.flrone.FlroneActivity.onCreate'));
    expect(text, contains('[logs]\n12:00:00.000 INFO[0001] started'));
    // The sections the test environment cannot answer are the only failures.
    expect(text, contains('[memory]\nunavailable:'));
  });

  test('the memory section renders the memoryMetrics wire fields', () {
    final lines = diagnosticsMemoryLines(
      const KernelRuntimeMetrics(
        heapAlloc: 1024,
        heapInuse: 2048,
        heapIdle: 4096,
        heapReleased: 512,
        sys: 8192,
        numGC: 7,
        goroutines: 42,
        instanceStarted: true,
        instanceIdle: true,
        activeConnections: 5,
      ),
    );
    expect(lines, contains('goroutines: 42'));
    expect(lines, contains('instanceStarted: true'));
    expect(lines, contains('instanceIdle: true'));
    expect(lines, contains('activeConnections: 5'));
    expect(lines, contains('heapAllocBytes: 1024'));
    // The parser keeps the same two fields from a raw reply.
    final parsed = KernelRuntimeMetrics.fromJson({
      'instanceStarted': true,
      'instanceIdle': false,
      'activeConnections': 9,
    });
    expect(parsed.instanceIdle, isFalse);
    expect(parsed.activeConnections, 9);
    final empty = KernelRuntimeMetrics.fromJson(null);
    expect(empty.instanceIdle, isFalse);
    expect(empty.activeConnections, 0);
  });

  test(
    'no fixture credential, password or URL ever reaches the bundle',
    () async {
      final tail = [
        '12:00:00.000 INFO[0001] fetch $subscriptionUrl',
        '12:00:01.000 INFO[0002] login password=hunter2 ok',
      ].join('\n');
      final text = await bundle(tail);
      for (final secret in [
        bduss,
        webdavPassword,
        inboundPassword,
        crashToken,
        subscriptionUrl,
        'hunter2',
        'reporter:hunter2',
        'example.com',
        'token=abc123',
      ]) {
        expect(text, isNot(contains(secret)), reason: 'leaked: $secret');
      }
      // The redacted shapes are what the sections carry instead.
      expect(text, contains('<url>'));
      expect(text, contains('password=<redacted>'));
      expect(text, contains('auth: <redacted>'));
    },
  );

  // The host redactor's BASE64 rule turns any 11+ char mixed-case token into
  // <key>, which is exactly what a long camelCase label or setting name is.
  // Running it over structured sections destroyed the facts the bundle exists
  // to carry, so only free text (crash record and log tail) goes through it.
  test('the host redactor sees only free text, never structured sections', () async {
    final text = await bundle('20:00:00.000 [Info] dial tcp example.com:443');
    expect(redactCalls, isNotEmpty);
    // Both free-text sections went through it.
    expect(redactCalls.any((c) => c.contains('dial tcp')), isTrue);
    expect(
      redactCalls.any((c) => c.contains('io.flrone.FlroneActivity')),
      isTrue,
    );
    // No payload carried a structured section's fixed labels or settings keys.
    for (final payload in redactCalls) {
      expect(payload, isNot(contains('versionName:')));
      expect(payload, isNot(contains('configFingerprint:')));
      expect(payload, isNot(contains('heapAllocBytes:')));
      expect(payload, isNot(contains('vpnAllowBypass')));
      expect(payload, isNot(contains('inboundSocksPort')));
    }
    // And the structured metadata survived into the bundle unredacted.
    expect(text, contains('versionName: 9.9.9-test'));
    expect(text, contains('configFingerprint: 2048:1699999999'));
    expect(text, contains('vpnAllowBypass: true'));
    expect(text, contains('inboundSocksPort: 2080'));
  });

  test('the settings allow-list is the only settings surface', () async {
    final text = await bundle('');
    // Deny by omission: keys outside the allow-list do not appear at all —
    // not their names, not their values.
    expect(text, isNot(contains('remoteDns')));
    expect(text, isNot(contains('inboundPass')));
    expect(text, isNot(contains('webdavAccount')));
    // Allowed keys keep their values; the scrub does not read "bypass" as
    // "pass", and an "auth"-suffixed boolean stays put in the Dart output.
    expect(text, contains('vpnAllowBypass: true'));
    expect(text, contains('inboundAuth: true'));
    // The host-side stamp never turns into a URL, so the URL pass cannot
    // mangle the fingerprints.
    expect(text, contains('1024:1699999999'));
  });

  test(
    'a missing host answer degrades its section, never the export',
    () async {
      factsReply = const {};
      crashesReply = null;
      final text = await bundle('');
      // The device section says why instead of printing empty keys, and the
      // app section simply omits the facts the host did not send.
      expect(text, isNot(contains('versionCode:')));
      expect(text, isNot(contains('model:')));
      expect(text, contains('the host did not report device facts'));
      expect(text, contains('[crash]\nnone kept'));
      expect(text, contains('[memory]\nunavailable:'));
    },
  );

  test('the log tail keeps the newest lines within the line cap', () async {
    final lines = [
      for (var index = 0; index < diagnosticsLogTailLines + 500; index++)
        '12:${(index ~/ 60) % 60}:${index % 60}.000 INFO[0001] line $index',
    ];
    final text = await bundle(lines.join('\n'));
    final logs = text
        .split('[logs]\n')
        .last
        .split('\n')
        .where((line) => line.startsWith('12:'))
        .toList();
    expect(logs, hasLength(diagnosticsLogTailLines));
    // The head fell off, the newest stayed.
    expect(logs.first, contains('line 500'));
    expect(logs.last, contains('line ${lines.length - 1}'));
  });

  test('the log tail shrinks to the byte cap from the oldest end', () async {
    const chunk =
        'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'
        'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'
        'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'
        'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx';
    final lines = [
      for (var index = 0; index < 4096; index++) 'line $index $chunk',
    ];
    final text = await bundle(lines.join('\n'));
    final logs = text
        .split('[logs]\n')
        .last
        .split('\n')
        .where((line) => line.startsWith('line '))
        .toList();
    expect(
      utf8.encode(logs.join('\n')).length,
      lessThanOrEqualTo(diagnosticsLogTailBytes),
    );
    expect(logs.last, contains('line ${lines.length - 1}'));
  });

  test('the scrub reads the transport redaction and the secret pairs', () {
    // The transport helper is the URL pass; the bundle adds the secret
    // key/value pass on top.
    expect(
      scrubDiagnosticsLine('dial https://user:pass@host.example/sub?token=x'),
      'dial <url>',
    );
    expect(scrubDiagnosticsLine('password=hunter2'), 'password=<redacted>');
    expect(scrubDiagnosticsLine('token: "abc"'), 'token: <redacted>');
    // JSON-shaped keys and prefixed names are the shapes a crash record or a
    // log line actually carries; both used to slip past the pattern.
    expect(
      scrubDiagnosticsLine('{"password":"hunter2"}'),
      isNot(contains('hunter2')),
    );
    expect(
      scrubDiagnosticsLine('webdavPassword=fake-pass'),
      isNot(contains('fake-pass')),
    );
    expect(
      scrubDiagnosticsLine('X-BDUSS: FAKE-BDUSS-1'),
      isNot(contains('FAKE-BDUSS-1')),
    );
    expect(
      scrubDiagnosticsLine('authorization: Bearer xyz'),
      'authorization: <redacted> xyz',
    );
    // Words that merely contain a sensitive substring are left alone.
    expect(
      scrubDiagnosticsLine('vpnAllowBypass: true'),
      'vpnAllowBypass: true',
    );
    expect(scrubDiagnosticsLine('the pass ran fine'), 'the pass ran fine');
    expect(
      scrubDiagnosticsLine('authorized callers: 3'),
      'authorized callers: 3',
    );
  });
}
