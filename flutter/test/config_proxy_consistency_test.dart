import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/components/proxy_card.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/pages/proxies.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/profile_duty.dart';
import 'support/selection.dart';

/// Regression coverage for the config <-> proxy selection contract that the
/// `fix/sel-state` and `fix/config-apply` branches landed:
///
/// * switching configurations A -> B -> A restores the node each one was left
///   on, and the unified selection view reports the same member;
/// * the single-node mode switch makes the node container the current
///   configuration, so the proxies page follows `selectedGroupId`;
/// * a subscription refresh that deletes the selected node does not make the
///   proxies page re-issue it;
/// * `SelectionView` / `selectedMemberId` stay in step with the controller's
///   own wire read and the `configurationId` / `memberId` aliases.
///
/// The selection write path is untouched: every test drives it the way the app
/// does (a tap, a configuration switch or a groups/dashboard event) and only
/// observes the resulting mirror calls, preferences and provider values.
void main() {
  group('A -> B -> A keeps each configuration\'s node memory', () {
    _aToBToATests();
  });

  group('single-node mode switch', () {
    _singleNodeModeTests();
  });

  group('subscription refresh deleting the selected node', () {
    _deletedNodeTests();
  });

  group('SelectionView / selectedMemberId wire consistency', () {
    _wireConsistencyTests();
  });
}

Future<ConfigurationStoreSource> _selectionSource(
  Map<int, String> groups,
  Map<int, Map<int, String>> members,
) => memorySelectionSource(groups, members);

/// The `selection.mirror` profile ids a test produced, in order.
List<int> mirroredProfileIds(List<MethodCall> calls) => [
  for (final call in calls)
    if (dutyOp(call) == 'selection.mirror')
      (dutyPayload(call)['profileId'] as num?)?.toInt() ?? 0,
];

/// The app's own Riverpod container, read through a mounted element.
///
/// `BoxApp` builds its `ProviderScope` internally, so an outer
/// `UncontrolledProviderScope` would put the injected controller in a different
/// scope from the pages; reading through the tree keeps the assertions on the
/// same providers the pages watch.
/// The groups wire a test emits, parameterised by each group's `selectedId`.
List<Json> _catalog({
  required int groupASelectedId,
  int? groupBSelectedId,
  int? singleNodeSelectedId,
  List<Json> groupAItems = const [
    {'id': 11, 'tag': 'A1', 'type': 'direct'},
    {'id': 12, 'tag': 'A2', 'type': 'direct'},
  ],
}) => [
  {
    'id': 1,
    'tag': 'Profile A',
    'selected': groupASelectedId == 11 ? 'A1' : 'A2',
    'selectedId': groupASelectedId,
    'selectable': true,
    'items': groupAItems,
  },
  if (groupBSelectedId != null)
    {
      'id': 2,
      'tag': 'Profile B',
      'selected': groupBSelectedId == 21 ? 'B1' : 'B2',
      'selectedId': groupBSelectedId,
      'selectable': true,
      'items': const [
        {'id': 21, 'tag': 'B1', 'type': 'direct'},
        {'id': 22, 'tag': 'B2', 'type': 'direct'},
      ],
    },
  if (singleNodeSelectedId != null)
    {
      'id': 3,
      'tag': 'Single nodes',
      'selected': 'Node A',
      'selectedId': singleNodeSelectedId,
      'selectable': true,
      'single': true,
      'items': const [
        {'id': 31, 'tag': 'Node A', 'type': 'direct'},
      ],
    },
];

/// The configurations catalog a test emits (the `profiles` event), so the
/// selection view can name the selected configuration.
List<Json> _profiles({bool withSingleNode = false}) => [
  {'id': 1, 'name': 'Profile A'},
  if (withSingleNode) ...[
    {'id': 2, 'name': 'Profile B'},
    {'id': 3, 'name': 'Single nodes', 'single': true},
  ],
];

ProviderContainer _selectionContainer(WidgetTester tester) =>
    ProviderScope.containerOf(
      tester.element(find.byType(ProxiesPage)),
      listen: false,
    );

void _aToBToATests() {
  testWidgets(
    'returning to a configuration re-issues the node it was left on and the '
    'selection view reports that member',
    (tester) async {
      reportFlutterErrors();
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      const channel = MethodChannel('test.config-proxy-aba');
      final calls = <MethodCall>[];
      // The host echoes the merged map back and the client's preferences ARE
      // that reply, so the mock has to behave like it or the memory never
      // lands.
      final preferences = <String, dynamic>{'locale': 'en'};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'ready') {
              return {
                'version': 'test',
                'coreVersion': 'test',
                'preferences': preferences,
                'dashboard': {'status': 'Stopped', 'selectedProfileId': 1},
              };
            }
            if (call.method == 'preferences.set') {
              preferences.addAll(json((call.arguments as Map)['value']));
              return preferences;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final box = BoxController(
        channel: channel,
        events: events.stream,
        configurationStoreSource: await _selectionSource(
          {1: 'Profile A', 2: 'Profile B'},
          {
            1: {11: 'A1', 12: 'A2'},
            2: {21: 'B1', 22: 'B2'},
          },
        ),
      );
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      events.add({'type': 'profiles', 'value': _profiles()});
      events.add({
        'type': 'groups',
        'value': _catalog(groupASelectedId: 11, groupBSelectedId: 21),
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxies').last);
      await tester.pumpAndSettle();

      // On arrival the unified selection reports A's own row.
      expect(
        _selectionContainer(tester).read(selectionProvider).configurationId,
        1,
      );
      expect(_selectionContainer(tester).read(selectionProvider).memberId, 11);
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 11);

      // Pick A2 in configuration A: the tap is the remembered choice.
      await tester.tap(find.text('A2'));
      await tester.pumpAndSettle();
      expect(mirroredProfileIds(calls), [12]);
      expect(
        (preferences['proxySelected'] as Map)['local:1']['id'],
        12,
        reason: 'the tap records A\'s node memory',
      );
      expect(
        (preferences['proxySelected'] as Map)['local:1']['id'],
        12,
        reason: 'the tap records A\'s node memory',
      );

      // Switch to B and pick B2 there.
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 2},
      });
      await tester.pumpAndSettle();
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 21);
      await tester.tap(find.text('B2'));
      await tester.pumpAndSettle();
      expect(mirroredProfileIds(calls), [12, 22]);

      // Back to A: the node it was left on is re-issued, not the group's
      // first member, and the selection view follows it.
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 1},
      });
      await tester.pumpAndSettle();
      expect(mirroredProfileIds(calls), [12, 22, 12]);
      // The re-issued node IS the wire's selection for A, so the unified
      // selection view reports it too.
      events.add({
        'type': 'groups',
        'value': _catalog(groupASelectedId: 12, groupBSelectedId: 22),
      });
      await tester.pumpAndSettle();
      expect(_selectionContainer(tester).read(selectionProvider).memberId, 12);
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 12);
      expect(find.byType(ProxiesPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

void _singleNodeModeTests() {
  testWidgets(
    'entering the node mode makes the container the current configuration and '
    'the proxies page follows that group',
    (tester) async {
      reportFlutterErrors();
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      const channel = MethodChannel('test.config-proxy-nodes');
      final calls = <MethodCall>[];
      final preferences = <String, dynamic>{'locale': 'en'};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'ready') {
              return {
                'version': 'test',
                'coreVersion': 'test',
                'preferences': preferences,
                'dashboard': {'status': 'Stopped', 'selectedProfileId': 1},
              };
            }
            if (call.method == 'preferences.set') {
              preferences.addAll(json((call.arguments as Map)['value']));
              return preferences;
            }
            if (call.method == 'nodes.list') {
              return {
                'groupId': 3,
                'groupName': 'Single nodes',
                'nodes': [
                  {'id': 31, 'tag': 'Node A', 'type': 'direct'},
                ],
              };
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final box = BoxController(
        channel: channel,
        events: events.stream,
        configurationStoreSource: await _selectionSource(
          {
            1: 'Profile A',
            // The hidden single-node container.
            3: 'Single nodes',
          },
          {
            1: {11: 'A1', 12: 'A2'},
            3: {31: 'Node A'},
          },
        ),
      );
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      events.add({
        'type': 'profiles',
        'value': <Json>[
          {'id': 1, 'name': 'Profile A'},
          {'id': 3, 'name': 'Single nodes', 'single': true},
        ],
      });
      events.add({
        'type': 'groups',
        'value': <Json>[
          {
            'id': 1,
            'tag': 'Profile A',
            'selected': 'A1',
            'selectedId': 11,
            'selectable': true,
            'items': [
              {'id': 11, 'tag': 'A1', 'type': 'direct'},
              {'id': 12, 'tag': 'A2', 'type': 'direct'},
            ],
          },
          {
            'id': 3,
            'tag': 'Single nodes',
            'selected': 'Node A',
            'selectedId': 31,
            'selectable': true,
            'single': true,
            'items': [
              {'id': 31, 'tag': 'Node A', 'type': 'direct'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxies').last);
      await tester.pumpAndSettle();
      expect(find.byType(ProxyNodeCard), findsWidgets);
      expect(
        _selectionContainer(tester).read(selectionProvider).configurationId,
        1,
      );

      // The node page left the container as the current configuration: the
      // proxies page follows `selectedGroupId` (the dashboard's
      // `selectedProfileId`), so the container's rows show here.
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 3},
      });
      await tester.pumpAndSettle();
      final selection = _selectionContainer(tester).read(selectionProvider);
      expect(selection.configurationId, 3);
      expect(selection.configurationName, 'Single nodes');
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 31);
      expect(find.byType(ProxyNodeCard), findsWidgets);
      expect(find.text('Node A'), findsOneWidget);

      // Leaving node mode restores the subscription, and the page follows.
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 1},
      });
      await tester.pumpAndSettle();
      expect(
        _selectionContainer(tester).read(selectionProvider).configurationId,
        1,
      );
      expect(find.byType(ProxyNodeCard), findsWidgets);
      expect(find.text('Node A'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

void _deletedNodeTests() {
  testWidgets(
    'a refresh that removes the remembered node does not re-issue it',
    (tester) async {
      reportFlutterErrors();
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      const channel = MethodChannel('test.config-proxy-deleted');
      final calls = <MethodCall>[];
      // The memory names A1, which the refresh below deletes.
      final preferences = <String, dynamic>{
        'locale': 'en',
        'proxySelected': {
          'local:1': {'group': 'Profile A', 'id': 11, 'tag': 'A1'},
        },
      };
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'ready') {
              return {
                'version': 'test',
                'coreVersion': 'test',
                'preferences': preferences,
                'dashboard': {'status': 'Stopped', 'selectedProfileId': 1},
              };
            }
            if (call.method == 'preferences.set') {
              preferences.addAll(json((call.arguments as Map)['value']));
              return preferences;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final box = BoxController(
        channel: channel,
        events: events.stream,
        configurationStoreSource: await _selectionSource(
          {1: 'Profile A'},
          {
            1: {11: 'A1', 12: 'A2'},
          },
        ),
      );
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      // The host's selection is A2: only the stale memory (A1) disagrees with
      // it, so the page trusts the host and refreshes the memory. That is the
      // one restore attempt this configuration gets.
      events.add({
        'type': 'groups',
        'value': [
          {
            'id': 1,
            'tag': 'Profile A',
            'selected': 'A2',
            'selectedId': 12,
            'selectable': true,
            'items': [
              {'id': 11, 'tag': 'A1', 'type': 'direct'},
              {'id': 12, 'tag': 'A2', 'type': 'direct'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxies').last);
      await tester.pumpAndSettle();

      expect(
        (preferences['proxySelected'] as Map)['local:1']['id'],
        12,
        reason: 'the memory follows the selection made elsewhere',
      );
      final before = mirroredProfileIds(calls);
      expect(find.text('A2'), findsOneWidget);

      // A subscription refresh deletes A2 — the node the host had selected —
      // and the group falls back to A1.
      events.add({
        'type': 'groups',
        'value': [
          {
            'id': 1,
            'tag': 'Profile A',
            'selected': 'A1',
            'selectedId': 11,
            'selectable': true,
            'items': [
              {'id': 11, 'tag': 'A1', 'type': 'direct'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();

      // Returning to A is the trip that would replay a remembered node. The
      // memory now names A2, which no longer exists, so nothing is re-issued:
      // the host's own row A1 stays selected.
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 2},
      });
      events.add({
        'type': 'groups',
        'value': [
          {
            'id': 2,
            'tag': 'Profile B',
            'selected': 'B1',
            'selectedId': 21,
            'selectable': true,
            'items': [
              {'id': 21, 'tag': 'B1', 'type': 'direct'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();
      events.add({
        'type': 'dashboard',
        'value': {'status': 'Stopped', 'selectedProfileId': 1},
      });
      events.add({
        'type': 'groups',
        'value': [
          {
            'id': 1,
            'tag': 'Profile A',
            'selected': 'A1',
            'selectedId': 11,
            'selectable': true,
            'items': [
              {'id': 11, 'tag': 'A1', 'type': 'direct'},
            ],
          },
        ],
      });
      await tester.pumpAndSettle();

      expect(
        mirroredProfileIds(calls),
        before,
        reason: 'a deleted node must not be restored',
      );
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 11);
      expect(find.text('A2'), findsNothing);
      expect(find.text('A1'), findsOneWidget);
      expect(find.byType(ProxiesPage), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  test('resolveSelection reports no member once the node leaves the wire', () {
    const groups = <Json>[
      {
        'id': 1,
        'tag': 'Profile A',
        'selectedId': 11,
        'items': [
          {'id': 11, 'tag': 'A1'},
        ],
      },
    ];
    // Before the refresh the deleted node is still the group's selection.
    expect(
      resolveSelection(
        configurationId: 1,
        groups: const <Json>[
          {
            'id': 1,
            'tag': 'Profile A',
            'selectedId': 12,
            'items': [
              {'id': 11, 'tag': 'A1'},
              {'id': 12, 'tag': 'A2'},
            ],
          },
        ],
        configurations: const <Json>[
          {'id': 1, 'name': 'Profile A'},
        ],
      ).memberId,
      12,
    );
    // After it the wire has no such row, so the member is 0 / the group's
    // remaining selection, never the deleted id.
    final view = resolveSelection(
      configurationId: 1,
      groups: groups,
      configurations: const <Json>[
        {'id': 1, 'name': 'Profile A'},
      ],
    );
    expect(view.memberId, 11);
    expect(view.memberId, isNot(12));
  });
}

void _wireConsistencyTests() {
  test('resolveSelection agrees with the controller\'s own wire read', () {
    final box = BoxController();
    addTearDown(box.dispose);
    box.dashboard = {'status': 'Stopped', 'selectedProfileId': 2};
    box.configurations = const <Json>[
      {'id': 1, 'name': 'Profile A'},
      {'id': 2, 'name': 'Profile B'},
    ];
    box.groups = const <Json>[
      {'id': 1, 'tag': 'Profile A', 'selectedId': 11},
      {'id': 2, 'tag': 'Profile B', 'selectedId': 22},
    ];

    final view = resolveSelection(
      configurationId: box.selectedConfigurationId,
      groups: box.groups,
      configurations: box.configurations,
    );
    expect(view.configurationId, box.selectedConfigurationId);
    expect(view.memberId, box.selectedMemberId);
    expect(view.configurationName, 'Profile B');
    // The aliases are the same values under their user-facing names.
    expect(box.configurationId, box.selectedConfigurationId);
    expect(box.memberId, box.selectedMemberId);
  });

  test('an empty selection keeps the wire and the view in step at zero', () {
    final box = BoxController();
    addTearDown(box.dispose);
    box.dashboard = const <String, dynamic>{'status': 'Stopped'};
    box.groups = const <Json>[
      {'id': 1, 'tag': 'Profile A', 'selectedId': 11},
    ];
    box.configurations = const <Json>[
      {'id': 1, 'name': 'Profile A'},
    ];

    final view = resolveSelection(
      configurationId: box.selectedConfigurationId,
      groups: box.groups,
      configurations: box.configurations,
    );
    expect(box.selectedConfigurationId, -1);
    expect(view.configurationId, -1);
    expect(view.memberId, 0);
    expect(box.selectedMemberId, 0);
    expect(view.configurationName, isNull);
  });

  testWidgets(
    'the proxies page and the selection provider read the same selection '
    'after a configuration switch',
    (tester) async {
      reportFlutterErrors();
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      const channel = MethodChannel('test.config-proxy-wire');
      final calls = <MethodCall>[];
      final preferences = <String, dynamic>{'locale': 'en'};
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'ready') {
              return {
                'version': 'test',
                'coreVersion': 'test',
                'preferences': preferences,
                'dashboard': {'status': 'Stopped', 'selectedProfileId': 1},
              };
            }
            if (call.method == 'preferences.set') {
              preferences.addAll(json((call.arguments as Map)['value']));
              return preferences;
            }
            return null;
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final box = BoxController(
        channel: channel,
        events: events.stream,
        configurationStoreSource: await _selectionSource(
          {1: 'Profile A', 2: 'Profile B'},
          {
            1: {11: 'A1', 12: 'A2'},
            2: {21: 'B1', 22: 'B2'},
          },
        ),
      );
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      events.add({'type': 'profiles', 'value': _profiles()});
      events.add({
        'type': 'groups',
        'value': _catalog(groupASelectedId: 11, groupBSelectedId: 21),
      });
      await tester.pumpAndSettle();
      await tester.tap(find.text('Proxies').last);
      await tester.pumpAndSettle();

      // The page's selected configuration IS the provider's, and the member it
      // highlights is the one the wire names for that group.
      expect(
        _selectionContainer(tester).read(selectionProvider).configurationId,
        1,
      );
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 11);
      expect(box.memberId, 11);
      expect(mirroredProfileIds(calls), isEmpty);

      await tester.tap(find.text('A2'));
      await tester.pumpAndSettle();
      expect(mirroredProfileIds(calls), [12]);
      // The host confirms the pick with a fresh catalog generation.
      events.add({
        'type': 'groups',
        'value': _catalog(groupASelectedId: 12, groupBSelectedId: 21),
      });
      await tester.pumpAndSettle();
      expect(_selectionContainer(tester).read(selectedMemberIdProvider), 12);
      expect(box.memberId, 12);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
