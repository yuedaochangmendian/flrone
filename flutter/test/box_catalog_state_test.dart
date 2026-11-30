import 'package:flrone/box_types.dart' show Json;
import 'package:flrone/data/box_catalog_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('replaceConfigurations swaps the whole list', () {
    final state = BoxCatalogState();
    final first = <Json>[
      {'id': 1},
    ];
    final second = <Json>[
      {'id': 2},
      {'id': 3},
    ];

    state.replaceConfigurations(first);
    expect(state.configurations, same(first));

    state.replaceConfigurations(second);
    expect(state.configurations, same(second));
  });

  test('seedGroups sets rows and marks the catalog received', () {
    final state = BoxCatalogState();
    final rows = <Json>[
      {'tag': 'A'},
    ];
    expect(state.groupsReceived, isFalse);

    state.seedGroups(rows);
    expect(state.groups, same(rows));
    expect(state.groupsReceived, isTrue);
  });

  group('applyGroups', () {
    test('keeps prior items when the count still describes them', () {
      final items = <Json>[
        {'id': 1},
        {'id': 2},
      ];
      final state = BoxCatalogState()
        ..seedGroups([
          {'tag': 'A', 'nodeCount': 2, 'items': items},
        ]);

      state.applyGroups([
        {'tag': 'A', 'nodeCount': 2, 'items': <Json>[]},
      ]);

      expect(state.groups, hasLength(1));
      expect(state.groups.single['items'], same(items));
      expect(state.groupsReceived, isTrue);
    });

    test('drops prior items when the count changed', () {
      final items = <Json>[
        {'id': 1},
        {'id': 2},
      ];
      final state = BoxCatalogState()
        ..seedGroups([
          {'tag': 'A', 'nodeCount': 2, 'items': items},
        ]);

      state.applyGroups([
        {'tag': 'A', 'nodeCount': 3, 'items': <Json>[]},
      ]);

      expect(state.groups.single['items'], isEmpty);
      expect(state.groupsReceived, isTrue);
    });

    test('keeps non-empty incoming items as-is', () {
      final incomingItems = <Json>[
        {'id': 9},
      ];
      final state = BoxCatalogState()
        ..seedGroups([
          {
            'tag': 'A',
            'nodeCount': 1,
            'items': <Json>[
              {'id': 1},
            ],
          },
        ]);

      state.applyGroups([
        {'tag': 'A', 'nodeCount': 1, 'items': incomingItems},
      ]);

      expect(state.groups.single['items'], same(incomingItems));
    });

    test('empty incoming clears the groups but still marks received', () {
      final state = BoxCatalogState()
        ..seedGroups([
          {'tag': 'A', 'nodeCount': 1, 'items': <Json>[]},
        ]);

      state.applyGroups(const []);

      expect(state.groups, isEmpty);
      expect(state.groupsReceived, isTrue);
    });
  });

  test('invalidateGroupNodes and clearCaches drop rows and revision', () {
    final state = BoxCatalogState()
      ..groupNodesCache = [
        {'tag': 'A'},
      ]
      ..groupNodesCacheRevision = 7;

    state.invalidateGroupNodes();
    expect(state.groupNodesCache, isNull);
    expect(state.groupNodesCacheRevision, -1);

    state
      ..groupNodesCache = [
        {'tag': 'B'},
      ]
      ..groupNodesCacheRevision = 9;
    state.clearCaches();
    expect(state.groupNodesCache, isNull);
    expect(state.groupNodesCacheRevision, -1);
  });

  test('row getters return the same list until replaced', () {
    final state = BoxCatalogState();
    final configurations = <Json>[
      {'id': 1},
    ];
    final groups = <Json>[
      {'tag': 'A'},
    ];

    state.replaceConfigurations(configurations);
    state.seedGroups(groups);
    expect(state.configurations, same(configurations));
    expect(state.groups, same(groups));

    final replacement = <Json>[
      {'id': 2},
    ];
    state.replaceConfigurations(replacement);
    expect(state.configurations, same(replacement));
    expect(state.groups, same(groups));
  });
}
