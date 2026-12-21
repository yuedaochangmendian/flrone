// The kernel's native route document as the backup's route store (t25). These
// pin the version-2 library envelope `{version, name, profiles, revision}`,
// lossless whole-library round-trips, atomic replacement, the revision bump a
// restore performs, the rollback snapshot, and the forward-only rule: the
// retired `global_route_rules.json` table is never read or migrated.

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

  File settingsFile() =>
      File('${root.path}${Platform.pathSeparator}settings.json');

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

  Map<String, Object?> profile(
    int id,
    String name,
    Map<String, Object?> route,
  ) => <String, Object?>{'id': id, 'name': name, 'route': route};

  Map<String, Object?> library(
    List<Object?> profiles, {
    String name = routeObjectDocumentTable,
    int revision = 0,
  }) => <String, Object?>{
    'version': 2,
    'name': name,
    'profiles': profiles,
    'revision': revision,
  };

  String carrier(
    List<Object?> profiles, {
    String name = routeObjectDocumentTable,
  }) => jsonEncode(library(profiles, name: name));

  /// Writes the v2 document the kernel keeps on disk.
  void writeLibrary(
    List<Object?> profiles, {
    String name = routeObjectDocumentTable,
    int revision = 0,
  }) {
    routeFile().writeAsStringSync(
      jsonEncode(library(profiles, name: name, revision: revision)),
    );
  }

  /// Writes a not-yet-migrated v1 document (one bare `route`).
  void writeV1(Map<String, Object?> value, {int revision = 0}) {
    routeFile().writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': routeObjectDocumentTable,
        'route': value,
        'revision': revision,
      }),
    );
  }

  void writeSettings(int current) {
    settingsFile().writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'settings',
        'written': true,
        'rows': <Object?>[
          <String, Object?>{'key': 'current_route_id', 'value': '$current'},
        ],
      }),
    );
  }

  Map<String, Object?> rowCarrier(String path) => jsonDecode(
    RouteDocuments(Directory(path))
            .readTable(routeObjectDocumentTable)
            .single['json']
        as String,
  ) as Map<String, Object?>;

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

  test('writeTable/readTable round-trip a v2 library losslessly', () {
    final profiles = <Object?>[
      profile(1, 'Default', route('cn.test')),
      profile(2, 'Second', route('other.test')),
    ];
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': carrier(profiles), 'revision': 0},
    ]);
    expect(docs.established, isTrue);
    final raw = jsonDecode(routeFile().readAsStringSync()) as Map;
    expect(raw['version'], 2);
    expect(raw['name'], routeObjectDocumentTable);
    expect(raw.containsKey('route'), isFalse);
    expect(raw['profiles'], profiles);
    expect(
      raw['revision'],
      1,
      reason: 'a whole-document write bumps the revision from 0',
    );

    final rows = docs.readTable(routeObjectDocumentTable);
    expect(rows, hasLength(1));
    expect(rows.single['id'], 1);
    expect(rows.single['revision'], 1);
    final exported = jsonDecode(rows.single['json'] as String) as Map;
    expect(exported['version'], 2);
    expect(exported['profiles'], profiles);
    expect(exported['revision'], 1);
    expect(exported['current_route_id'], 0);
    expect(docs.readAll()![routeObjectDocumentTable], rows);
  });

  test('the carrier includes current_route_id from settings.json', () {
    writeLibrary(<Object?>[profile(1, 'Default', route())]);
    writeSettings(2);
    final exported = rowCarrier(root.path);
    expect(exported['current_route_id'], 2);
    // Dart never writes the Kotlin-owned settings document.
    expect(settingsFile().readAsStringSync(), contains('"current_route_id"'));
  });

  test(
    'a legacy v1 file is exported as one v2 profile without being rewritten',
    () {
      writeV1(route('legacy.test'), revision: 4);
      final before = routeFile().readAsStringSync();
      final exported = rowCarrier(root.path);
      expect(exported['version'], 2);
      expect(exported['revision'], 4);
      expect(exported.containsKey('route'), isFalse);
      final profiles = exported['profiles'] as List;
      expect(profiles, hasLength(1));
      expect((profiles.single as Map)['id'], 1);
      expect((profiles.single as Map)['name'], 'Default');
      expect((profiles.single as Map)['route'], route('legacy.test'));
      // Reading is non-destructive: the kernel owns the migration.
      expect(routeFile().readAsStringSync(), before);
    },
  );

  test('restore replaces the whole library, not just the active profile', () {
    writeLibrary(<Object?>[
      profile(1, 'Old', route('old.test')),
      profile(2, 'Kept?', route('gone.test')),
    ]);
    final incoming = <Object?>[
      profile(3, 'Alpha', route('alpha.test')),
      profile(4, 'Beta', route('beta.test')),
    ];
    docs.restore(
      routeObject: <Map<String, Object?>>[
        <String, Object?>{'id': 1, 'json': carrier(incoming)},
      ],
    );
    final raw = jsonDecode(routeFile().readAsStringSync()) as Map;
    expect(raw['version'], 2);
    expect(raw.containsKey('route'), isFalse);
    expect(raw['profiles'], incoming);
    final exported = rowCarrier(root.path);
    expect(exported['profiles'], incoming);
  });

  test('restore accepts a v1 envelope and a bare route object', () {
    for (final payload in <Object?>[
      <String, Object?>{
        'version': 1,
        'name': routeObjectDocumentTable,
        'route': route('v1.test'),
      },
      route('bare.test'),
    ]) {
      docs.restore(
        routeObject: <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'json': jsonEncode(payload)},
        ],
      );
      final raw = jsonDecode(routeFile().readAsStringSync()) as Map;
      expect(raw['version'], 2);
      expect(raw.containsKey('route'), isFalse);
      final profiles = raw['profiles'] as List;
      expect(profiles, hasLength(1));
      expect((profiles.single as Map)['id'], 1);
      expect((profiles.single as Map)['name'], 'Default');
    }
  });

  test('restore bumps the revision so a stale editor save is refused', () {
    writeLibrary(<Object?>[profile(1, 'Default', route())], revision: 4);
    expect(docs.readRevision(routeObjectDocumentTable), 4);
    docs.restore(
      routeObject: <Map<String, Object?>>[
        <String, Object?>{
          'id': 1,
          'json': carrier(<Object?>[profile(1, 'Default', route())]),
        },
      ],
    );
    expect(docs.readRevision(routeObjectDocumentTable), 5);
    expect((jsonDecode(routeFile().readAsStringSync()) as Map)['revision'], 5);
  });

  test('a null/empty route restore is a no-op', () {
    writeLibrary(<Object?>[
      profile(1, 'Default', route('kept.test')),
    ], revision: 3);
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
    writeLibrary(<Object?>[profile(1, 'Default', route())], revision: 1);
    var moved = false;
    routeDocumentBeforePublish = (table) {
      if (!moved) {
        moved = true;
        // The kernel saved while the restore payload was staged.
        writeLibrary(<Object?>[
          profile(1, 'Default', route('kernel.test')),
        ], revision: 2);
      }
    };
    addTearDown(() => routeDocumentBeforePublish = null);

    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{
        'id': 1,
        'json': carrier(<Object?>[
          profile(1, 'Default', route('restore.test')),
        ]),
      },
    ]);
    expect(docs.readRevision(routeObjectDocumentTable), 3);
    expect(rowCarrier(root.path)['profiles'], <Object?>[
      profile(1, 'Default', route('restore.test')),
    ]);
  });

  test('an explicit revision is published verbatim (rollback)', () {
    writeLibrary(<Object?>[profile(1, 'Default', route('old.test'))]);
    final snapshot = docs.snapshot();
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route('new.test'))},
    ]);
    expect((jsonDecode(routeFile().readAsStringSync()) as Map)['revision'], 1);

    final note = docs.restoreSnapshot(snapshot);
    expect(note, contains('restored'));
    expect(
      routeFile().readAsStringSync(),
      snapshot.contents[routeObjectDocumentTable],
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

  test(
    'writeTable refuses bad payloads, empty profiles and unknown tables',
    () {
      expect(
        () => docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
          <String, Object?>{'id': 1, 'json': '[1,2]'},
        ]),
        throwsFormatException,
      );
      expect(
        () => docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
          <String, Object?>{
            'id': 1,
            'json': jsonEncode(<String, Object?>{
              'version': 2,
              'name': routeObjectDocumentTable,
              'profiles': <Object?>[],
              'revision': 0,
            }),
          },
        ]),
        throwsFormatException,
      );
      expect(
        () => docs.writeTable('profiles', const <Map<String, Object?>>[]),
        throwsArgumentError,
      );
      expect(docs.readTable('profiles'), isEmpty);
    },
  );

  test('the writer never emits version 1 or a top-level route', () {
    docs.writeTable(routeObjectDocumentTable, <Map<String, Object?>>[
      <String, Object?>{'id': 1, 'json': jsonEncode(route())},
    ]);
    final text = routeFile().readAsStringSync();
    final raw = jsonDecode(text) as Map;
    expect(raw['version'], 2);
    expect(raw.containsKey('route'), isFalse);
    expect(text, isNot(contains('"version":1')));
  });
}
