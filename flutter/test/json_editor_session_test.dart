import 'package:flrone/pages/json_editor_session.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a fresh session has no baseline and is not dirty', () {
    final session = JsonEditorSession();
    addTearDown(session.dispose);
    expect(session.original, isNull);
    expect(session.revision, isNull);
    expect(session.error, isNull);
    expect(session.text.text, isEmpty);
    expect(session.dirty, isFalse);
    // The controllers are the session's own, shared by both editor pages.
    expect(session.undo, isNotNull);
  });

  test('adopt baselines a load; edits flip dirty until markSaved', () {
    final session = JsonEditorSession();
    addTearDown(session.dispose);

    session.adopt('{"a":1}', revision: 'r1');
    expect(session.text.text, '{"a":1}');
    expect(session.original, '{"a":1}');
    expect(session.revision, 'r1');
    expect(session.dirty, isFalse);

    session.text.text = '{"a":2}';
    expect(session.dirty, isTrue);

    // Saving rebaselines against what came back, without touching the revision
    // when the host did not hand one over.
    session.markSaved(session.text.text);
    expect(session.dirty, isFalse);
    expect(session.original, '{"a":2}');
    expect(session.revision, 'r1');

    session.markSaved('{"a":3}', revision: 'r2');
    expect(session.dirty, isFalse);
    expect(session.revision, 'r2');
  });

  test('adopt without a revision keeps the one from the previous write', () {
    final session = JsonEditorSession();
    addTearDown(session.dispose);

    session.adopt('{}', revision: 'r1');
    session.text.text = '[1]';
    // A reload brings fresh content but no new revision token.
    session.adopt('[1]');
    expect(session.dirty, isFalse);
    expect(session.revision, 'r1');
    expect(session.error, isNull);
  });

  test('a null baseline keeps dirty false even after edits', () {
    // The node page edits only after its load lands; before that the save
    // button and the leave guard must treat any state as clean.
    final session = JsonEditorSession();
    addTearDown(session.dispose);
    session.text.text = '{}';
    expect(session.dirty, isFalse);
    session.error = 'refused';
    expect(session.error, 'refused');
    expect(session.dirty, isFalse);
  });
}
