// Switching rule/global/direct remembers the configuration and node chosen
// under each mode and replays them on the way back. The memory lives in the Dart
// preferences document; the selection document stays the single build input.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/data/mode_selection.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_fakes.dart';
import 'support/box_harness.dart';
import 'support/configuration_duty.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = boxTestChannel;
  final harness = BoxHarness();
  late StreamController<dynamic> events;

  setUp(() {
    harness.start();
    events = harness.events;
  });
  tearDown(harness.stop);

  Map<String, dynamic> groupRow(int id, String tag, int selectedId) => {
    'id': id,
    'tag': tag,
    'selected': id == 7 ? 'A' : 'C',
    'selectedId': selectedId,
    'selectable': true,
  };

  Future<BoxController> mount({
    Map<String, dynamic>? preferences,
    int selectedProfile = 7,
    String mode = 'rule',
    BoxFakeKernel? kernel,
    List<MethodCall>? calls,
  }) async {
    final stored = preferences ?? <String, dynamic>{};
    final recorded = calls ?? <MethodCall>[];
    final k = kernel ?? BoxFakeKernel();
    final store = ConfigurationStore(
      path: '/app/files/documents/profiles.json',
      fs: MemoryConfigurationStoreFs(),
    );
    await store.replaceAll(
      ProfilesDocument(
        groups: [
          ConfigurationRow(id: 7, name: 'Rule group'),
          ConfigurationRow(id: 9, name: 'Global group'),
        ],
        profiles: [
          NodeRow(id: 12, type: 'shadowsocks', name: 'A', gid: 7),
          NodeRow(id: 13, type: 'shadowsocks', name: 'B', gid: 7, userOrder: 1),
          NodeRow(id: 20, type: 'shadowsocks', name: 'C', gid: 9),
        ],
      ),
    );
    harness.messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      switch (call.method) {
        case 'ready':
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {
              'status': 'Stopped',
              'selectedProfileId': selectedProfile,
              'mode': mode,
              'modes': ['rule', 'global', 'direct'],
            },
            'groups': [
              groupRow(7, 'Rule group', selectedProfile == 7 ? 12 : 0),
              groupRow(9, 'Global group', selectedProfile == 9 ? 20 : 0),
            ],
            'preferences': stored,
          };
        case 'preferences.set':
          stored.addAll(json((call.arguments as Map)['value']));
          return stored;
        case 'profiles.platform':
          return true;
      }
      return null;
    });
    addTearDown(
      () => harness.messenger.setMockMethodCallHandler(channel, null),
    );
    final box = BoxController(
      channel: channel,
      events: events.stream,
      kernelControl: k,
      configurationStoreSource: ConfigurationStoreSource(
        resolvePath: () async => {'path': '/app/databases/sager_net.db'},
        store: store,
      ),
    );
    addTearDown(box.dispose);
    await box.initialize();
    return box;
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 5));

  List<Map<String, dynamic>> mirrors(List<MethodCall> calls) => [
    for (final call in calls)
      if (dutyOp(call) == 'selection.mirror') dutyPayload(call),
  ];

  /// The host's next push after a mode/selection move.
  Future<void> hostMoved({
    required int selectedProfile,
    required String mode,
  }) async {
    events.add({
      'type': 'dashboard',
      'value': {
        'status': 'Stopped',
        'selectedProfileId': selectedProfile,
        'mode': mode,
        'modes': ['rule', 'global', 'direct'],
      },
    });
    events.add({
      'type': 'groups',
      'value': [
        groupRow(7, 'Rule group', selectedProfile == 7 ? 12 : 0),
        groupRow(9, 'Global group', selectedProfile == 9 ? 20 : 0),
      ],
    });
    await settle();
  }

  test(
    'returning to a mode restores the configuration and node it had',
    () async {
      final calls = <MethodCall>[];
      final preferences = <String, dynamic>{};
      final box = await mount(preferences: preferences, calls: calls);

      // rule: 7/12. Leave it for global.
      await box.modeSet('global');
      await settle();
      expect(decodeModeSelections(preferences[modeSelectionPreferenceKey]), {
        'rule': (groupId: 7, memberId: 12),
      });

      // The host pushes the global frame; the user then picks another
      // configuration there.
      await hostMoved(selectedProfile: 9, mode: 'global');
      expect(await box.configurationSelect(9), true);
      await hostMoved(selectedProfile: 9, mode: 'global');
      expect(box.selectedConfigurationId, 9);
      expect(box.selectedMemberId, 20);

      calls.clear();
      expect(await box.modeSet('rule'), true);
      await settle();

      // The way out remembered global's own choice, and rule's memory was
      // replayed through the ordinary selection path before the reload.
      expect(decodeModeSelections(preferences[modeSelectionPreferenceKey]), {
        'rule': (groupId: 7, memberId: 12),
        'global': (groupId: 9, memberId: 20),
      });
      expect(mirrors(calls).last, {'profileId': 12, 'groupId': 7});
    },
  );

  test(
    'a deleted node falls back to its configuration\'s first member',
    () async {
      final calls = <MethodCall>[];
      final box = await mount(
        preferences: {
          modeSelectionPreferenceKey: {
            'rule': {'groupId': 7, 'memberId': 99},
          },
        },
        selectedProfile: 9,
        mode: 'global',
        calls: calls,
      );

      calls.clear();
      expect(await box.modeSet('rule'), true);
      await settle();
      expect(mirrors(calls).last, {'profileId': 12, 'groupId': 7});
    },
  );

  test('a deleted configuration keeps the current choice', () async {
    final calls = <MethodCall>[];
    final box = await mount(
      preferences: {
        modeSelectionPreferenceKey: {
          'rule': {'groupId': 88, 'memberId': 99},
        },
      },
      selectedProfile: 9,
      mode: 'global',
      calls: calls,
    );

    calls.clear();
    expect(await box.modeSet('rule'), true);
    await settle();
    expect(mirrors(calls), isEmpty);
  });

  test('a refused switch puts the previous selection back', () async {
    final calls = <MethodCall>[];
    final kernel = BoxFakeKernel();
    final box = await mount(
      preferences: {
        modeSelectionPreferenceKey: {
          'rule': {'groupId': 7, 'memberId': 12},
        },
      },
      selectedProfile: 9,
      mode: 'global',
      kernel: kernel,
      calls: calls,
    );
    kernel.setModeBehavior = (_) async =>
        throw PlatformException(code: 'mode', message: 'switch refused');

    calls.clear();
    expect(await box.modeSet('rule'), false);
    await settle();
    // The restore was attempted first; the rollback returns the selection to
    // the mode that is still active.
    expect(mirrors(calls), [
      {'profileId': 12, 'groupId': 7},
      {'profileId': 20, 'groupId': 9},
    ]);
  });

  test('a mode with no memory leaves the current choice alone', () async {
    final calls = <MethodCall>[];
    final preferences = <String, dynamic>{};
    final box = await mount(preferences: preferences, calls: calls);

    calls.clear();
    expect(await box.modeSet('direct'), true);
    await settle();
    expect(mirrors(calls), isEmpty);
    // The way out still records the mode being left.
    expect(decodeModeSelections(preferences[modeSelectionPreferenceKey]), {
      'rule': (groupId: 7, memberId: 12),
    });
  });

  test('selecting a node only records its mode, never switches', () async {
    final kernel = BoxFakeKernel();
    final preferences = <String, dynamic>{
      nodeModePreferenceKey: {'20': 'rule'},
    };
    final box = await mount(
      preferences: preferences,
      selectedProfile: 9,
      mode: 'global',
      kernel: kernel,
    );

    expect(await box.configurationSelectProfile(20), true);
    await settle();
    expect(
      kernel.modeCalls,
      isEmpty,
      reason: 'the user picked a node, not a mode',
    );
    expect(decodeNodeModes(preferences[nodeModePreferenceKey]), {20: 'global'});
    expect(kernel.selectionCalls, 1);
  });

  test('choosing a node with no memory records the active mode', () async {
    final kernel = BoxFakeKernel();
    final preferences = <String, dynamic>{};
    final box = await mount(
      preferences: preferences,
      selectedProfile: 7,
      mode: 'rule',
      kernel: kernel,
    );

    expect(await box.configurationSelect(9), true);
    await settle();
    expect(kernel.modeCalls, isEmpty);
    expect(decodeNodeModes(preferences[nodeModePreferenceKey]), {20: 'rule'});
  });

  test('the startup restore does not record a node mode', () async {
    final kernel = BoxFakeKernel();
    final preferences = <String, dynamic>{
      nodeModePreferenceKey: {'20': 'global'},
    };
    final box = await mount(
      preferences: preferences,
      selectedProfile: 7,
      mode: 'rule',
      kernel: kernel,
    );

    expect(await box.configurationSelect(9, rememberNodeMode: false), true);
    await settle();
    expect(kernel.modeCalls, isEmpty);
    expect(preferences[nodeModePreferenceKey], {'20': 'global'});
  });

  test(
    'a node used under another mode is not restored by the old memory',
    () async {
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      final preferences = <String, dynamic>{
        modeSelectionPreferenceKey: {
          'global': {'groupId': 9, 'memberId': 20},
        },
        nodeModePreferenceKey: {'20': 'rule'},
      };
      final box = await mount(
        preferences: preferences,
        selectedProfile: 7,
        mode: 'rule',
        kernel: kernel,
        calls: calls,
      );

      calls.clear();
      expect(await box.modeSet('global'), true);
      await settle();
      // 20 was moved to rule after global remembered it, so that memory stands
      // aside; the node record has no other global node to offer.
      expect(kernel.modeCalls, ['global']);
      expect(mirrors(calls), isEmpty);
      expect(preferences[nodeModePreferenceKey], {'20': 'rule'});
    },
  );

  test('the node record supplies a node when the mode has no memory', () async {
    final calls = <MethodCall>[];
    final kernel = BoxFakeKernel();
    final preferences = <String, dynamic>{
      nodeModePreferenceKey: {'13': 'rule'},
    };
    final box = await mount(
      preferences: preferences,
      selectedProfile: 9,
      mode: 'global',
      kernel: kernel,
      calls: calls,
    );

    calls.clear();
    expect(await box.modeSet('rule'), true);
    await settle();
    expect(mirrors(calls).last, {'profileId': 13, 'groupId': 7});
  });
}
