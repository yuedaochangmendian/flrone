// groupSelect fallbacks and platform duty payloads. Split from box_test.dart; assertions are unchanged.

import 'dart:async';

import 'package:flrone/box.dart';
import 'package:flrone/core/action.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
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
  late TestDefaultBinaryMessenger messenger;
  setUp(() {
    harness.start();
    events = harness.events;
    messenger = harness.messenger;
  });
  tearDown(harness.stop);

  group('groupSelect', () {
    Future<BoxController> withKernel(
      BoxFakeKernel kernel,
      List<MethodCall> calls, {
      String? dutyError,
    }) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
          };
        }
        if (call.method == 'profiles.platform' && dutyError != null) {
          throw PlatformException(code: 'duty', message: dutyError);
        }
        return null;
      });
      // Selection resolution is Dart-owned (ADR 0008 S4): the controller needs
      // the profiles document it resolves group/tag/node from.
      final fs = MemoryConfigurationStoreFs();
      final store = ConfigurationStore(
        path: '/app/files/documents/profiles.json',
        fs: fs,
      );
      await store.replaceAll(
        ProfilesDocument(
          groups: [ConfigurationRow(id: 7, name: 'Group A')],
          profiles: [
            NodeRow(id: 12, type: 'shadowsocks', name: 'Node B', gid: 7),
            NodeRow(
              id: 13,
              type: 'shadowsocks',
              name: 'Node C',
              gid: 7,
              userOrder: 1,
            ),
          ],
        ),
      );
      final live = BoxController(
        channel: channel,
        events: events.stream,
        kernelControl: kernel,
        configurationStoreSource: ConfigurationStoreSource(
          resolvePath: () async => {'path': '/app/databases/sager_net.db'},
          store: store,
        ),
      );
      addTearDown(live.dispose);
      await live.initialize();
      return live;
    }

    test(
      'a switched action persists the choice and does not rebuild the core',
      () async {
        final calls = <MethodCall>[];
        final kernel = BoxFakeKernel();
        final bus = BoxSelectionBus({
          'status': 'switched',
          'group': 'proxy',
          'member': 'pool-1',
        });
        kernel.attachedBus = bus;
        final live = await withKernel(kernel, calls);

        expect(await live.groupSelect('Group A', 'Node B', nodeId: 12), true);
        expect(bus.methods, [ActionMethod.groupsSelect]);
        expect(bus.payloads.single, {
          'group': 'Group A',
          'tag': 'Node B',
          'nodeId': 12,
        });
        expect(dutyOp(calls.last), 'selection.mirror');
        expect(dutyPayload(calls.last), {'profileId': 12, 'groupId': 7});
        expect(calls.map(dutyOp), isNot(contains('selectMember')));
        expect(
          kernel.selectionCalls,
          0,
          reason: 'a live switch must not rebuild the core',
        );
      },
    );

    test(
      'a non-switched status falls back to persistence plus the reload',
      () async {
        final calls = <MethodCall>[];
        final kernel = BoxFakeKernel();
        kernel.attachedBus = BoxSelectionBus({
          'status': 'not-a-selector',
          'reason': 'not a selector',
        });
        final live = await withKernel(kernel, calls);

        expect(await live.groupSelect('Group A', 'Node B', nodeId: 12), true);
        expect(dutyOp(calls.last), 'selection.mirror');
        expect(dutyPayload(calls.last), {'profileId': 12, 'groupId': 7});
        expect(calls.map(dutyOp), isNot(contains('persistSelection')));
        expect(kernel.selectionCalls, 1);
      },
    );

    test('no attached core keeps the channel-only fallback', () async {
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      final live = await withKernel(kernel, calls);

      expect(await live.groupSelect('Group A', 'Node B'), true);
      expect(dutyOp(calls.last), 'selection.mirror');
      expect(dutyPayload(calls.last), {'profileId': 12, 'groupId': 7});
      expect(kernel.selectionCalls, 1);
    });

    test('a failing action falls back instead of failing the tap', () async {
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      kernel.attachedBus = BoxThrowingBus();
      final live = await withKernel(kernel, calls);

      expect(await live.groupSelect('Group A', 'Node B'), true);
      expect(dutyOp(calls.last), 'selection.mirror');
      expect(kernel.selectionCalls, 1);
    });

    test('a failing fallback is reported and answers false', () async {
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      final live = await withKernel(kernel, calls, dutyError: 'no member');
      final message = live.messageEvents.map((e) => e.text).first;

      expect(await live.groupSelect('Group A', 'Node B'), false);
      expect(await message, contains('no member'));
    });

    test('nodeLink uses the Go profileExport slice and falls back when unsupported', () async {
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      final bus = BoxSelectionBus(<String, dynamic>{
        'supported': true,
        'link': 'ss://go-link',
        'jsonLink': 'throne://add/go',
      });
      kernel.attachedBus = bus;
      final live = await withKernel(kernel, calls);

      expect(await live.nodeLink('Group A', 'Node B', false), 'ss://go-link');
      expect(bus.methods, [ActionMethod.profileExport]);
      expect(bus.payloads.single, {'json': '', 'name': 'Node B'});
      expect(await live.nodeLink('Group A', 'Node B', true), 'throne://add/go');

      // The mapping is type-agnostic: the export slice's newer protocols
      // (vmess/vless/trojan/hysteria2/mieru/snell/shadowtls) answer the same
      // link/jsonLink fields as the simple four.
      bus.reply = <String, dynamic>{
        'supported': true,
        'link': 'vmess://go-link',
        'jsonLink': 'throne://add/vmess',
      };
      expect(
        await live.nodeLink('Group A', 'Node B', false),
        'vmess://go-link',
      );
      expect(
        await live.nodeLink('Group A', 'Node B', true),
        'throne://add/vmess',
      );

      // The action's unsupported answer keeps the Kotlin exporter's bytes.
      bus.reply = <String, dynamic>{'supported': false, 'type': 'vless'};
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
          };
        }
        if (call.method == 'profiles.platform') return 'vless://kotlin';
        return null;
      });
      expect(await live.nodeLink('Group A', 'Node B', false), 'vless://kotlin');
      expect(dutyOp(calls.last), 'nodeLink');
    });

    test('node create, parse, commit and edit keep the platform duty payload shape', () async {
      // S8 moved the parsing/validation into the Kotlin host's Go-first routing;
      // the Dart boundary must not drift: same ops, same payload keys, same reply
      // maps the typed form reads (id/groupId/name/type/json and nodes/skipped).
      final calls = <MethodCall>[];
      final kernel = BoxFakeKernel();
      final live = await withKernel(kernel, calls);
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Stopped'},
          };
        }
        return switch (dutyOp(call)) {
          'createNode' => {
            'id': 0,
            'groupId': 7,
            'name': 'VLESS',
            'type': 'VLESS',
            'json': '{"encryption":"none","type":"vless"}',
          },
          'nodeCreate' => {
            'id': 14,
            'name': 'Node D',
            'type': 'VLESS',
            'content': 'vless://node-d',
          },
          'nodeParse' => {
            'nodes': [
              {
                'name': 'Node A',
                'type': 'Shadowsocks',
                'json': '{"type":"shadowsocks"}',
              },
            ],
            'skipped': 0,
            'messages': <String>[],
          },
          'nodeUpdate' => {
            'id': 12,
            'name': 'Renamed',
            'type': 'Shadowsocks',
            'content': 'ss://renamed',
          },
          _ => null,
        };
      });

      final draft = json(await live.createNode('vless'));
      expect(dutyOp(calls.last), 'createNode');
      expect(dutyPayload(calls.last), {'type': 'vless'});
      expect(draft['groupId'], 7);
      expect(draft['json'], contains('vless'));

      final created = json(
        await live.nodeCreate({
          'groupId': 7,
          'name': 'Node D',
          'content': '{"type":"vless"}',
        }),
      );
      expect(dutyOp(calls.last), 'nodeCreate');
      expect(dutyPayload(calls.last), {
        'groupId': 7,
        'name': 'Node D',
        'content': '{"type":"vless"}',
      });
      expect(created['id'], 14);

      final parsed = await live.nodeParse('ss://link');
      expect(dutyOp(calls.last), 'nodeParse');
      expect(dutyPayload(calls.last), {'text': 'ss://link'});
      expect(parsed['nodes'], hasLength(1));
      expect(parsed['skipped'], 0);

      final updated = json(
        await live.nodeUpdate(12, 'Renamed', '{"type":"shadowsocks"}'),
      );
      expect(dutyOp(calls.last), 'nodeUpdate');
      expect(dutyPayload(calls.last), {
        'id': 12,
        'name': 'Renamed',
        'content': '{"type":"shadowsocks"}',
      });
      expect(updated['name'], 'Renamed');
    });
  });
}
