// The stats strip builds straight off the profile map the host pushed. A
// partial profile (no numeric `id`) used to throw on the cast while the strip
// was building; it must show its empty state instead.
import 'dart:async';

import 'package:flrone/components/configuration_stats.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
import 'support/test_app.dart';

const _channel = MethodChannel('test.configuration-stats');

void main() {
  testWidgets('a profile without a numeric id shows the empty stats', (
    tester,
  ) async {
    reportFlutterErrors();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async => null);
    final events = StreamController<dynamic>.broadcast();
    final box = BoxController(channel: _channel, events: events.stream);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      box.dispose();
      await events.close();
      messenger.setMockMethodCallHandler(_channel, null);
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [boxControllerProvider.overrideWithValue(box)],
        child: BoxScope(
          controller: box,
          child: TestApp(
            locale: const Locale('en'),
            child: Align(
              alignment: Alignment.topCenter,
              child: ConfigurationStats(profile: {'name': 'Partial profile'}),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // No id: no stats are fetched, so nothing throws while the strip builds.
    expect(tester.takeException(), isNull);
    expect(find.text('—'), findsNWidgets(3));
  });
}
