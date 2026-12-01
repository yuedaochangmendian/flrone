import 'package:flrone/pages/route_rule_presets.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('presets expand to route rules with bett-rules tags', () {
    expect(RouteRulePreset.blockQuic.rules(), hasLength(1));
    final quic = RouteRulePreset.blockQuic.rules().single;
    expect(quic['action'], 'reject');
    expect(quic['network'], 'udp');
    expect(quic['port'], ['443']);
    expect(quic['reject_method'], 'drop');

    final lan = RouteRulePreset.lanDirect.rules();
    expect(lan, hasLength(2));
    expect(lan.first['rule_set'], ['geosite-private']);
    expect(lan.last['ip_is_private'], isTrue);
    expect(lan.last['outbound_id'], -2);

    final tags = <String>{
      for (final preset in RouteRulePreset.values)
        for (final rule in preset.rules())
          ...((rule['rule_set'] as List?)?.cast<String>() ?? const <String>[]),
    };
    expect(tags, containsAll(['geosite-private', 'geosite-apple']));
    expect(
      tags.every(
        (tag) => tag.startsWith('geosite-') || tag.startsWith('geoip-'),
      ),
      isTrue,
    );
  });

  testWidgets('the preset sheet returns the ticked presets in enum order', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);

    List<Json>? result;
    await tester.pumpWidget(
      TestApp(
        child: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              result = await openForm<List<Json>>(
                context,
                const RouteRulePresetSheet(),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Preset rules'), findsOneWidget);
    expect(find.text('Block QUIC'), findsOneWidget);
    expect(find.text('BitTorrent direct'), findsOneWidget);

    // Tick the later preset first: the sheet still returns enum order.
    await tester.tap(find.text('LAN direct'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block QUIC'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result, hasLength(3));
    expect(result!.first['action'], 'reject');
    expect(result![1]['rule_set'], ['geosite-private']);
    expect(result![2]['ip_is_private'], isTrue);
    expect(tester.takeException(), isNull);
  });
}
