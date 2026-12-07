// The kernel's native route document as the backup's route store (t25). These
// pin the `{version, name, route, revision}` envelope, atomic replacement, the
// revision bump a restore performs, the rollback snapshot, and the forward-only
// rule: the retired `global_route_rules.json` table is never read or migrated.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/services/route_documents.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late RouteDocuments docs;

  File routeFile() =>
      File('${root.path}${Platform.pathSeparator}route_object.json');

  File legacyFile() =>
      File('${root.path}${Platform.pathSeparator}global_route_rules.json');

  Map<String, Object?> route([String suffix = 'cn.test']) => <String, Object?>{
    'rules': <Object?>[
      <String, Object?>{
        'action': 'route',
        'outbound': 'direct',
        'domain_suffix': <String>[suffix],
      },
    ],
    'final': 'proxy',
    'default_domain_resolver': <String, Object?>{'server': 'dns-direct'},
  };

  void writeRoute(Map<String, Object?> value, {int revision = 0}) {
    routeFile().writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': routeObjectDocumentTable,
        'route': value,
        'revision': revision,
      }),
    );
  }

  setUp(() {
    root = Directory.systemTemp.createTempSync('route-docs-test-');
    docs = RouteDocuments(root);
  });

  tearDown(() {
    try {
      root.deleteSync(recursive: true);
    } on Object {
      // best-effort cleanup
    }
  });

  test('an absent document is not established and reads empty', () {
    expect(docs.established, isFalse);
    expect(docs.readAll(), isNull);
    expect(docs.readTable(routeObjectDocumentTable), isEmpty);
    expect(docs.readRevision(routeObjectDocumentTable), 0);
  });

  test('writeTable/readTable round-trip the native envelope', () {
    final value = route();
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(value), 'revision': 0},
    ]);
    expect(docs.established, isTrue);
    final raw = jsonDecode(routeFile().readAsStringSync()) as Map;
    expect(raw['version'], 1);
    expect(raw['name'], routeObjectDocumentTable);
    expect(
      raw['revision'],
      1,
      reason: 'a whole-document write bumps the revision from 0',
    );
    expect((raw['route'] as Map)['final'], 'proxy');

    final rows = docs.readTable(routeObjectDocumentTable);
    expect(rows, hasLength(1));
    expect(rows.single['id'], 1);
    expect(rows.single['revision'], 1);
    expect(jsonDecode(rows.single['json'] as String), value);
    expect(docs.readAll()![routeObjectDocumentTable], rows);
  });

  test('restore replaces the whole document', () {
    writeRoute(route('old.test'));
    docs.restore(
      routeObject: <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': jsonEncode(route('new.test'))},
      ],
    );
    final restored = jsonDecode(
      docs.readTable(routeObjectDocumentTable).single['json'] as String,
    ) as Map;
    expect(restored['rules'], hasLength(1));
    expect(
      ((restored['rules'] as List).single as Map)['domain_suffix'],
      <String>['new.test'],
    );
  });

  test('restore bumps the revision so a stale editor save is refused', () {
    writeRoute(route(), revision: 4);
    expect(docs.readRevision(routeObjectDocumentTable), 4);
    docs.restore(
      routeObject: <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': jsonEncode(route())},
      ],
    );
    expect(docs.readRevision(routeObjectDocumentTable), 5);
    expect((jsonDecode(routeFile().readAsStringSync()) as Map)['revision'], 5);
  });

  test('a null/empty route restore is a no-op', () {
    writeRoute(route('kept.test'), revision: 3);
    final before = routeFile().readAsStringSync();
    docs.restore();
    docs.restore(routeObject: const <Map<String, Object?>>[]);
    expect(routeFile().readAsStringSync(), before);
  });

  test('the retired global_route_rules document is ignored, not migrated', () {
    legacyFile().writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 2,
        'name': 'global_route_rules',
        'rows': <Object?>[
          <String, Object?>{'rule_id': 1, 'name': 'legacy'},
        ],
        'revision': 9,
      }),
    );
    expect(docs.established, isFalse);
    expect(docs.readTable(routeObjectDocumentTable), isEmpty);
    expect(docs.readRevision(routeObjectDocumentTable), 0);

    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route())},
    ]);
    expect(docs.readRevision(routeObjectDocumentTable), 1);
    // The retired file is left exactly as it was: no migration writes it.
    expect(legacyFile().existsSync(), isTrue);
    expect((jsonDecode(legacyFile().readAsStringSync()) as Map)['revision'], 9);
  });

  test('a corrupt document reads empty and the next write repairs it', () {
    routeFile().writeAsStringSync('{');
    expect(docs.readTable(routeObjectDocumentTable), isEmpty);
    expect(docs.readRevision(routeObjectDocumentTable), 0);
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route())},
    ]);
    expect(docs.readRevision(routeObjectDocumentTable), 1);
  });

  test('the publish re-reads the revision and re-stages on a moved base', () {
    writeRoute(route(), revision: 1);
    var moved = false;
    routeDocumentBeforePublish = (table) {
      if (!moved) {
        moved = true;
        // The kernel saved while the restore payload was staged.
        writeRoute(route('kernel.test'), revision: 2);
      }
    };
    addTearDown(() => routeDocumentBeforePublish = null);

    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route('restore.test'))},
    ]);
    expect(docs.readRevision(routeObjectDocumentTable), 3);
    final text =
        docs.readTable(routeObjectDocumentTable).single['json'] as String;
    expect(text, contains('restore.test'));
  });

  test('an explicit revision is published verbatim (rollback)', () {
    writeRoute(route('old.test'), revision: 0);
    final snapshot = docs.snapshot();
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route('new.test'))},
    ]);
    expect((jsonDecode(routeFile().readAsStringSync()) as Map)['revision'], 1);

    final note = docs.restoreSnapshot(snapshot);
    expect(note, contains('restored'));
    expect(
      (jsonDecode(routeFile().readAsStringSync()) as Map)['revision'],
      0,
      reason: 'a rollback puts the previous bytes back verbatim',
    );
  });

  test(
    'rolling back a document that did not exist removes the created one',
    () {
      final snapshot = docs.snapshot();
      docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': jsonEncode(route())},
      ]);
      expect(routeFile().existsSync(), isTrue);
      expect(docs.restoreSnapshot(snapshot), contains('removed'));
      expect(routeFile().existsSync(), isFalse);
    },
  );

  test('writeTable refuses a non-object payload and an unknown table', () {
    expect(
      () => docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': '[1,2]'},
      ]),
      throwsFormatException,
    );
    expect(
      () => docs.writeTable('profiles', const <Map<String, Object?>>[]),
      throwsArgumentError,
    );
    expect(docs.readTable('profiles'), isEmpty);
  });
}
