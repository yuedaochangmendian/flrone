// ProfilesDocument schema. Split from configuration_store_test.dart; assertions are unchanged.

import 'dart:convert';

import 'package:flrone/data/configuration_store.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/configuration_store_support.dart';

void main() {
  group('ProfilesDocument schema', () {
    test('profiles carry every container column with the exact names', () {
      final row = profileRow(7);
      final json = row.toJson();
      expect(
        json.keys.toSet(),
        NodeRow.columns.toSet(),
        reason: 'NodeRow.toJson must mirror the ProxyEntity columns exactly',
      );
      expect(json['id'], 7);
      expect(json['user_order'], 0);
      expect(json['traffic_dl'], 100);
      expect(json['traffic_up'], 200);
      expect(json['outbound_json'], contains('vmess'));
    });

    test('groups carry every ProxyGroup column with the exact names', () {
      final json = groupRow(1).toJson();
      expect(json.keys.toSet(), ConfigurationRow.columns.toSet());
      expect(ConfigurationRow.columns, contains('import_sub_route'));
      expect(ConfigurationRow.columns, contains('column_width_json'));
      expect(ConfigurationRow.columns.length, 23);
    });

    test('the single-node container carries a document-only flag', () {
      // A normal group's row keeps exactly the container columns.
      expect(groupRow(1).toJson().containsKey('single'), isFalse);
      expect(ConfigurationRow.columns, isNot(contains('single')));

      final container = ConfigurationRow(id: 2, name: 'Default', single: true);
      final json = container.toJson();
      expect(json['single'], isTrue);
      expect(ConfigurationRow.fromJson(json).single, isTrue);
      expect(ConfigurationRow.fromJson(groupRow(1).toJson()).single, isFalse);
      // A patch that does not mention the flag must keep it (the marker cannot
      // be lost by an unrelated group edit).
      expect(container.applyPatch({'name': 'Renamed'}).single, isTrue);
    });

    test('document roundtrips profiles, groups and next ids', () async {
      final fs = MemoryConfigurationStoreFs();
      final store = ConfigurationStore(path: profilesPath, fs: fs);
      final doc = ProfilesDocument(
        nextProfileId: 9,
        nextGroupId: 3,
        profiles: [profileRow(7), profileRow(8)],
        groups: [groupRow(1, order: 0), groupRow(2, order: 1)],
      );
      await store.replaceAll(doc);
      // read back through a fresh store to prove the bytes, not the cache
      final restored = await ConfigurationStore(
        path: profilesPath,
        fs: fs,
      ).document;
      expect(restored.profiles.length, 2);
      expect(restored.groups.length, 2);
      expect(restored.nextProfileId, 9);
      expect(restored.nextGroupId, 3);
      expect(restored.profiles.first.name, 'node-7');
      expect(restored.groups.last.displayOrder, 1);
    });

    test(
      'JSON envelope uses version/name/next ids and container table names',
      () {
        final json = ProfilesDocument(
          nextProfileId: 5,
          nextGroupId: 2,
          profiles: [profileRow(1)],
          groups: [groupRow(1)],
        ).toJson();
        expect(json['version'], profilesDocumentVersion);
        expect(json['name'], 'profiles');
        expect(json['nextProfileId'], 5);
        expect(json['nextGroupId'], 2);
        expect(json['profiles'], isA<List>());
        expect(json['groups'], isA<List>());
      },
    );

    test('a wrong version is rejected, not silently upgraded', () {
      final fs = MemoryConfigurationStoreFs();
      fs.files[profilesPath] = jsonEncode({
        'version': 999,
        'profiles': [],
        'groups': [],
      });
      final store = ConfigurationStore(path: profilesPath, fs: fs);
      expect(store.document, throwsA(isA<ConfigurationStoreFormatException>()));
    });
  });
}
