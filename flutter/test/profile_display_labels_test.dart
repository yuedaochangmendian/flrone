// The cross-language label fixture, shared verbatim with
// app/src/test/java/io/flrone/bridge/ProfileDisplayLabelsFixtureTest.kt.
//
// The Dart document store renders its node rows from a second table
// (`_typeLabels`/`_nodeType` in configuration_document_service.dart) because it
// runs without the Kotlin row reader, so that copy cannot be folded away. This
// test drives the real service over the real in-memory store and asserts the
// same fixture the Kotlin suite asserts: `dartLabel` is what `nodeList()`
// renders today, `kotlinLabel` is what StoredProfile renders. The rows where the
// two differ (seven unlabelled protocol types, two `custom` fallbacks, and a
// document the Kotlin reader cannot parse) are recorded in the fixture, so a
// label change on either side fails one suite until the fixture records it.
//
// The fixture lives at app/src/test/resources/ because the Kotlin unit tests own
// that directory; `flutter test` runs with `flutter/` as its working directory,
// so it is read through `../app/src/test/resources`.
import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_document_service.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flutter_test/flutter_test.dart';

const _fixturePath = '../app/src/test/resources/profile-display-labels.json';

const _profilesPath = '/app/files/documents/profiles.json';

ConfigurationDocumentService _service(ConfigurationStore store) =>
    ConfigurationDocumentService(
      storeSource: ConfigurationStoreSource(
        resolvePath: () async => <String, Object?>{'path': '/app/databases/sager_net.db'},
        store: store,
      ),
      refreshCatalog: () async {},
      repositionTestResults: (_) async {},
      beginGroupEdit: (_) async {},
      rescheduleSubscriptions: (_) async {},
      readRouteObject: (_) async => null,
      readDefaultGroupName: () async => 'Default',
    );

List<Map<String, dynamic>> _rows() {
  final file = File(_fixturePath);
  expect(
    file.existsSync(),
    isTrue,
    reason: 'the shared fixture must stay at $_fixturePath (the Kotlin suite reads the same file)',
  );
  return (jsonDecode(file.readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();
}

void main() {
  test('the fixture records every known type and both fallback shapes', () {
    final types = <String>{for (final row in _rows()) row['type'] as String};
    for (final type in <String>[
      'socks',
      'http',
      'shadowsocks',
      'vmess',
      'vless',
      'trojan',
      'hysteria',
      'tuic',
      'juicity',
      'trusttunnel',
      'anytls',
      'mieru',
      'snell',
      'shadowtls',
      'wireguard',
      'masque',
      'openvpn',
      'openconnect',
      'ssh',
      'naive',
      'chain',
      'autoselector',
      'direct',
      'custom',
    ]) {
      expect(types, contains(type), reason: 'the fixture must cover $type');
    }
    expect(types, contains('hysteria2'));
    expect(types, contains('openvpn-client'));
    expect(types, contains('xrayvless'));
  });

  test('nodeList renders the fixture dartLabel for every row', () async {
    final rows = _rows();
    final store = ConfigurationStore(
      path: _profilesPath,
      fs: MemoryConfigurationStoreFs(),
    );
    await store.replaceAll(
      ProfilesDocument(
        groups: <ConfigurationRow>[
          const ConfigurationRow(id: 1, name: 'Single', single: true),
        ],
        profiles: <NodeRow>[
          for (var index = 0; index < rows.length; index++)
            NodeRow(
              id: index + 1,
              gid: 1,
              userOrder: index,
              type: rows[index]['type'] as String,
              name: 'node-${index + 1}',
              outboundJson: (rows[index]['outboundJson'] as String?) ?? '',
              latency: index,
              latencyAt: index,
            ),
        ],
      ),
    );

    final answer = await _service(store).nodeList();
    final rendered = <int, Object?>{
      for (final node in (answer['nodes'] as List))
        (node as Map<String, dynamic>)['id'] as int: node['type'],
    };
    expect(rendered, hasLength(rows.length));

    for (var index = 0; index < rows.length; index++) {
      final row = rows[index];
      expect(
        rendered[index + 1],
        row['dartLabel'],
        reason:
            'row $index (${row['type']}): $row',
      );
    }
  });

  test('the fixture names the rows the two implementations disagree on', () {
    final differing = _rows()
        .where((row) => row['kotlinLabel'] != row['dartLabel'])
        .toList();
    // The deliberate divergence is exactly the unlabelled protocol types, the
    // custom fallback and the unparsable-document row; keeping this set pinned
    // stops one side from quietly "fixing" a difference the other side still
    // renders.
    expect(
      differing.map((row) => '${row['type']}:${row['kotlinLabel']}>${row['dartLabel']}'),
      unorderedEquals(<String>[
        'juicity:Juicity>juicity',
        'trusttunnel:TrustTunnel>trusttunnel',
        'mieru:Mieru>mieru',
        'wireguard:WireGuard>wireguard',
        'masque:MASQUE>masque',
        'openvpn:OpenVPN>openvpn',
        'openconnect:OpenConnect>openconnect',
        'custom:custom>Custom',
        'custom:custom>Custom',
        'trojan:trojan>Trojan',
      ]),
    );
  });
}
