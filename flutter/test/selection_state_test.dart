import 'package:flrone/box_types.dart' show Json;
import 'package:flrone/providers/box_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('resolveSelection', () {
    test(
      'selected configuration matching a group resolves member and name',
      () {
        final view = resolveSelection(
          configurationId: 7,
          groups: <Json>[
            {'id': 7, 'selectedId': 42, 'tag': 'Work'},
            {'id': 8, 'selectedId': 1, 'tag': 'Other'},
          ],
          configurations: <Json>[
            {'id': 7, 'name': 'Work profile'},
            {'id': 8, 'name': 'Other profile'},
          ],
        );

        expect(view.configurationId, 7);
        expect(view.memberId, 42);
        expect(view.configurationName, 'Work profile');
      },
    );

    test('a counts-only payload carries no id, so nothing matches it', () {
      // The host always sends a group `id` (FlroneGroupsWire.groups), so a row
      // without one never matches: the member resolves to 0 rather than reusing
      // the row's selectedId marker, which is not a member id.
      final view = resolveSelection(
        configurationId: 7,
        groups: <Json>[
          {'tag': 'Work', 'selectedId': 42, 'nodeCount': 5},
        ],
        configurations: <Json>[
          {'id': 7, 'name': 'Work profile'},
        ],
      );

      expect(view.configurationId, 7);
      expect(view.memberId, 0);
      expect(view.configurationName, 'Work profile');
    });

    test('the id-carrying wire shape resolves the member and the name', () {
      // The shape the host actually sends: every group carries an id, so the
      // selected configuration's row names the member directly.
      final view = resolveSelection(
        configurationId: 7,
        groups: <Json>[
          {'id': 7, 'tag': 'Work', 'selected': 'Docs', 'selectedId': 42},
          {'id': 8, 'tag': 'Other', 'selectedId': 1},
        ],
        configurations: <Json>[
          {'id': 7, 'name': 'Work profile'},
          {'id': 8, 'name': 'Other profile'},
        ],
      );

      expect(view.configurationId, 7);
      expect(view.memberId, 42);
      expect(view.configurationName, 'Work profile');
    });

    test('empty selection resolves to no member and no name', () {
      for (final id in [-1, 0]) {
        final view = resolveSelection(
          configurationId: id,
          groups: <Json>[
            {'id': 7, 'selectedId': 42},
          ],
          configurations: <Json>[
            {'id': 7, 'name': 'Work profile'},
          ],
        );

        expect(view.configurationId, id);
        expect(view.memberId, 0);
        expect(view.configurationName, isNull);
      }
    });

    test('ids present but no match yet does not reuse a stale marker', () {
      // An event that predates the selection must not resurrect the previous
      // configuration's member: with ids present, only an id match counts.
      final view = resolveSelection(
        configurationId: 9,
        groups: <Json>[
          {'id': 7, 'selectedId': 42},
        ],
        configurations: const <Json>[],
      );

      expect(view.memberId, 0);
      expect(view.configurationName, isNull);
    });

    test('matching group without a selectedId resolves the member to 0', () {
      final view = resolveSelection(
        configurationId: 7,
        groups: <Json>[
          {'id': 7, 'tag': 'Work'},
        ],
        configurations: <Json>[
          {'id': 7, 'name': 'Work profile'},
        ],
      );

      expect(view.memberId, 0);
      expect(view.configurationName, 'Work profile');
    });
  });

  group('selection providers', () {
    test('selectionProvider composes the existing read providers', () {
      final container = ProviderContainer(
        overrides: [
          selectedConfigurationIdProvider.overrideWithValue(7),
          groupsProvider.overrideWithValue(<Json>[
            {'id': 7, 'selectedId': 42},
          ]),
          configurationsProvider.overrideWithValue(<Json>[
            {'id': 7, 'name': 'Work profile'},
          ]),
        ],
      );
      addTearDown(container.dispose);

      final view = container.read(selectionProvider);
      expect(view.configurationId, 7);
      expect(view.memberId, 42);
      expect(view.configurationName, 'Work profile');

      // The member-id provider is the same resolution, exposed on its own.
      expect(container.read(selectedMemberIdProvider), 42);
    });
  });
}
