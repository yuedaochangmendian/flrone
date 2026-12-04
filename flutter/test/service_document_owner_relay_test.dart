// The owner's op surface: one `perform(method, args)` dispatch.
//
// `s8_document_owner_xray_test.dart` pins the migration wiring of the same
// class; these tests pin the document-op switch itself — the Kotlin row-map
// ops and the UI relay ops, their argument coercion, the small ack shapes,
// the failure arms and the side effects (catalog refresh, test-result
// reposition, revision edits). Everything runs against a real store on a temp
// directory; the host seams are local fakes.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/legacy_xray_migration.dart';
import 'package:flrone/data/configuration_document_owner.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeHost {
  _FakeHost(this.directory, {this.dataRefreshFails = false});

  final Directory directory;

  /// When true, `data.refresh` fails: the owner's post-migration push must
  /// swallow it (a catalog push is best effort, never a failed document op).
  final bool dataRefreshFails;
  final List<String> calls = <String>[];

  Future<Map<String, dynamic>> pathFact() async => <String, dynamic>{
    'directory': directory.path,
    'defaultGroupName': 'Default',
  };

  Future<void> refresh() async {
    calls.add('data.refresh');
    if (dataRefreshFails) throw StateError('catalog push failed');
  }

  Future<void> duty(String op, Map<String, dynamic> payload) async {
    calls.add(op);
  }
}

const _uuid = 'b831381d-6324-4d53-ad4f-8cda48b30811';
const _legacyJson =
    '{"protocol":"vless","tag":"legacy-node","settings":{"vnext":['
    '{"address":"vless.example.com","port":443,"users":['
    '{"id":"$_uuid","encryption":"none"}]}]}}';
const _migratedJson =
    '{"type":"vless","tag":"legacy-node","server":"vless.example.com",'
    '"server_port":443,"uuid":"$_uuid","encryption":"none"}';

Map<String, dynamic> _document({
  List<Map<String, dynamic>> profiles = const <Map<String, dynamic>>[],
  List<Map<String, dynamic>> groups = const <Map<String, dynamic>>[],
}) => <String, dynamic>{
  'version': 1,
  'name': 'profiles',
  'nextProfileId': profiles.length + 1,
  'nextGroupId': groups.length + 1,
  'profiles': profiles,
  'groups': groups,
};

Map<String, dynamic> _socks(int id, int gid) => <String, dynamic>{
  'id': id,
  'type': 'socks',
  'name': 'node-$id',
  'gid': gid,
  'user_order': 0,
  'latency': 0,
  'latency_at': 0,
  'outbound_json': '{"type":"socks","tag":"node-$id"}',
};

Map<String, dynamic> _selector(int id, int gid) => <String, dynamic>{
  'id': id,
  'type': 'autoselector',
  'name': 'sel-$id',
  'gid': gid,
  'user_order': 0,
  'outbound_json': '{"name":"sel-$id","gids":[$gid]}',
};

Map<String, dynamic> _group(int id, String name) => <String, dynamic>{
  'id': id,
  'name': name,
  'display_order': id - 1,
};

LegacyXrayMigrationReply _migrated() => const LegacyXrayMigrationReply(
  migrated: true,
  type: 'vless',
  name: 'legacy-node',
  json: _migratedJson,
);

void main() {
  late Directory directory;
  late _FakeHost host;
  late ConfigurationDocumentOwner owner;

  ConfigurationDocumentOwner buildOwner(
    _FakeHost h, {
    LegacyXrayRowMigrator? migrateLegacyXrayRow,
  }) {
    final built = ConfigurationDocumentOwner(
      h.pathFact,
      refreshCatalog: h.refresh,
      migrateLegacyXrayRow: migrateLegacyXrayRow,
    );
    built.bindDuties(
      repositionTestResults: (groupId) =>
          h.duty('sort.reposition', {'id': groupId}),
      beginGroupEdit: (groupId) => h.duty('revision.edit', {'id': groupId}),
      rescheduleSubscriptions: (groupId) => h.duty('subscription.schedule', {}),
    );
    return built;
  }

  setUp(() {
    directory = Directory.systemTemp.createTempSync('flrone-owner-relay-');
    host = _FakeHost(directory);
    owner = buildOwner(host);
  });

  tearDown(() {
    owner.dispose();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  File profilesFile() =>
      File('${directory.path}${Platform.pathSeparator}profiles.json');

  Future<void> seed(Map<String, dynamic> document) async {
    profilesFile().writeAsStringSync(jsonEncode(document));
  }

  group('configurationWrite', () {
    test('writes the manifest fields and pushes the catalog', () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(1, 'Sub')]),
      );

      final result = Map<String, dynamic>.from(
        await owner.perform('configurationWrite', <String, dynamic>{
          'id': 1,
          'revision': null,
          'content': '{"name":"Renamed"}',
        }) as Map,
      );

      expect(result, isA<Map<String, dynamic>>());
      final doc = await (await owner.store).document;
      expect(doc.groups.single.name, 'Renamed');
      expect(host.calls, containsAll(['revision.edit', 'data.refresh']));
    });

    test('a stale revision is refused with the reload sentence', () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(1, 'Sub')]),
      );

      await expectLater(
        owner.perform('configurationWrite', <String, dynamic>{
          'id': 1,
          'revision': '999',
          'content': '{"name":"Renamed"}',
        }),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('reload it and try again'),
          ),
        ),
      );
    });

    test('a manifest key outside the configuration is refused', () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(1, 'Sub')]),
      );

      await expectLater(
        owner.perform('configurationWrite', <String, dynamic>{
          'id': 1,
          'content': '{"dns":"x"}',
        }),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('is not part of the configuration'),
          ),
        ),
      );
    });
  });

  test(
    'configurationClearTestResults clears members and repositions',
    () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(2, 'Sub')]),
      );

      final ack = await owner.perform(
        'configurationClearTestResults',
        <String, dynamic>{'id': 2},
      );

      expect(ack, true);
      expect(host.calls, contains('sort.reposition'));
      final doc = await (await owner.store).document;
      expect(doc.profiles.single.latency, 0);
    },
  );

  test('nodeReorder writes the container order', () async {
    await seed(
      _document(
        profiles: [_socks(1, 2), _socks(3, 2)],
        groups: [_group(2, 'Sub')],
      ),
    );

    final ack = await owner.perform('nodeReorder', <String, dynamic>{
      'groupId': 2,
      'ids': [3],
    });

    expect(ack, true);
    final nodes = await (await owner.store).profilesOfGroup(2);
    expect(nodes.map((node) => node.id).toList(), [3, 1]);
  });

  test('configurationReorder writes the group order', () async {
    await seed(
      _document(profiles: [], groups: [_group(1, 'A'), _group(2, 'B')]),
    );

    final ack = await owner.perform('configurationReorder', <String, dynamic>{
      'ids': [2],
    });

    expect(ack, true);
    final doc = await (await owner.store).document;
    // The document list keeps its row order; the tab order lives in the
    // display_order column.
    expect(doc.groups[0].id, 1);
    expect(doc.groups[0].displayOrder, 1);
    expect(doc.groups[1].id, 2);
    expect(doc.groups[1].displayOrder, 0);
  });

  test('configurationNodeList answers the container rows', () async {
    await seed(
      _document(
        profiles: [_socks(1, 2)],
        groups: [_group(1, 'Sub'), _group(2, '')],
      ),
    );

    final result = Map<String, dynamic>.from(
      await owner.perform('configurationNodeList', <String, dynamic>{}) as Map,
    );

    expect(result['groupId'], 2);
    expect((result['nodes'] as List).single['id'], 1);
  });

  group('the auto-selector editor ops', () {
    test('autoSelectorSave applies the editor fields', () async {
      await seed(
        _document(profiles: [_selector(1, 2)], groups: [_group(2, 'Sub')]),
      );

      final result = Map<String, dynamic>.from(
        await owner.perform('autoSelectorSave', <String, dynamic>{
          'id': 1,
          'value': <String, dynamic>{'name': 'Edited', 'name_filter': 'hk'},
        }) as Map,
      );

      expect(result['id'], 1);
      expect(result['name'], 'Edited');
      final doc = await (await owner.store).document;
      expect(doc.profiles.single.name, 'Edited');
    });

    test('autoSelectorPin stores the hand-picked member', () async {
      await seed(
        _document(
          profiles: [_selector(1, 2), _socks(3, 2)],
          groups: [_group(2, 'Sub')],
        ),
      );

      final result = Map<String, dynamic>.from(
        await owner.perform('autoSelectorPin', <String, dynamic>{
          'id': 1,
          'memberId': 3,
        }) as Map,
      );

      expect(result['id'], 1);
      expect(result['pinnedId'], 3);
    });

    test('autoSelectorCreate lands in the first group when unscoped', () async {
      await seed(_document(profiles: [], groups: [_group(2, 'Sub')]));

      final result = Map<String, dynamic>.from(
        await owner.perform('autoSelectorCreate', <String, dynamic>{
          'groupId': null,
          'name': 'Auto',
        }) as Map,
      );

      expect(result['name'], 'Auto');
      final doc = await (await owner.store).document;
      expect(doc.profiles.single.type, 'autoselector');
      expect(doc.profiles.single.gid, 2);
    });

    test('a save on a missing selector fails with the same sentence', () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(2, 'Sub')]),
      );

      await expectLater(
        owner.perform('autoSelectorSave', <String, dynamic>{
          'id': 99,
          'value': <String, dynamic>{},
        }),
        throwsA(
          isA<Exception>().having(
            (error) => '$error',
            'message',
            contains('No auto selector with id 99'),
          ),
        ),
      );
    });
  });

  test('an unknown document op is an UnsupportedError', () async {
    await expectLater(
      owner.perform('noSuchOp', <String, dynamic>{}),
      throwsA(
        isA<UnsupportedError>().having(
          (error) => error.message.toString(),
          'message',
          contains('noSuchOp'),
        ),
      ),
    );
  });

  test('a null argument map reads as empty args', () async {
    await seed(_document(profiles: [_socks(1, 2)], groups: [_group(1, 'Sub')]));

    final ack = await owner.perform('configurationClearTestResults', null);
    expect(ack, true);
  });

  group('applyDocument', () {
    test('one envelope is one combined edit plus a catalog refresh', () async {
      await seed(
        _document(profiles: [_socks(1, 2)], groups: [_group(2, 'Sub')]),
      );

      final result = Map<String, dynamic>.from(
        await owner.applyDocument(<String, dynamic>{
          'profilePatches': <String, dynamic>{
            '1': <String, dynamic>{'name': 'renamed'},
          },
        }) as Map,
      );

      expect(result['ok'], true);
      expect(result['nextProfileId'], 2);
      expect(result['nextGroupId'], 2);
      expect(result['profileIds'], <String, dynamic>{});
      expect(
        (await (await owner.store).document).profiles.single.name,
        'renamed',
      );
      expect(host.calls, contains('data.refresh'));
    });

    test('a missing document is an ArgumentError', () async {
      await expectLater(
        owner.applyDocument(null),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('applyRestoredProfiles', () {
    test('a full document is applied and re-scanned', () async {
      var migrated = false;
      final restoreOwner = buildOwner(
        host,
        migrateLegacyXrayRow: (type, json) async {
          migrated = true;
          return _migrated();
        },
      );
      addTearDown(restoreOwner.dispose);

      final ack = await restoreOwner.perform(
        'applyRestoredProfiles',
        <String, dynamic>{
          'document': <String, dynamic>{
            ..._document(
              profiles: [
                _socks(1, 2),
                <String, dynamic>{
                  ..._socks(2, 2),
                  'type': 'xrayvless',
                  'outbound_json': _legacyJson,
                },
              ],
              groups: [_group(2, 'Sub')],
            ),
            'replaceAll': true,
          },
        },
      );

      expect(ack, true);
      expect(migrated, isTrue, reason: 'a restore resets the marker');
      expect(host.calls, contains('data.refresh'));
      final doc = await (await restoreOwner.store).document;
      expect(doc.profiles.whereType<dynamic>().length, 2);
    });

    test('a document without rows is an ArgumentError', () async {
      await expectLater(
        owner.perform('applyRestoredProfiles', <String, dynamic>{
          'document': <String, dynamic>{'profiles': null, 'groups': []},
        }),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('store resolution', () {
    test('a document.path without a directory is a StateError', () async {
      final brokenHost = _NoDirectoryHost(directory);
      final broken = buildOwner(brokenHost);
      addTearDown(broken.dispose);

      await expectLater(
        broken.store,
        throwsA(
          isA<StateError>().having(
            (error) => error.message.toString(),
            'message',
            contains('document.path'),
          ),
        ),
      );
    });

    test('concurrent consumers share one resolution', () async {
      final first = owner.store;
      final second = owner.store;
      final store = await first;
      // The path fact is resolved once and cached by the owner; every caller
      // shares the same store instance.
      expect(await second, same(store));
    });

    test('a default group name falls back to Default', () async {
      final host = _DefaultNamelessHost(directory);
      final owner = buildOwner(host);
      addTearDown(owner.dispose);

      final result = await owner.perform(
        'configurationNodeList',
        <String, dynamic>{},
      );
      expect(result, isA<Map<Object?, Object?>>());
    });
  });

  group('the legacy Xray scan through the owner', () {
    test(
      'no migrator wired: the scan completes without touching the document',
      () async {
        await seed(
          _document(profiles: [_socks(1, 2)], groups: [_group(2, 'Sub')]),
        );

        final outcome = await owner.ensureLegacyXrayMigration();

        expect(outcome.completed, isFalse);
        expect(outcome.changed, isFalse);
        expect(outcome.error, isNull);
        final doc = await (await owner.store).document;
        expect(doc.profiles.single.type, 'socks');
      },
    );

    test(
      'a changed scan pushes the catalog; a failed push is swallowed',
      () async {
        profilesFile().writeAsStringSync(
          jsonEncode(
            _document(
              profiles: [
                <String, dynamic>{
                  ..._socks(1, 2),
                  'type': 'xrayvless',
                  'outbound_json': _legacyJson,
                },
              ],
              groups: [_group(2, 'Sub')],
            ),
          ),
        );
        final failingHost = _FakeHost(directory, dataRefreshFails: true);
        final owner = buildOwner(
          failingHost,
          migrateLegacyXrayRow: (type, json) async {
            expect(type, 'xrayvless');
            return _migrated();
          },
        );
        addTearDown(owner.dispose);

        final outcome = await owner.ensureLegacyXrayMigration();

        expect(outcome.changed, isTrue);
        expect(outcome.error, isNull);
        expect(failingHost.calls, contains('data.refresh'));
      },
    );

    test(
      'a scan that failed without a driver is retried without force',
      () async {
        await seed(
          _document(
            profiles: [
              <String, dynamic>{
                ..._socks(1, 2),
                'type': 'xrayvless',
                'outbound_json': _legacyJson,
              },
            ],
            groups: [_group(2, 'Sub')],
          ),
        );
        var attached = false;
        final owner = buildOwner(
          host,
          migrateLegacyXrayRow: (type, json) async {
            if (!attached) {
              throw StateError('the kernel action bus is not attached yet');
            }
            return _migrated();
          },
        );
        addTearDown(owner.dispose);

        final failed = await owner.ensureLegacyXrayMigration();
        expect(failed.error, contains('not attached'));

        attached = true;
        final retried = await owner.ensureLegacyXrayMigration();
        expect(retried.error, isNull);
        expect(retried.migrated, 1);
        final doc = await (await owner.store).document;
        expect(doc.profiles.single.outboundJson, _migratedJson);
      },
    );
  });
}

class _NoDirectoryHost extends _FakeHost {
  _NoDirectoryHost(super.directory);

  @override
  Future<Map<String, dynamic>> pathFact() async => <String, dynamic>{
    'defaultGroupName': 'Default',
  };
}

class _DefaultNamelessHost extends _FakeHost {
  _DefaultNamelessHost(super.directory);

  @override
  Future<Map<String, dynamic>> pathFact() async => <String, dynamic>{
    'directory': directory.path,
  };
}
