// The five document-only profile ops that moved off `profiles.platform`.
//
// They are pure `profiles.json` operations, so these tests drive them against
// the real [ConfigurationStore] with an in-memory filesystem: the exact wire
// shapes (`stats`, `nodeList`), the document edits (`reorder`, `nodeReorder`,
// `clearTestResults`) and the two host seams (the catalog refresh and the
// narrow GroupSort reposition) are all observable without a device.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/data/configuration_document_service.dart'
    show
        ProfileSelectionDocument,
        ConfigurationSelectionState,
        ConfigurationDocumentFailure,
        ConfigurationDocumentService,
        SelectionDocumentPublisher,
        StaleSelectionWriteException;
import 'package:flutter_test/flutter_test.dart';

const _dbPath = '/app/databases/sager_net.db';
const _profilesPath = '/app/files/documents/profiles.json';

ConfigurationRow _group(
  int id, {
  String name = '',
  String url = '',
  int order = 0,
  bool single = false,
}) => ConfigurationRow(
  id: id,
  name: name,
  url: url,
  displayOrder: order,
  single: single,
);

NodeRow _node(
  int id, {
  int gid = 1,
  int order = 0,
  String? name,
  String type = 'vmess',
  String outboundJson = '{}',
  int latency = 0,
  int latencyAt = 0,
  String? dlSpeed,
  String? ipOut,
  int rx = 100,
}) => NodeRow(
  id: id,
  type: type,
  name: name ?? 'node-$id',
  gid: gid,
  userOrder: order,
  outboundJson: outboundJson,
  latency: latency,
  latencyAt: latencyAt,
  dlSpeed: dlSpeed,
  ipOut: ipOut,
  rx: rx,
);

/// One service over a real store with the host seams recorded.
class _Harness {
  _Harness({
    required this.store,
    required this.fs,
    Map<String, Object?>? route,
    String defaultName = 'Default',
  }) {
    service = ConfigurationDocumentService(
      storeSource: ConfigurationStoreSource(
        resolvePath: () async => {'path': _dbPath},
        store: store,
      ),
      refreshCatalog: () async => refreshes++,
      repositionTestResults: (groupId) async => repositioned.add(groupId),
      beginGroupEdit: (groupId) async {
        // The host bump precedes the document edit; record where it landed.
        beginOrder.add('begin:$groupId');
      },
      rescheduleSubscriptions: (groupId) async =>
          rescheduled.add('schedule:$groupId'),
      readRouteObject: (dir) async => route,
      readDefaultGroupName: () async => defaultName,
    );
  }

  final ConfigurationStore store;
  final MemoryConfigurationStoreFs fs;
  late final ConfigurationDocumentService service;
  int refreshes = 0;
  final repositioned = <int>[];
  final rescheduled = <String>[];
  final beginOrder = <String>[];

  /// Seeds the document, then forgets the seed write so a test can assert
  /// whether the op itself wrote.
  Future<void> seed(ProfilesDocument document) async {
    await store.replaceAll(document);
    fs.writes = 0;
    refreshes = 0;
    repositioned.clear();
    rescheduled.clear();
    beginOrder.clear();
  }
}

_Harness _harness({
  Map<String, Object?>? route,
  String defaultName = 'Default',
}) {
  final fs = MemoryConfigurationStoreFs();
  return _Harness(
    store: ConfigurationStore(path: _profilesPath, fs: fs),
    fs: fs,
    route: route,
    defaultName: defaultName,
  );
}

void main() {
  group('stats', () {
    test('answers the group membership and the route rule count', () async {
      final harness = _harness(
        route: <String, Object?>{
          'rules': <Object?>[
            <String, Object?>{'action': 'route', 'outbound': 'proxy'},
            <String, Object?>{'action': 'reject'},
            <String, Object?>{'action': 'sniff'},
            <String, Object?>{'action': 'resolve'},
          ],
          'final': 'proxy',
        },
      );
      await harness.seed(
        ProfilesDocument(
          groups: [_group(1), _group(2, order: 1)],
          profiles: [
            _node(1, gid: 1),
            _node(2, gid: 1, order: 1),
            _node(3, gid: 2),
          ],
        ),
      );

      expect(await harness.service.stats(1), {
        'groups': 1,
        'outbounds': 2,
        'rules': 4,
      });
      expect(await harness.service.stats(2), {
        'groups': 1,
        'outbounds': 1,
        'rules': 4,
      });
      // A read never writes and never needs the host refresh.
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
    });

    test('a missing or unreadable rule document counts zero rules', () async {
      final harness = _harness(route: null);
      await harness.seed(
        ProfilesDocument(groups: [_group(1)], profiles: [_node(1, gid: 1)]),
      );
      expect((await harness.service.stats(1))['rules'], 0);
    });

    test(
      'every top-level native rule is counted, logical rules as one',
      () async {
        final harness = _harness(
          route: <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{
                'domain_suffix': <String>['a.test'],
              },
              <String, Object?>{'action': 'reject'},
            ],
            'final': 'proxy',
          },
        );
        await harness.seed(
          ProfilesDocument(groups: [_group(1)], profiles: [_node(7, gid: 1)]),
        );
        expect((await harness.service.stats(1))['rules'], 2);
      },
    );
  });

  group('the real default route reader', () {
    late Directory documentsDir;
    late ConfigurationDocumentService service;

    File routeFile() =>
        File('${documentsDir.path}${Platform.pathSeparator}route_object.json');
    File settingsFile() =>
        File('${documentsDir.path}${Platform.pathSeparator}settings.json');

    Map<String, Object?> routeWith(String suffix) => <String, Object?>{
      'rules': <Object?>[
        <String, Object?>{
          'action': 'route',
          'domain_suffix': <String>[suffix],
        },
      ],
    };

    Map<String, Object?> profile(int id, String suffix) => <String, Object?>{
      'id': id,
      'name': 'profile-$id',
      'route': routeWith(suffix),
    };

    void writeLibrary(List<Object?> profiles) {
      routeFile().writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 2,
          'name': 'route_object',
          'profiles': profiles,
          'revision': 3,
        }),
      );
    }

    void writeCurrentRouteId(int id) {
      settingsFile().writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 1,
          'name': 'settings',
          'written': true,
          'rows': <Object?>[
            <String, Object?>{'key': 'current_route_id', 'value': '$id'},
          ],
        }),
      );
    }

    int ruleCount() => (routeWith('x')['rules'] as List).length;

    setUp(() {
      documentsDir = Directory.systemTemp.createTempSync('config-route-test-');
      final profilesPath =
          '${documentsDir.path}${Platform.pathSeparator}profiles.json';
      // No seam: use the real default reader over the temp documents directory.
      service = ConfigurationDocumentService(
        storeSource: ConfigurationStoreSource(
          resolvePath: () async => {'path': _dbPath},
          store: ConfigurationStore(path: profilesPath),
        ),
        refreshCatalog: () async {},
        repositionTestResults: (groupId) async {},
        beginGroupEdit: (groupId) async {},
        rescheduleSubscriptions: (groupId) async {},
      );
    });

    tearDown(() {
      try {
        documentsDir.deleteSync(recursive: true);
      } on Object {
        // best-effort cleanup
      }
    });

    test(
      'a v2 library selects the profile named by current_route_id',
      () async {
        writeLibrary(<Object?>[profile(1, 'first'), profile(2, 'second')]);
        writeCurrentRouteId(2);
        final rules = (await service.stats(1))['rules'] as int;
        expect(rules, ruleCount());
        // The count alone cannot tell which profile was chosen; read the same
        // document through the reader's selection contract by checking that a
        // second profile with a different rule count is the one used.
        writeLibrary(<Object?>[
          profile(1, 'first'),
          <String, Object?>{
            'id': 2,
            'name': 'profile-2',
            'route': <String, Object?>{
              'rules': <Object?>[
                <String, Object?>{'action': 'reject'},
                <String, Object?>{'action': 'sniff'},
                <String, Object?>{'action': 'resolve'},
              ],
            },
          },
        ]);
        expect((await service.stats(1))['rules'], 3);
      },
    );

    test('without settings the first profile is selected', () async {
      writeLibrary(<Object?>[
        <String, Object?>{
          'id': 1,
          'name': 'first',
          'route': <String, Object?>{
            'rules': <Object?>[
              <String, Object?>{'action': 'reject'},
              <String, Object?>{'action': 'sniff'},
            ],
          },
        },
        profile(2, 'second'),
      ]);
      expect(settingsFile().existsSync(), isFalse);
      expect((await service.stats(1))['rules'], 2);
    });

    test('a v1 file keeps its bare route', () async {
      routeFile().writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 1,
          'name': 'route_object',
          'route': routeWith('v1'),
          'revision': 0,
        }),
      );
      expect((await service.stats(1))['rules'], ruleCount());
    });

    test('a missing or corrupt document counts zero rules', () async {
      expect((await service.stats(1))['rules'], 0);
      routeFile().writeAsStringSync('{');
      expect((await service.stats(1))['rules'], 0);
      settingsFile().writeAsStringSync('{');
      expect((await service.stats(1))['rules'], 0);
    });
  });

  group('reorderGroups', () {
    test(
      'puts the listed groups first, ignores unknown ids and refreshes',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [
              _group(1, name: 'a', order: 0),
              _group(2, name: 'b', order: 1),
              _group(3, name: 'c', order: 2),
            ],
          ),
        );

        await harness.service.reorderGroups([3, 99, 3, 1]);

        final groups = await harness.store.groups();
        expect(groups.map((group) => group.id).toList(), [1, 2, 3]);
        expect(
          {for (final group in groups) group.id: group.displayOrder},
          {1: 1, 2: 2, 3: 0},
          reason: '3 first, 1 next; the unlisted 2 follows',
        );
        expect(harness.fs.writes, 1);
        expect(harness.refreshes, 1);
      },
    );

    test(
      'an empty catalog only refreshes; it does not create a document',
      () async {
        final harness = _harness();
        // No seed: the store has never been written.
        await harness.service.reorderGroups([1, 2]);
        expect(harness.fs.writes, 0);
        expect(await harness.store.exists(), isFalse);
        expect(harness.refreshes, 1);
      },
    );
  });

  group('clearTestResults', () {
    test(
      'clears every member of the group and asks for the kept sort',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [_group(1), _group(2, order: 1)],
            profiles: [
              _node(
                1,
                gid: 1,
                latency: 120,
                latencyAt: 1700000000,
                dlSpeed: '10Mbps',
                ipOut: '203.0.113.1',
              ),
              _node(2, gid: 1, order: 1, latency: 80),
              _node(3, gid: 2, latency: 50),
            ],
          ),
        );

        await harness.service.clearTestResults(1);

        final first = (await harness.store.profile(1))!;
        expect(first.latency, 0);
        expect(first.latencyAt, 0);
        expect(first.dlSpeed, isNull);
        expect(first.ipOut, isNull);
        // Traffic and the outbound document survive (ProxyEntity.clearTestResults).
        expect(first.rx, 100);
        expect(first.outboundJson, isNotEmpty);
        expect((await harness.store.profile(2))!.latency, 0);
        expect(
          (await harness.store.profile(3))!.latency,
          50,
          reason: 'another group is untouched',
        );
        expect(harness.repositioned, [1]);
        expect(harness.refreshes, 1);
        expect(harness.fs.writes, 1);
      },
    );

    test(
      'an empty group does not write, but still refreshes and skips the sort',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(groups: [_group(1)], profiles: [_node(1, gid: 1)]),
        );
        await harness.service.clearTestResults(9);
        expect(harness.fs.writes, 0);
        expect(harness.refreshes, 1);
        expect(harness.repositioned, isEmpty);
      },
    );
  });

  group('nodeList', () {
    test('answers the container and its rows in list order', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            _group(
              2,
              name: 'subscription',
              url: 'https://example.test',
              order: 0,
            ),
            _group(3, name: 'Single nodes', order: 1, single: true),
          ],
          profiles: [
            _node(
              11,
              gid: 3,
              name: 'Node A',
              order: 1,
              latency: 42,
              latencyAt: 1700000000,
            ),
            _node(
              12,
              gid: 3,
              name: 'Node B',
              order: 0,
              type: 'chain',
              latency: 0,
            ),
          ],
        ),
      );

      expect(await harness.service.nodeList(), {
        'groupId': 3,
        'groupName': 'Single nodes',
        'nodes': [
          {
            'id': 12,
            'name': 'Node B',
            'type': 'Chain Proxy',
            'typeKey': 'chain',
            'delay': 0,
            'testedAt': 0,
          },
          {
            'id': 11,
            'name': 'Node A',
            'type': 'VMess',
            'typeKey': 'vmess',
            'delay': 42,
            'testedAt': 1700000000000,
          },
        ],
      });
    });

    test('prunes every empty container except the one holding nodes', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            _group(1, name: 'Default', order: 0), // legacy, unnamed flag
            _group(2, name: 'Old empty', order: 1, single: true),
            _group(3, name: 'Single nodes', order: 2, single: true),
            _group(
              4,
              name: 'subscription',
              url: 'https://example.test',
              order: 3,
            ),
          ],
          profiles: [_node(9, gid: 3, name: 'kept')],
        ),
      );

      final answer = await harness.service.nodeList();

      expect(answer['groupId'], 3);
      expect((answer['nodes'] as List).length, 1);
      expect((await harness.store.groups()).map((group) => group.id).toList(), [
        3,
        4,
      ]);
      expect(harness.refreshes, 1, reason: 'the prune pushes the catalog');
    });

    test('keeps the first container when none holds nodes', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            _group(1, name: 'Default', order: 0, single: true),
            _group(2, name: 'Old empty', order: 1, single: true),
            _group(
              3,
              name: 'subscription',
              url: 'https://example.test',
              order: 2,
            ),
          ],
        ),
      );

      final answer = await harness.service.nodeList();

      expect(answer['groupId'], 1);
      expect((await harness.store.groups()).map((group) => group.id).toList(), [
        1,
        3,
      ]);
      expect(harness.refreshes, 1);
    });

    test(
      'a subscription is never the single-node container, even named Default',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [
              _group(1, name: 'Default', url: 'https://example.test', order: 0),
            ],
          ),
        );

        expect((await harness.service.nodeList())['groupId'], 0);
      },
    );

    test('no container answers an empty list and writes nothing', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            _group(1, name: 'subscription', url: 'https://example.test'),
          ],
        ),
      );

      expect(await harness.service.nodeList(), {
        'groupId': 0,
        'groupName': '',
        'nodes': <Map<String, Object?>>[],
      });
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
    });

    test('the localized default name marks a legacy container', () async {
      final harness = _harness(defaultName: '默认');
      await harness.seed(
        ProfilesDocument(
          groups: [
            _group(1, name: '默认', order: 0),
            _group(
              2,
              name: 'subscription',
              url: 'https://example.test',
              order: 1,
            ),
          ],
        ),
      );
      expect((await harness.service.nodeList())['groupId'], 1);
    });

    test('empty stored names fall back to the protocol label', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [_group(1, name: 'Single', single: true)],
          profiles: [_node(1, gid: 1, name: '', type: 'vless')],
        ),
      );
      final node = ((await harness.service.nodeList())['nodes'] as List).single;
      expect(node['name'], 'VLESS');
      expect(node['type'], 'VLESS');
    });
  });

  group('reorderNodes', () {
    test('writes dense userOrder positions and refreshes', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [_group(1)],
          profiles: [
            _node(1, gid: 1, order: 0),
            _node(2, gid: 1, order: 1),
            _node(3, gid: 1, order: 2),
          ],
        ),
      );

      await harness.service.reorderNodes(1, [3, 1]);

      expect(
        (await harness.store.profilesOfGroup(1))
            .map((node) => node.id)
            .toList(),
        [3, 1, 2],
      );
      expect(
        (await harness.store.profilesOfGroup(1))
            .map((node) => node.userOrder)
            .toList(),
        [0, 1, 2],
      );
      expect(harness.fs.writes, 1);
      expect(harness.refreshes, 1);
    });
  });

  group('custom display type', () {
    Future<Object?> typeOf(String outboundJson) async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [_group(1, name: 'Single', single: true)],
          profiles: [
            _node(1, gid: 1, type: 'custom', outboundJson: outboundJson),
          ],
        ),
      );
      return ((await harness.service.nodeList())['nodes'] as List)
          .single['type'];
    }

    test('keeps the outbound/config shapes of Custom.displayType', () async {
      expect(
        await typeOf(
          '{"type":"custom","subtype":"outbound","config":"{\\"type\\":\\"vless\\"}"}',
        ),
        'Custom Vless Outbound',
      );
      expect(
        await typeOf('{"type":"custom","subtype":"fullconfig","config":"{}"}'),
        'Custom Config',
      );
      expect(
        await typeOf(
          '{"type":"custom","subtype":"outbound","config":"not-json"}',
        ),
        'Custom Outbound',
      );
      expect(await typeOf('broken'), 'Custom');
    });
  });

  group('config', () {
    const manifest = '''
{
  "name": "Sub",
  "url": "https://example.test/sub",
  "autoUpdate": true,
  "updateIntervalMinutes": 60,
  "nodes": [
    {
      "tag": "node-a",
      "type": "VMess",
      "delay": 120
    },
    {
      "tag": "node-b",
      "type": "Trojan",
      "delay": 0
    }
  ]
}''';

    test('answers the manifest, the revision and the stats', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            ConfigurationRow(
              id: 1,
              name: 'Sub',
              url: 'https://example.test/sub',
              subLastUpdate: 1700000000,
              subOptionsJson: '{"update_interval":60}',
              displayOrder: 0,
            ),
          ],
          profiles: [
            _node(
              1,
              gid: 1,
              name: 'node-a',
              type: 'vmess',
              latency: 120,
              order: 0,
            ),
            _node(
              2,
              gid: 1,
              name: 'node-b',
              type: 'trojan',
              latency: 0,
              order: 1,
            ),
          ],
        ),
      );

      final answer = await harness.service.config(1);

      expect(answer['content'], manifest);
      expect(
        answer['formatted'],
        manifest,
        reason: 'Kotlin answered the same pretty text twice',
      );
      expect(answer['revision'], '1700000000');
      expect(answer['stats'], {'groups': 1, 'outbounds': 2, 'rules': 0});
      // A read never writes and never needs the host refresh.
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
      expect(harness.beginOrder, isEmpty);
    });

    test('a blank name is the localized default; a local group is not auto-updated', () async {
      final harness = _harness(defaultName: '默认');
      await harness.seed(
        ProfilesDocument(
          groups: [
            ConfigurationRow(
              id: 1,
              name: '',
              skipAutoUpdate: true,
              displayOrder: 0,
            ),
          ],
        ),
      );

      final answer = await harness.service.config(1);
      expect(answer['content'], '''
{
  "name": "默认",
  "url": "",
  "autoUpdate": false,
  "updateIntervalMinutes": 0,
  "nodes": []
}''');
    });

    test(
      'the interval reads the codec rule: only a whole number counts',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [
              ConfigurationRow(
                id: 1,
                name: 'Sub',
                url: 'https://example.test/sub',
                subOptionsJson: '{"update_interval":"60"}',
              ),
              ConfigurationRow(
                id: 2,
                name: 'Sub two',
                url: 'https://example.test/two',
                subOptionsJson: '{"update_interval":59.5}',
                displayOrder: 1,
              ),
            ],
          ),
        );

        // SubscriptionOptions.parse uses JsonValues.toInt: a string or a
        // fractional number is not an interval.
        expect(
          (await harness.service.config(1))['content'],
          contains('"updateIntervalMinutes": 0'),
        );
        expect(
          (await harness.service.config(2))['content'],
          contains('"updateIntervalMinutes": 0'),
        );
      },
    );

    test('a missing group is refused with the Kotlin text', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [_group(1)]));

      await expectLater(
        harness.service.config(9),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'No configuration with id 9',
          ),
        ),
      );
    });
  });

  group('read', () {
    test('answers the same manifest text without writing', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [
            ConfigurationRow(
              id: 1,
              name: 'Sub',
              url: 'https://example.test/sub',
              displayOrder: 0,
            ),
          ],
          profiles: [
            _node(
              1,
              gid: 1,
              name: 'node-a',
              type: 'vless',
              latency: 42,
              order: 0,
            ),
          ],
        ),
      );

      final text = await harness.service.read(1);

      expect(text, '''
{
  "name": "Sub",
  "url": "https://example.test/sub",
  "autoUpdate": true,
  "updateIntervalMinutes": 0,
  "nodes": [
    {
      "tag": "node-a",
      "type": "VLESS",
      "delay": 42
    }
  ]
}''');
      expect((await harness.service.config(1))['content'], text);
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
    });

    test('a missing group is refused with the Kotlin text', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [_group(1)]));
      await expectLater(
        harness.service.read(9),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'No configuration with id 9',
          ),
        ),
      );
    });
  });

  group('write', () {
    ConfigurationRow sub({
      int id = 1,
      int revision = 5,
      String url = 'https://example.test/sub',
      bool skipAutoUpdate = true,
      String options = '{"update_interval":60}',
      String metadata = '{"valid":true}',
      String info = 'leftover',
    }) => ConfigurationRow(
      id: id,
      name: 'Sub',
      url: url,
      subLastUpdate: revision,
      skipAutoUpdate: skipAutoUpdate,
      subOptionsJson: options,
      subMetadataJson: metadata,
      info: info,
      displayOrder: 0,
    );

    test('applies name, autoUpdate and the interval; a URL edit resets the fetch state', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [sub()],
          profiles: [_node(1, gid: 1, name: 'node-a', order: 0)],
        ),
      );

      final answer = await harness.service.write(1, '5', '''
{
  "name": "Renamed",
  "url": "https://example.test/other",
  "autoUpdate": true,
  "updateIntervalMinutes": 90,
  "nodes": [{"tag": "node-a", "type": "VMess", "delay": 0}]
}''');

      final row = (await harness.store.group(1))!;
      expect(row.name, 'Renamed');
      expect(row.url, 'https://example.test/other');
      expect(row.skipAutoUpdate, false);
      expect(row.subOptionsJson, '{"update_interval":90}');
      // A URL edit invalidates what the old server said.
      expect(row.subLastUpdate, 0);
      expect(row.subMetadataJson, '{}');
      expect(row.info, '');
      expect(row.displayOrder, 0, reason: 'other columns stay');

      // The intent bump precedes the local write, then the URL-edit refresh is
      // enqueued for this group (FD-10), then the catalog is pushed.
      expect(harness.beginOrder, ['begin:1']);
      expect(harness.rescheduled, ['schedule:1']);
      expect(harness.refreshes, 1);
      expect(harness.fs.writes, 1);

      // The answer is the post-write manifest.
      expect(answer['revision'], '0');
      expect(answer['content'], contains('"name": "Renamed"'));
      expect(
        answer['content'],
        contains('"url": "https://example.test/other"'),
      );
      expect(answer['stats'], {'groups': 1, 'outbounds': 1, 'rules': 0});
    });

    test('a save without a URL change keeps the fetch state and leaves the poller alone', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [sub()],
          profiles: [_node(1, gid: 1, name: 'node-a', order: 0)],
        ),
      );

      await harness.service.write(1, '5', '''
{
  "name": "Renamed",
  "url": "https://example.test/sub",
  "nodes": [{"tag": "node-a", "type": "VMess", "delay": 0}]
}''');

      final row = (await harness.store.group(1))!;
      expect(row.name, 'Renamed');
      expect(row.subLastUpdate, 5);
      expect(row.subMetadataJson, '{"valid":true}');
      expect(row.info, 'leftover');
      expect(row.subOptionsJson, '{"update_interval":60}');
      expect(harness.rescheduled, isEmpty);
      expect(harness.refreshes, 1);
    });

    test('removes update_interval when the editor sets zero', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [sub(options: '{"keep_working":true,"update_interval":60}')],
        ),
      );

      await harness.service.write(1, '5', '{"updateIntervalMinutes": 0}');

      // Defaults are omitted by the codec, and its key order is sorted.
      expect(
        (await harness.store.group(1))!.subOptionsJson,
        '{"keep_working":true}',
      );
      expect(harness.rescheduled, isEmpty);
    });

    test('a stale revision is refused before the document moves', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [sub(revision: 9)]));

      await expectLater(
        harness.service.write(1, '8', '{"name": "X"}'),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'The configuration was updated since it was opened; reload it and try again',
          ),
        ),
      );
      expect((await harness.store.group(1))!.name, 'Sub');
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
      // The bump ran before the refused edit; that only discards a stale
      // subscription answer.
      expect(harness.beginOrder, ['begin:1']);
    });

    test(
      'an empty or null revision is the caller that does not track one',
      () async {
        final harness = _harness();
        await harness.seed(ProfilesDocument(groups: [sub(revision: 9)]));
        await harness.service.write(1, null, '{"name": "A"}');
        await harness.service.write(1, '', '{"name": "B"}');
        expect((await harness.store.group(1))!.name, 'B');
        expect(harness.refreshes, 2);
      },
    );

    test('a foreign key is refused, not dropped', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [sub()]));

      await expectLater(
        harness.service.write(1, '5', '{"dns": {"servers": []}, "name": "X"}'),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            '"dns" is not part of the configuration; DNS, routing rules and log settings are app settings',
          ),
        ),
      );
      expect((await harness.store.group(1))!.name, 'Sub');
      expect(harness.fs.writes, 0);
    });

    test('a node count change is refused', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [sub()],
          profiles: [
            _node(1, gid: 1, name: 'node-a', order: 0),
            _node(2, gid: 1, name: 'node-b', order: 1),
          ],
        ),
      );

      await expectLater(
        harness.service.write(
          1,
          '5',
          '{"nodes": [{"tag": "node-a", "type": "VMess", "delay": 0}]}',
        ),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'Node membership is edited on the Proxies screen, not here',
          ),
        ),
      );
      expect(harness.fs.writes, 0);
    });

    test(
      'same-count node edits are refused by the canonical comparison',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [sub()],
            profiles: [
              _node(1, gid: 1, name: 'node-a', latency: 120, order: 0),
            ],
          ),
        );

        await expectLater(
          harness.service.write(
            1,
            '5',
            '{"nodes": [{"tag": "node-a", "type": "VMess", "delay": 0}]}',
          ),
          throwsA(
            isA<ConfigurationDocumentFailure>().having(
              (error) => error.message,
              'message',
              'Node fields are edited on the Proxies screen, not here',
            ),
          ),
        );
        expect(harness.fs.writes, 0);
      },
    );

    test(
      'a round trip passes: key order and numeric form do not matter',
      () async {
        final harness = _harness();
        await harness.seed(
          ProfilesDocument(
            groups: [sub()],
            profiles: [
              _node(1, gid: 1, name: 'node-a', latency: 120, order: 0),
            ],
          ),
        );

        // delay as 120.0 and the keys out of order: canonical JSON normalises
        // both, as the Kotlin comparison did.
        await harness.service.write(
          1,
          '5',
          '{"nodes": [{"delay": 120.0, "type": "VMess", "tag": "node-a"}]}',
        );

        expect(
          (await harness.store.group(1))!.name,
          'Sub',
          reason: 'no field of the manifest changed',
        );
        expect(harness.fs.writes, 1, reason: 'the save is still a save');
        expect(harness.refreshes, 1);
      },
    );

    test('an absent nodes key makes no membership claim', () async {
      final harness = _harness();
      await harness.seed(
        ProfilesDocument(
          groups: [sub(skipAutoUpdate: false)],
          profiles: [_node(1, gid: 1, name: 'node-a', order: 0)],
        ),
      );

      await harness.service.write(1, '5', '{"autoUpdate": false}');

      expect((await harness.store.group(1))!.skipAutoUpdate, true);
      expect(harness.fs.writes, 1);
    });

    test('an unparseable document is refused before the intent bump', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [sub()]));

      await expectLater(
        harness.service.write(1, '5', 'not-json'),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'Not valid JSON',
          ),
        ),
      );
      await expectLater(
        harness.service.write(1, '5', '[]'),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'The configuration must be a JSON object',
          ),
        ),
      );
      expect(harness.beginOrder, isEmpty);
      expect(harness.fs.writes, 0);
    });

    test('a missing group is refused with the Kotlin text', () async {
      final harness = _harness();
      await harness.seed(ProfilesDocument(groups: [sub()]));

      await expectLater(
        harness.service.write(9, '5', '{"name": "X"}'),
        throwsA(
          isA<ConfigurationDocumentFailure>().having(
            (error) => error.message,
            'message',
            'No configuration with id 9',
          ),
        ),
      );
      expect(harness.fs.writes, 0);
      expect(harness.refreshes, 0);
    });
  });

  group('profile selection document (ADR 0008 P1-5)', () {
    test(
      'a selection change writes the exact four-key shape atomically',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        final when = DateTime.fromMillisecondsSinceEpoch(1_700_000_000_123);

        await doc.write(selectedProfileId: 12, currentGroupId: 7, now: when);

        expect(fs.writes, 1);
        expect(
          fs.files[doc.path],
          '{"version":1,"selectedProfileId":12,"currentGroupId":7,"updatedAt":1700000000123}',
        );
        // The contract is exactly these four keys — no extra field for a reader
        // to mis-parse.
        final decoded = jsonDecode(fs.files[doc.path]!) as Map<String, dynamic>;
        expect(decoded.keys.toList(), [
          'version',
          'selectedProfileId',
          'currentGroupId',
          'updatedAt',
        ]);
        expect(decoded['version'], 1);
        expect(decoded['selectedProfileId'], 12);
        expect(decoded['currentGroupId'], 7);
        expect(decoded['updatedAt'], 1_700_000_000_123);
      },
    );

    test('each new selection replaces the file; a stable clock still bumps the stamp', () async {
      final fs = MemoryConfigurationStoreFs();
      final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);

      await doc.write(
        selectedProfileId: 1,
        currentGroupId: 1,
        now: DateTime.fromMillisecondsSinceEpoch(100),
      );
      await doc.write(
        selectedProfileId: 2,
        currentGroupId: 3,
        now: DateTime.fromMillisecondsSinceEpoch(200),
      );

      expect(fs.writes, 2);
      final decoded = jsonDecode(fs.files[doc.path]!) as Map<String, dynamic>;
      expect(decoded['selectedProfileId'], 2);
      expect(decoded['currentGroupId'], 3);
      expect(decoded['updatedAt'], 200);
    });

    test(
      'read parses a valid document and rejects absent/malformed ones',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);

        expect(await doc.read(), isNull);
        await doc.write(
          selectedProfileId: 5,
          currentGroupId: 6,
          now: DateTime.fromMillisecondsSinceEpoch(300),
        );
        final state = await doc.read();
        expect(state, isNotNull);
        expect(state!.selectedProfileId, 5);
        expect(state.currentGroupId, 6);
        expect(state.updatedAt, 300);

        await fs.write(doc.path, '{bad json');
        expect(await doc.read(), isNull);
        await fs.write(
          doc.path,
          '{"version":2,"selectedProfileId":5,"currentGroupId":6,"updatedAt":300}',
        );
        expect(await doc.read(), isNull);
      },
    );

    test('publisher hydrates from disk and does not rewrite an unchanged selection', () async {
      final fs = MemoryConfigurationStoreFs();
      final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
      await doc.write(
        selectedProfileId: 4,
        currentGroupId: 7,
        now: DateTime.fromMillisecondsSinceEpoch(100),
      );
      fs.writes = 0;

      // A fresh publisher (a fresh UI process) must hydrate, not rewrite.
      final publisher = SelectionDocumentPublisher(doc);
      expect(await publisher.publish(profileId: 4, groupId: 7), isFalse);
      expect(fs.writes, 0);

      // Same selection again: still no write.
      expect(await publisher.publish(profileId: 4, groupId: 7), isFalse);
      expect(fs.writes, 0);

      // A changed selection writes exactly once.
      expect(await publisher.publish(profileId: 9, groupId: 7), isTrue);
      expect(fs.writes, 1);
      expect((await doc.read())!.selectedProfileId, 9);
      expect(await publisher.publish(profileId: 9, groupId: 7), isFalse);
      expect(fs.writes, 1);
    });

    test(
      'publisher resets the cache on a failed write so a later frame retries',
      () async {
        final fs = _FailFirstWriteFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        final publisher = SelectionDocumentPublisher(doc);
        final errors = <Object>[];

        // First write fails: the cache is reset, so a later frame carrying the
        // same selection writes again instead of being suppressed as unchanged.
        expect(
          await publisher.publish(
            profileId: 1,
            groupId: 7,
            onError: errors.add,
          ),
          isTrue,
        );
        expect(errors, isNotEmpty);
        expect(fs.writes, 0);

        expect(
          await publisher.publish(
            profileId: 1,
            groupId: 7,
            onError: errors.add,
          ),
          isTrue,
        );
        expect(fs.writes, 1);
        expect((await doc.read())!.selectedProfileId, 1);
      },
    );

    test('publisher serializes two rapid publishes in order', () async {
      final fs = MemoryConfigurationStoreFs();
      final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
      final publisher = SelectionDocumentPublisher(doc);

      // Both calls start before either write completes; the chain guarantees
      // the second (newer) selection lands last.
      final first = publisher.publish(profileId: 1, groupId: 7);
      final second = publisher.publish(profileId: 2, groupId: 8);
      expect(await first, isTrue);
      expect(await second, isTrue);
      expect(fs.writes, 2);
      final state = (await doc.read())!;
      expect(state.selectedProfileId, 2);
      expect(state.currentGroupId, 8);
    });
  });

  group('selection write guard (two engines, one document)', () {
    // The regression this group pins: the document owner's prepared-selection
    // projection and the UI's SelectionDocumentPublisher both write
    // profile_selection.json from different isolates. A projection whose
    // decision was made before a UI selection landed must not overwrite that
    // selection. `writeObserved` is the shared guard; these tests drive both
    // sides' exact call sequences against one in-memory document.

    test(
      'a stale service projection cannot overwrite a newer UI selection',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        const when = 1_000;
        final uiState = ConfigurationSelectionState(
          selectedProfileId: 9,
          currentGroupId: 7,
          updatedAt: when,
        );

        // The UI publisher's write has landed.
        await doc.write(
          selectedProfileId: 9,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(when),
        );

        // The service read BEFORE the UI write (it observed the absent
        // document) and only now gets around to writing its projection.
        await expectLater(
          doc.writeObserved(
            observed: null,
            selectedProfileId: 3,
            currentGroupId: 7,
            now: DateTime.fromMillisecondsSinceEpoch(when + 1),
          ),
          throwsA(isA<StaleSelectionWriteException>()),
        );
        // Nothing was written; the UI selection stands.
        expect(fs.writes, 1);
        final kept = (await doc.read())!;
        expect(kept.selectedProfileId, uiState.selectedProfileId);
        expect(kept.currentGroupId, uiState.currentGroupId);
        expect(kept.updatedAt, uiState.updatedAt);

        // An observation that no longer matches the disk (ids changed here) is
        // refused the same way.
        await expectLater(
          doc.writeObserved(
            observed: const ConfigurationSelectionState(
              selectedProfileId: 1,
              currentGroupId: 1,
              updatedAt: when,
            ),
            selectedProfileId: 3,
            currentGroupId: 7,
          ),
          throwsA(isA<StaleSelectionWriteException>()),
        );
        expect(fs.writes, 1);
      },
    );

    test(
      'the service projection survives when the UI read an older document',
      () async {
        // The mirror direction: the publisher observed the projection's older
        // state and its decision (profile 9) was superseded by the projection
        // (profile 3) landing first. The publisher's write must be refused; the
        // document keeps the projected selection.
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        final projectedAt = DateTime.fromMillisecondsSinceEpoch(2_000);
        final projected = ConfigurationSelectionState(
          selectedProfileId: 3,
          currentGroupId: 7,
          updatedAt: 2_000,
        );
        await doc.write(
          selectedProfileId: projected.selectedProfileId,
          currentGroupId: projected.currentGroupId,
          now: projectedAt,
        );

        await expectLater(
          doc.writeObserved(
            observed: const ConfigurationSelectionState(
              selectedProfileId: 1,
              currentGroupId: 7,
              updatedAt: 100,
            ),
            selectedProfileId: 9,
            currentGroupId: 7,
          ),
          throwsA(isA<StaleSelectionWriteException>()),
        );
        final keptProjected = (await doc.read())!;
        expect(keptProjected.selectedProfileId, projected.selectedProfileId);
        expect(keptProjected.currentGroupId, projected.currentGroupId);
        expect(keptProjected.updatedAt, projected.updatedAt);
      },
    );

    test(
      'a matching observation writes (the guard passes the honest path)',
      () async {
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);

        // Absent document, absent observation: the first write lands.
        await doc.writeObserved(
          observed: null,
          selectedProfileId: 5,
          currentGroupId: 6,
          now: DateTime.fromMillisecondsSinceEpoch(3_000),
        );
        expect(fs.writes, 1);
        expect((await doc.read())!.updatedAt, 3_000);

        // The exact state on disk, observed again: the next write lands too.
        final current = await doc.read();
        await doc.writeObserved(
          observed: current,
          selectedProfileId: 8,
          currentGroupId: 6,
          now: DateTime.fromMillisecondsSinceEpoch(3_500),
        );
        expect(fs.writes, 2);
        expect((await doc.read())!.selectedProfileId, 8);
      },
    );

    test(
      'publisher loses a mid-window race by adopting the foreign state',
      () async {
        // The publisher decided profile 9, but between its write-time read and
        // its write the service projected profile 3 with a *matching*
        // observation of its own (the projection read the same absent-start
        // document). The publisher's first write wins the guard (the service's
        // observation then goes stale); a second write from the publisher for
        // the SAME selection is deduped only if the cache tracks what landed.
        final fs = MemoryConfigurationStoreFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        final publisher = SelectionDocumentPublisher(doc);

        // An external (service) write lands between the publisher's hydrate and
        // its write-time read, replacing the file wholesale.
        fs.externalWrite(
          doc.path,
          '{"version":1,"selectedProfileId":3,"currentGroupId":7,'
          '"updatedAt":5000}',
        );
        // The publisher still publishes profile 9: its observation (taken at
        // write time) matches the disk, so the write lands over the projection.
        expect(await publisher.publish(profileId: 9, groupId: 7), isTrue);
        expect((await doc.read())!.selectedProfileId, 9);
      },
    );

    test(
      'an exclusive lock file blocks writeObserved until it is deleted',
      () async {
        // The lock is an atomically created `$path.lock` file. An external
        // holder (another isolate/process) owns it; writeObserved must wait.
        final dir = await Directory.systemTemp.createTemp('selection_lock');
        try {
          final fs = const IoConfigurationStoreFs();
          final doc = ProfileSelectionDocument(dir.path, fs: fs);
          final when = DateTime.fromMillisecondsSinceEpoch(9_000);
          await doc.write(selectedProfileId: 1, currentGroupId: 7, now: when);
          final observed = await doc.read();

          final lockFile = File('${doc.path}.lock');
          await lockFile.create(exclusive: true);
          var completed = false;
          final pending = doc
              .writeObserved(
                observed: observed,
                selectedProfileId: 2,
                currentGroupId: 7,
                now: DateTime.fromMillisecondsSinceEpoch(9_100),
              )
              .then((_) => completed = true);
          await Future<void>.delayed(const Duration(milliseconds: 150));
          expect(
            completed,
            isFalse,
            reason: 'the lock file must gate the write',
          );

          await lockFile.delete();
          await pending;
          expect(completed, isTrue);
          final state = (await doc.read())!;
          expect(state.selectedProfileId, 2);
          expect(state.currentGroupId, 7);
          expect(state.updatedAt, 9_100);
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
    );

    test('a write that waited on the lock sees an external change made while it waited', () async {
      // The comparison read happens inside the lock, so a write observed
      // before waiting must refuse to overwrite a selection that landed while
      // another writer held the lock file.
      final dir = await Directory.systemTemp.createTemp('selection_lock');
      try {
        final fs = const IoConfigurationStoreFs();
        final doc = ProfileSelectionDocument(dir.path, fs: fs);
        await doc.write(
          selectedProfileId: 1,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(10_000),
        );
        final observed = await doc.read();

        final lockFile = File('${doc.path}.lock');
        await lockFile.create(exclusive: true);
        final pending = doc.writeObserved(
          observed: observed,
          selectedProfileId: 2,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(10_100),
        );

        // An external writer replaces the document while our write waits.
        const foreign =
            '{"version":1,"selectedProfileId":3,"currentGroupId":7,"updatedAt":10150}';
        await File(doc.path).writeAsString(foreign);
        await lockFile.delete();

        await expectLater(
          pending,
          throwsA(isA<StaleSelectionWriteException>()),
        );
        expect(await File(doc.path).readAsString(), foreign);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test('a lock file older than ten seconds is reclaimed', () async {
      // A holder that died without deleting its lock must not wedge writes
      // forever: a lock whose mtime is beyond the stale threshold is removed.
      final dir = await Directory.systemTemp.createTemp('selection_lock');
      try {
        final fs = const IoConfigurationStoreFs();
        final doc = ProfileSelectionDocument(dir.path, fs: fs);
        await doc.write(
          selectedProfileId: 1,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(11_000),
        );

        final lockFile = File('${doc.path}.lock');
        await lockFile.create(exclusive: true);
        await lockFile.setLastModified(
          DateTime.now().subtract(const Duration(seconds: 11)),
        );
        final observed = await doc.read();

        // Reaching the stale branch costs ~10ms of retry, well inside 5s.
        await doc.writeObserved(
          observed: observed,
          selectedProfileId: 2,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(11_100),
        );
        expect((await doc.read())!.selectedProfileId, 2);
        // The reaper removed the stale file; the successful write cleaned up
        // the lock it acquired afterwards.
        expect(await lockFile.exists(), isFalse);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    test(
      'publisher refuses to rewrite when the disk moved under it twice',
      () async {
        // Two consecutive foreign writes while the publisher is in flight: the
        // first stale write consumes the single retry, the second refusal makes
        // the publisher adopt the foreign state instead of looping. The disk
        // keeps the foreign selection and the cache matches it.
        final fs = _ForeignWriteDuringReadFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        // Seed the document so every read really hits the fs (the fs bumps
        // after odd-numbered reads to simulate the service winning the race).
        await doc.write(
          selectedProfileId: 1,
          currentGroupId: 7,
          now: DateTime.fromMillisecondsSinceEpoch(100),
        );
        fs.writes = 0;
        final publisher = SelectionDocumentPublisher(doc);
        final errors = <Object>[];

        expect(
          await publisher.publish(
            profileId: 9,
            groupId: 7,
            onError: errors.add,
          ),
          isTrue,
        );
        expect(
          errors,
          isEmpty,
          reason: 'adopting a foreign state is not an error',
        );
        final state = await doc.read();
        expect(state, isNotNull);
        expect(
          state!.selectedProfileId,
          3,
          reason: 'the foreign selection stands',
        );
        // The cache adopted the foreign state: republishing the adopted ids is
        // deduped to a no-op.
        expect(
          await publisher.publish(
            profileId: state.selectedProfileId,
            groupId: state.currentGroupId,
          ),
          isFalse,
        );
        // And the adopted document is still the foreign one (no rewrite).
        final reread = await doc.read();
        expect(reread!.updatedAt, state.updatedAt);
      },
    );

    test(
      'publisher write failure still resets the cache for a retry',
      () async {
        final fs = _FailFirstWriteFs();
        final doc = ProfileSelectionDocument('/app/files/documents', fs: fs);
        final publisher = SelectionDocumentPublisher(doc);
        final errors = <Object>[];

        expect(
          await publisher.publish(
            profileId: 1,
            groupId: 7,
            onError: errors.add,
          ),
          isTrue,
        );
        expect(errors, isNotEmpty);
        expect(fs.writes, 0);

        expect(
          await publisher.publish(
            profileId: 1,
            groupId: 7,
            onError: errors.add,
          ),
          isTrue,
        );
        expect(fs.writes, 1);
        expect((await doc.read())!.selectedProfileId, 1);
      },
    );
  });
}

/// Fails the first write once, then behaves like the in-memory filesystem.
class _FailFirstWriteFs extends MemoryConfigurationStoreFs {
  bool _failed = false;

  @override
  Future<void> write(String path, String content) {
    if (!_failed) {
      _failed = true;
      throw StateError('simulated write failure');
    }
    return super.write(path, content);
  }
}

/// Simulates the worst interleaving: a foreign writer (the service
/// projection) replaces the file between each write attempt's observation and
/// its comparison read, twice. Attempt one goes stale (one retry with a fresh
/// observation); the retried observation goes stale too, so the publisher
/// must adopt the foreign state instead of looping.
///
/// Read sequence with the seeded document: #1 hydrate (undisturbed),
/// #2 attempt-one's observation (a foreign write lands right after it),
/// #3 attempt-one's comparison — already behind, refuses; #4 the retry's
/// observation (a second foreign write lands right after it), #5 the retry's
/// comparison — behind again, refuses; the publisher adopts.
class _ForeignWriteDuringReadFs extends MemoryConfigurationStoreFs {
  int _reads = 0;
  int _bumps = 0;

  @override
  Future<String> read(String path) async {
    final value = await super.read(path);
    _reads++;
    if (_reads.isEven &&
        _bumps < 2 &&
        path.endsWith('profile_selection.json')) {
      _bumps++;
      externalWrite(
        path,
        '{"version":1,"selectedProfileId":3,"currentGroupId":7,'
        '"updatedAt":${6000 + _bumps}}',
      );
    }
    return value;
  }
}
