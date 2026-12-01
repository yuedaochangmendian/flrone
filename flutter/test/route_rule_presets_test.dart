import 'package:flrone/pages/route_rule_presets.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the Yixuan preset expands to the converted route rules', () {
    final rules = RouteRulePreset.yixuanSplit.rules();
    expect(rules, hasLength(10));
    expect(rules.first['action'], 'hijack-dns');
    expect(rules.first['protocol'], 'dns');
    expect(rules[5]['action'], 'resolve');
    expect(rules.any((rule) => rule.containsKey('clash_mode')), isFalse);

    final privateIp = rules.firstWhere((rule) => rule['ip_is_private'] == true);
    expect(privateIp['outbound_id'], -2);

    final lan = rules.firstWhere((rule) {
      final tag = (rule['rule_set'] as List?)?.single;
      return tag == 'geosite-private';
    });
    expect(lan['outbound_id'], -2);

    final quic = rules.firstWhere(
      (rule) => rule['network'] == 'udp' && rule['action'] == 'reject',
    );
    expect(quic['port'], ['443']);
    expect(quic['rule_set'], ['geosite-youtube']);

    final tags = <String>{
      for (final rule in rules)
        ...((rule['rule_set'] as List?)?.cast<String>() ?? const <String>[]),
    };
    expect(
      tags,
      containsAll([
        'geosite-private',
        'geosite-category-ai-!cn',
        'geosite-telegram',
        'geoip-telegram',
        'geosite-category-ads-all',
        'geosite-cn',
        'geoip-cn',
      ]),
    );
    expect(
      tags.every(
        (tag) => tag.startsWith('geosite-') || tag.startsWith('geoip-'),
      ),
      isTrue,
    );
  });

  testWidgets('the preset dialog shows the rules and returns them', (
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
              result = await showAppDialog<List<Json>>(
                context,
                child: const RouteRulePresetDialog(),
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
    expect(find.text('Yixuan split'), findsOneWidget);

    await tester.tap(find.text('Yixuan split'));
    await tester.pumpAndSettle();
    // The full rule list is visible before the preset is added.
    expect(find.textContaining('rule_set=geosite-private'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('resolve'),
      80,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('resolve'), findsOneWidget);

    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result, hasLength(10));
    expect(result!.first['action'], 'hijack-dns');
    expect(
      result!.any(
        (rule) =>
            (rule['rule_set'] as List?)?.contains('geosite-private') == true,
      ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
