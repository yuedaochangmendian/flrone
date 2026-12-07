// Accessibility contracts for transient feedback. A screen reader cannot see a
// banner drop in or an inline form error appear, so both must be live regions;
// these tests read the real semantics tree rather than the widget types.

import 'dart:ui' show Tristate;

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
  testWidgets('a banner is announced as a live region', (tester) async {
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      HostApp(
        home: Builder(
          builder: (context) => Scaffold(
            title: 'Test',
            body: Center(
              child: TextButton(
                onPressed: () => showAppBanner(context, 'Backup saved'),
                child: const Text('show'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();

    expect(find.text('Backup saved'), findsOneWidget);
    final root = tester
        .binding
        .renderViews
        .first
        .owner!
        .semanticsOwner!
        .rootSemanticsNode!;
    expect(
      _hasLiveRegion(root, 'Backup saved'),
      isTrue,
      reason:
          'a banner must be a live region so it is announced when it appears',
    );
    semantics.dispose();
  });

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

  testWidgets('a toggle row names the switch it owns', (tester) async {
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      TestApp(
        child: ListView(
          children: [
            ListItem.toggle(
              title: const Text('Enable authentication'),
              value: false,
              onChanged: (_) {},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // A switch is a semantics node of its own: left beside the row's title a
    // reader lands on "switch, off" and has lost the setting it belongs to.
    final toggle = tester.getSemantics(find.byType(Switch));
    expect(
      toggle.getSemanticsData().label,
      contains('Enable authentication'),
      reason: 'the switch must announce the setting it toggles',
    );
    expect(
      toggle.getSemanticsData().flagsCollection.isToggled,
      Tristate.isFalse,
      reason: 'merging must keep the switch state, not swallow it',
    );
    semantics.dispose();
  });
}
