import 'package:flrone/box_types.dart' show Json;
import 'package:flrone/data/selection_restore.dart';
import 'package:flutter_test/flutter_test.dart';

/// These tests drive the helper directly: no BoxController, no method channel.
/// The callbacks stand in for the controller's live state, and the recorded
/// ids make both the one-shot gate and the retry budget visible.
void main() {
  late bool remote;
  late int currentId;
  late List<Json> catalog;
  late int? profilesMode;
  late int savedGroup;
  late List<int> selectedIds;
  late Future<bool> Function(int id) selectResult;

  SelectionRestore build() {
    remote = false;
    currentId = -1;
    catalog = [
      {'id': 10},
    ];
    profilesMode = null;
    savedGroup = 10;
    selectedIds = <int>[];
    selectResult = (id) async => true;
    return SelectionRestore(
      isRemote: () => remote,
      selectedConfigurationId: () => currentId,
      configurations: () => catalog,
      profilesMode: () => profilesMode,
      readSelection: () async => (memberId: 11, groupId: savedGroup),
      isSingleNodeContainer: (id) => catalog.any(
        (profile) =>
            (profile['id'] as num?)?.toInt() == id && profile['single'] == true,
      ),
      selectQuietly: (id) {
        selectedIds.add(id);
        return selectResult(id);
      },
    );
  }

  /// Let the `unawaited` closure behind [SelectionRestore.maybeRestore] finish.
  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test(
    'FD-08: a throwing select is contained and still budgets the retry',
    () async {
      final restore = build();
      restore.dashboardArrived();
      var attempts = 0;
      selectResult = (id) async {
        attempts++;
        if (attempts == 1) {
          throw StateError('the engine went away mid-restore');
        }
        return true;
      };

      restore.maybeRestore();
      await settle();
      expect(selectedIds, [10]);

      // The throw counted as a failure (no unhandled async error escaped) and
      // re-opened the one-shot gate; the next event restores normally.
      restore.maybeRestore();
      await settle();
      expect(selectedIds, [10, 10]);
    },
  );

  test('waits for a dashboard before touching the remembered choice', () async {
    final restore = build();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);

    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);
  });

  test(
    'a remote profile owns the selection and the gate is not consumed',
    () async {
      final restore = build();
      remote = true;
      restore.dashboardArrived();
      restore.maybeRestore();
      await settle();
      expect(selectedIds, isEmpty);

      remote = false;
      restore.maybeRestore();
      await settle();
      expect(selectedIds, [10]);
    },
  );

  test(
    'node mode marks the restore done, even if the mode clears later',
    () async {
      final restore = build();
      profilesMode = 1;
      restore.dashboardArrived();
      restore.maybeRestore();
      await settle();
      expect(selectedIds, isEmpty);

      profilesMode = null;
      restore.maybeRestore();
      await settle();
      expect(selectedIds, isEmpty);
    },
  );

  test('a missing saved id marks the restore done', () async {
    final restore = build();
    savedGroup = 0;
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);

    savedGroup = 10;
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);
  });

  test('an empty catalog stays pending until the directory arrives', () async {
    final restore = build();
    catalog = [];
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);

    catalog = [
      {'id': 10},
    ];
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);
  });

  test('a saved id missing from the catalog marks the restore done', () async {
    final restore = build();
    catalog = [
      {'id': 11},
    ];
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);

    catalog = [
      {'id': 10},
    ];
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);
  });

  test('a real selection is left alone', () async {
    final restore = build();
    catalog = [
      {'id': 10},
      {'id': 20},
    ];
    currentId = 20;
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, isEmpty);

    // The host selection disappears; the remembered group is restored into it.
    currentId = -1;
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);
  });

  test('a leftover single-node container is replaced', () async {
    final restore = build();
    catalog = [
      {'id': 10},
      {'id': 20, 'single': true},
    ];
    currentId = 20;
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);
  });

  test('a transient failure reopens the gate up to three times', () async {
    final restore = build();
    catalog = [
      {'id': 10},
      {'id': 20, 'single': true},
    ];
    currentId = 20;
    restore.dashboardArrived();
    selectResult = (id) async => false;

    for (var attempt = 1; attempt <= 4; attempt++) {
      restore.maybeRestore();
      await settle();
      expect(selectedIds, List<int>.filled(attempt, 10));
    }
    // The fourth refusal closes the gate for good.
    restore.maybeRestore();
    await settle();
    expect(selectedIds, hasLength(4));
  });

  test('a success stops further attempts', () async {
    final restore = build();
    catalog = [
      {'id': 10},
      {'id': 20, 'single': true},
    ];
    currentId = 20;
    restore.dashboardArrived();
    selectResult = (id) async => false;

    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);

    selectResult = (id) async => true;
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10, 10]);

    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10, 10]);
  });

  test('a successful restore never repeats on later events', () async {
    final restore = build();
    restore.dashboardArrived();
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);

    restore.dashboardArrived();
    restore.maybeRestore();
    catalog = [
      {'id': 10},
      {'id': 11},
    ];
    restore.maybeRestore();
    await settle();
    expect(selectedIds, [10]);
  });
}
