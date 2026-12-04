// The config.prepare selection projection on its own: a real temporary
// documents directory and the production filesystem seam, without building a
// KernelService or touching the FFI driver.

import 'dart:io';

import 'package:flrone/core/prepared_selection_projector.dart';
import 'package:flrone/data/configuration_store.dart'
    show IoConfigurationStoreFs;
import 'package:flrone/data/configuration_document_service.dart'
    show ProfileSelectionDocument;
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory documentsDir;
  late List<String> notes;
  late PreparedSelectionProjector projector;

  ProfileSelectionDocument document() => ProfileSelectionDocument(
    documentsDir.path,
    fs: const IoConfigurationStoreFs(),
  );

  Map<String, dynamic> prepared(Object? selected, [Object? group = 3]) =>
      <String, dynamic>{
        'documentsDir': documentsDir.path,
        'selectedProfileId': selected,
        'currentGroupId': group,
      };

  setUp(() async {
    documentsDir = await Directory.systemTemp.createTemp(
      'prepared_selection_projector',
    );
    notes = <String>[];
    projector = PreparedSelectionProjector(note: notes.add);
  });

  tearDown(() {
    if (documentsDir.existsSync()) {
      documentsDir.deleteSync(recursive: true);
    }
  });

  group('PreparedSelectionProjector.project', () {
    test('a missing or non-string documentsDir is a no-op', () async {
      for (final value in <Object?>[null, 42, '']) {
        await projector.project(<String, dynamic>{
          'documentsDir': value,
          'selectedProfileId': 7,
          'currentGroupId': 3,
        }, 1_000);
        expect(notes, isEmpty);
        expect(documentsDir.listSync(), isEmpty);
      }
    });

    test('a prepared answer without a selected profile throws', () async {
      for (final selected in <Object?>[null, 0, -1, 0.5]) {
        await expectLater(
          projector.project(prepared(selected), 1_000),
          throwsA(
            isA<StateError>().having(
              (error) => error.toString(),
              'message',
              'Bad state: config.prepare answered no selected profile',
            ),
          ),
        );
      }
      expect(documentsDir.listSync(), isEmpty);
    });

    test(
      'an unchanged selection leaves the document bytes and mtime alone',
      () async {
        await document().write(
          selectedProfileId: 7,
          currentGroupId: 3,
          now: DateTime.fromMillisecondsSinceEpoch(500),
        );
        final file = File(document().path);
        final bytesBefore = file.readAsBytesSync();
        final mtimeBefore = file.lastModifiedSync();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        await projector.project(prepared(7), 1_000);

        expect(file.readAsBytesSync(), bytesBefore);
        expect(file.lastModifiedSync(), mtimeBefore);
        expect(notes, isEmpty);
      },
    );

    test(
      'a document stamped at or after prepareStartedAt wins and is noted',
      () async {
        await document().write(
          selectedProfileId: 9,
          currentGroupId: 5,
          now: DateTime.fromMillisecondsSinceEpoch(2_000),
        );
        final file = File(document().path);
        final bytesBefore = file.readAsBytesSync();

        await projector.project(prepared(7), 1_000);

        final state = (await document().read())!;
        expect(state.selectedProfileId, 9);
        expect(state.currentGroupId, 5);
        expect(state.updatedAt, 2_000);
        expect(file.readAsBytesSync(), bytesBefore);
        expect(notes, [
          'selection projection: the document holds a newer UI selection; '
              'leaving it in place',
        ]);
      },
    );

    test(
      'FD-09: a small stamp drift ahead of the prepare still defers',
      () async {
        // 30 s ahead — inside the wall-clock drift tolerance, so this is still
        // treated as a UI selection that landed during the prepare.
        await document().write(
          selectedProfileId: 9,
          currentGroupId: 5,
          now: DateTime.fromMillisecondsSinceEpoch(31_000),
        );
        await projector.project(prepared(7), 1_000);

        final state = (await document().read())!;
        expect(state.selectedProfileId, 9);
        expect(state.currentGroupId, 5);
        expect(notes, isNotEmpty);
      },
    );

    test(
      'FD-09: an implausibly future stamp is treated as stale and projected',
      () async {
        // 90 s ahead — beyond the tolerance. A stamp this far ahead is a clock
        // jump; trusting it would skip every projection until the wall clock
        // caught up.
        await document().write(
          selectedProfileId: 9,
          currentGroupId: 5,
          now: DateTime.fromMillisecondsSinceEpoch(91_000),
        );
        await projector.project(prepared(7), 1_000);

        final state = (await document().read())!;
        expect(state.selectedProfileId, 7);
        expect(state.currentGroupId, 3);
        expect(notes, isEmpty);
      },
    );

    test('the injected clock stamps a normal projection write', () async {
      final clock = DateTime.fromMillisecondsSinceEpoch(1_500);
      projector = PreparedSelectionProjector(
        note: notes.add,
        clock: () => clock,
      );

      await projector.project(prepared(7), 1_000);

      final state = (await document().read())!;
      expect(state.selectedProfileId, 7);
      expect(state.currentGroupId, 3);
      expect(state.updatedAt, 1_500);
      expect(notes, isEmpty);
    });

    test('a selection landing between read and write is kept and noted', () async {
      await document().write(
        selectedProfileId: 9,
        currentGroupId: 5,
        now: DateTime.fromMillisecondsSinceEpoch(500),
      );
      // Hold the exclusive lock so the projector reads the old selection and
      // then waits inside writeObserved. A foreign write while it waits makes
      // the observation stale; the guard must refuse to overwrite it.
      final lockFile = File('${document().path}.lock');
      await lockFile.create(exclusive: true);
      final pending = projector.project(prepared(7), 1_000);

      await Future<void>.delayed(const Duration(milliseconds: 100));
      const foreign =
          '{"version":1,"selectedProfileId":11,"currentGroupId":5,"updatedAt":600}';
      await File(document().path).writeAsString(foreign);
      await lockFile.delete();
      await pending;

      final state = (await document().read())!;
      expect(state.selectedProfileId, 11);
      expect(state.currentGroupId, 5);
      expect(notes, [
        'selection projection: the UI selection landed mid-projection; '
            'keeping it',
      ]);
    });
  });
}
