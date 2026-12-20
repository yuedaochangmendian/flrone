// Accessibility contracts for transient feedback. A screen reader cannot see
// an inline form error appear, so the page's own error banner must be a live
// region; this test reads the real semantics tree rather than the widget
// types.
//
// The banner host's own messages are Prism's, as upstream ships them: not a
// live region. (flrone's vendored copy once made them one, and merged a toggle
// row with its switch; both were local patches on Prism and went with the
// sync to prism_ui 821e7a1e.)

import 'package:flrone/widgets.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

bool _hasLiveRegion(SemanticsNode node, String text) {
  final data = node.getSemanticsData();
  if (data.flagsCollection.isLiveRegion && data.label.contains(text)) {
    return true;
  }
  var found = false;
  node.visitChildren((child) {
    if (!found) found = _hasLiveRegion(child, text);
    return !found;
  });
  return found;
}

void main() {
  testWidgets('a shared page error is announced as a live region', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      const HostApp(
        home: BoxPage(
          title: 'Profile',
          error: 'The profile could not be saved',
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('The profile could not be saved'), findsOneWidget);
    final root = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    expect(
      _hasLiveRegion(root, 'The profile could not be saved'),
      isTrue,
      reason:
          'BoxPage.error must be a live region so a save failure is announced '
          'while the reader is somewhere else in the body',
    );
    semantics.dispose();
  });
}
