import 'package:flrone/components/config_restart_notice.dart';
import 'package:flrone/data/config_apply.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

const _hint =
    'The running service still uses the old configuration. Restart or reselect '
    'the service to apply changes.';

Widget _frame({required bool running}) => ProviderScope(
  overrides: [runningProvider.overrideWithValue(running)],
  child: TestApp(
    locale: const Locale('en'),
    homeBuilder: (child) => Align(
      alignment: Alignment.topCenter,
      child: SizedBox(width: 360, child: child),
    ),
    child: const ConfigRestartNotice(),
  ),
);

void main() {
  group('configChangeNeedsRestart', () {
    test('a running service must be restarted to apply a saved change', () {
      expect(configChangeNeedsRestart(true), isTrue);
    });

    test('a stopped service reads the change on its next start', () {
      expect(configChangeNeedsRestart(false), isFalse);
    });
  });

  testWidgets('the running hint appears only while the service runs', (
    tester,
  ) async {
    await tester.pumpWidget(_frame(running: true));
    await tester.pumpAndSettle();
    expect(find.text(_hint), findsOneWidget);

    // Stopping the service removes the notice: there is no stale document.
    await tester.pumpWidget(_frame(running: false));
    await tester.pumpAndSettle();
    expect(find.text(_hint), findsNothing);
  });
}
