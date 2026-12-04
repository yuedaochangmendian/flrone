import 'package:flrone/pages/connectivity/connectivity_panel.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/services/connectivity_checker.dart';
import 'package:flrone/services/connectivity_store.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

/// Immediate checker: returns a per-id latency the test can change between
/// probes, and records how many times each id was probed.
class _MapChecker extends ConnectivityChecker {
  final Map<String, int> latency = {};
  final Map<String, int> calls = {};

  @override
  Future<MediaUnlockResult> check(String id) async {
    calls.update(id, (count) => count + 1, ifAbsent: () => 1);
    return MediaUnlockResult(
      MediaUnlockStatus.unlocked,
      region: 'US',
      latencyMs: latency[id] ?? 10,
    );
  }
}

Widget _frame(ConnectivityStore store) => ProviderScope(
  overrides: [
    connectivityStoreProvider.overrideWithValue(store),
    preferencesProvider.overrideWithValue(const <String, dynamic>{}),
  ],
  child: TestApp(
    locale: const Locale('en'),
    homeBuilder: (child) => MediaQuery(
      data: const MediaQueryData(size: Size(360, 800)),
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
    child: const ConnectivityPanel(),
  ),
);

void main() {
  testWidgets('a result landing repaints only its own cell', (tester) async {
    tester.view.physicalSize = const Size(360, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final checker = _MapChecker();
    final store = ConnectivityStore(checker: checker, autoProbe: false);
    addTearDown(store.dispose);

    // Pre-fill the three default pinned rows so every cell has a result.
    await store.runAll(ids: ['openai', 'cloudflare', 'ehentai']);

    await tester.pumpWidget(_frame(store));
    await tester.pumpAndSettle();

    expect(find.text('OpenAI'), findsOneWidget);
    expect(find.text('Cloudflare'), findsOneWidget);
    // All three completed rows show their latency.
    expect(find.text('10 ms'), findsNWidgets(3));

    // Baseline per-cell build counts after the initial settle.
    int count(String id) => ConnectivityPanel.debugCellBuilds[id] ?? 0;
    final openaiBefore = count('openai');
    final cloudflareBefore = count('cloudflare');
    final ehentaiBefore = count('ehentai');

    // One new result for openai only.
    checker.latency['openai'] = 999;
    await store.runOne('openai');
    await tester.pumpAndSettle();

    expect(find.text('999 ms'), findsOneWidget);
    expect(find.text('10 ms'), findsNWidgets(2));

    // Only openai's cell builder ran again; the others were untouched by the
    // store's whole-store notification.
    expect(count('openai'), greaterThan(openaiBefore));
    expect(count('cloudflare'), cloudflareBefore);
    expect(count('ehentai'), ehentaiBefore);
    expect(tester.takeException(), isNull);
  });
}
