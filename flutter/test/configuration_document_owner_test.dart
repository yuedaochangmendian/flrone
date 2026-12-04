// The extracted document owner (`ConfigurationDocumentOwner`) — the single writer of
// `documents/profiles.json`, now hosted in the UI engine.
//
// Plain Dart (no platform channel, no libsqlite3): the store's filesystem is
// injected (`MemoryConfigurationStoreFs`) and the document path comes from a
// closure, so every op the Kotlin write bridge and the UI relay deliver is
// checked without a device or a second engine.

import 'dart:convert';
import 'dart:io' as io show Platform;

import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_document_owner.dart';
import 'package:flutter_test/flutter_test.dart';

final String _path =
    '/app/files/documents'
    '${io.Platform.pathSeparator}profiles.json';

Map<String, dynamic> _documentPathAnswer(String directory) => <String, dynamic>{
  'directory': directory,
  'defaultGroupName': 'Default',
};

void main() {
  late MemoryConfigurationStoreFs fs;
  late ConfigurationDocumentOwner owner;
  final refreshes = <int>[];

  setUp(() {
    fs = MemoryConfigurationStoreFs();
    refreshes.clear();
    owner = ConfigurationDocumentOwner(
      () async => _documentPathAnswer('/app/files/documents'),
      refreshCatalog: () async => refreshes.add(refreshes.length),
      storeFs: fs,
    );
  });

  group('ConfigurationDocumentOwner', () {
    test('resolves the store once from the document path fact', () async {
      final svc = await owner.service;
      expect(svc, same(await owner.service));
      final store = await owner.store;
      expect(
        store.path,
        '/app/files/documents'
        '${io.Platform.pathSeparator}profiles.json',
      );
    });

    test('applyDocument allocates ids, persists and invalidates', () async {
      final ack = await owner.applyDocument(<String, dynamic>{
        'replaceAll': false,
        'profiles': [
          {
            'id': -1,
            'type': 'vmess',
            'name': 'node',
            'gid': -2,
            'user_order': 0,
            'outbound_json': '{"tag":"node"}',
          },
        ],
        'groups': [
          {'id': -2, 'name': 'Group', 'display_order': 0},
        ],
        'allocateIds': true,
      });
      expect(ack['ok'], true);
      expect(ack['profileIds']['-1'], greaterThan(0));
      expect(ack['groupIds']['-2'], greaterThan(0));
      expect(fs.files.containsKey(_path), isTrue);
      expect(refreshes, isNotEmpty, reason: 'every owner write invalidates');
      final doc = jsonDecode(fs.files[_path]!) as Map<String, dynamic>;
      expect((doc['profiles'] as List).length, 1);
      expect((doc['groups'] as List).length, 1);
    });

    test('the full relay op set answers through one owner', () async {
      final ack = await owner.applyDocument(<String, dynamic>{
        'replaceAll': true,
        'groups': [
          {'id': 1, 'name': 'G', 'display_order': 0},
        ],
        'profiles': [
          {
            'id': 5,
            'type': 'vmess',
            'name': 'n',
            'gid': 1,
            'user_order': 0,
            'outbound_json': '{}',
          },
        ],
        'nextProfileId': 6,
        'nextGroupId': 2,
      });
      expect(ack['ok'], true);

      final list = await owner.perform('configurationNodeList', null);
      expect(list, isA<Map<dynamic, dynamic>>());

      final reordered = await owner.perform('configurationReorder', {
        'ids': [1],
      });
      expect(reordered, true);

      final cleared = await owner.perform('configurationClearTestResults', {
        'id': 5,
      });
      expect(cleared, true);

      final merged = await owner.perform('profileMergeCreate', {
        'name': 'm',
        'json': '{"a":1}',
      });
      expect(merged, isA<Map<dynamic, dynamic>>());

      expect(() => owner.perform('notAnOp', null), throwsUnsupportedError);
    });

    test('applyRestoredProfiles replaces everything and rescans', () async {
      final answer = await owner.perform('applyRestoredProfiles', {
        'document': <String, dynamic>{
          'profiles': [
            {
              'id': 2,
              'type': 'vmess',
              'name': 'restored',
              'gid': 1,
              'user_order': 0,
              'outbound_json': '{}',
            },
          ],
          'groups': [
            {'id': 1, 'name': 'Restored', 'display_order': 0},
          ],
          'nextProfileId': 3,
          'nextGroupId': 2,
          'replaceAll': true,
        },
      });
      expect(answer, true);
      final doc = jsonDecode(fs.files[_path]!) as Map<String, dynamic>;
      expect((doc['profiles'] as List).single['name'], 'restored');
    });

    test('concurrent first writes share one store resolution', () async {
      final results = await Future.wait([
        owner.perform('configurationNodeList', null),
        owner.perform('configurationNodeList', null),
      ]);
      expect(results.length, 2);
    });

    test('a missing directory fact fails closed', () async {
      final broken = ConfigurationDocumentOwner(
        () async => <String, dynamic>{},
        storeFs: fs,
      );
      await expectLater(
        broken.perform('configurationNodeList', null),
        throwsStateError,
      );
    });

    test('dispose releases the store', () async {
      await owner.service;
      owner.dispose();
      // A second dispose is a no-op, not a crash.
      owner.dispose();
    });
  });
}
