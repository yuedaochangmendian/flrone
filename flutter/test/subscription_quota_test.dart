import 'dart:async';
// The host already puts a subscription's quota and expiry on the profile wire
// (`FlroneCatalog.trafficOf`/`expiryOf` format them); these tests pin what the
// card and the details page do with them — including the segments that must
// not be printed at all.

import 'dart:io';

import 'package:flrone/components/configuration_card.dart';
import 'package:flrone/components/form.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/app.dart';
import 'package:flrone/pages/configuration_details_page.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

const _full = <String, dynamic>{
  'id': 1, 'name': 'Remote A', 'remote': true,
  'url': 'https://example.org/config.json', 'autoUpdate': true,
  'traffic': '12.3 GB / 100 GB', 'expiry': 'Until Jan 1, 2030',
  // FlClash-style raw card fields: used / total bytes and epoch seconds.
  'trafficUsed': 13207024435,
  'trafficTotal': 107374182400,
  'expiryAt': 1893456000,
};

Future<void> _pumpCard(
  WidgetTester tester,
  Json profile, {
  double width = 300,
  double textScale = 1,
  Locale locale = const Locale('en'),
}) async {
  if (textScale != 1) {
    tester.binding.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(
      tester.binding.platformDispatcher.clearTextScaleFactorTestValue,
    );
  }
  await tester.pumpWidget(
    TestApp(
      child: Builder(
        builder: (context) => Localizations.override(
          context: context,
          locale: locale,
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: width,
              child: ConfigurationCard(
                profile: profile,
                selected: false,
                updating: false,
                onPressed: null,
                menuItems: const [],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _mountApp(
  WidgetTester tester,
  List<Json> profiles, {
  int selected = 1,
  Future<dynamic> Function(MethodCall)? handler,
}) async {
  tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
  addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const channel = MethodChannel('test.profile-quota');
  final events = StreamController<dynamic>.broadcast();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'ready') {
      return {
        'version': 'test',
        'coreVersion': 'test',
        'profiles': profiles,
        'preferences': const {'locale': 'en'},
        'dashboard': {'status': 'Stopped', 'selectedProfileId': selected},
      };
    }
    return handler?.call(call);
  });
  // The dashboard's profile card reads its counts from the Dart document now.
  final store = ConfigurationStore(
    path: '/doc/profiles.json',
    fs: MemoryConfigurationStoreFs(),
  );
  await store.replaceAll(
    ProfilesDocument(
      groups: const [
        ConfigurationRow(id: 1),
        ConfigurationRow(id: 2, displayOrder: 1),
      ],
      profiles: [
        NodeRow(id: 10, type: 'vmess', gid: 1),
        NodeRow(id: 11, type: 'vmess', gid: 1, userOrder: 1),
      ],
    ),
  );
  final box = BoxController(
    channel: channel,
    events: events.stream,
    configurationStoreSource: ConfigurationStoreSource(
      resolvePath: () async => {'path': '/app/databases/sager_net.db'},
      store: store,
    ),
  );
  await tester.pumpWidget(BoxApp(controller: box));
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    await events.close();
    messenger.setMockMethodCallHandler(channel, null);
  });
}

void main() {
  // Ahem's one-em-per-glyph metrics make every measured string wider than the
  // real Android font, which would make the measured ChipTitle rule hide the
  // chip in tests that run on the app's own fonts.
  setUpAll(() async {
    final root = Platform.environment['FLUTTER_ROOT'];
    if (root == null) return;
    final font = File(
      '$root/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    );
    if (!font.existsSync()) return;
    await (FontLoader('Roboto')..addFont(
          Future.value(ByteData.sublistView(await font.readAsBytes())),
        ))
        .load();
  });

  test('the raw wire fields become the facts the details page needs', () {
    final full = SubscriptionQuota.of(_full);
    expect(full.traffic, '87.7 GB');
    expect(full.expires, '2030-01-01');
    expect(full.expired, isFalse);
    expect(full.permanent, isFalse);
    expect(full.isEmpty, isFalse);

    expect(SubscriptionQuota.of(const {}).isEmpty, isTrue);
    expect(
      SubscriptionQuota.of(const {'traffic': '', 'expiry': '  '}).isEmpty,
      isTrue,
    );

    // No quota reported: a provider that reports usage is unlimited; zero
    // usage has nothing to say.
    expect(
      SubscriptionQuota.of(const {'trafficUsed': 13207024435}).traffic,
      'Unlimited',
    );
    expect(SubscriptionQuota.of(const {'trafficUsed': 0}).traffic, isNull);
    expect(
      SubscriptionQuota.of(const {'trafficUsed': 0, 'trafficTotal': 0}).traffic,
      isNull,
    );
    // A quota the provider gave keeps its full remainder visible at zero usage.
    expect(
      SubscriptionQuota.of(const {
        'trafficUsed': 0,
        'trafficTotal': 107374182400,
      }).traffic,
      '100 GB',
    );
    // Used over total clamps at zero rather than showing a negative figure.
    expect(
      SubscriptionQuota.of(const {'trafficUsed': 200, 'trafficTotal': 100})
          .traffic,
      '0 B',
    );

    final expired = SubscriptionQuota.of(const {'expiryAt': 1704412800});
    expect(expired.expires, '2024-01-05');
    expect(expired.expired, isTrue);

    // A remote subscription without a date is permanent; a local profile is not.
    expect(
      SubscriptionQuota.of(const {'remote': true, 'trafficUsed': 100})
          .permanent,
      isTrue,
    );
    expect(
      SubscriptionQuota.of(const {'remote': false, 'trafficUsed': 100})
          .permanent,
      isFalse,
    );

    // The legacy preformatted strings still parse for a host from before the
    // raw fields existed.
    expect(
      SubscriptionQuota.of(const {'traffic': '12.3 GB'}).traffic,
      'Unlimited',
    );
    expect(
      SubscriptionQuota.of(const {'traffic': '0 B / 100 GB'}).traffic,
      '100.0 GB',
    );
    expect(
      SubscriptionQuota.of(const {'expiry': 'Expired Jan 5, 2024'}).expired,
      isTrue,
    );
    expect(
      SubscriptionQuota.of(const {'expiry': 'Expired Jan 5, 2024'}).expires,
      'Jan 5, 2024',
    );
    expect(
      SubscriptionQuota.of(const {'remote': true, 'traffic': '12.3 GB'})
          .permanent,
      isTrue,
    );
    expect(
      SubscriptionQuota.of(const {'remote': false, 'traffic': '12.3 GB'})
          .permanent,
      isFalse,
    );
    // The host formats with the device locale; a comma decimal still parses.
    expect(
      SubscriptionQuota.of(const {'traffic': '12,3 GB / 100 GB'}).traffic,
      '87.7 GB',
    );
  });

  testWidgets('the card shows used / total and the expiry chip', (
    tester,
  ) async {
    await _pumpCard(tester, _full);
    expect(find.text('12.3GB / 100GB'), findsOneWidget);
    expect(find.text('2030-01-01'), findsOneWidget);
    expect(find.byType(ExpireChip), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a subscription without an expiry has no chip', (tester) async {
    await _pumpCard(tester, {..._full, 'expiryAt': 0});
    expect(find.byType(ExpireChip), findsNothing);
    expect(find.text('12.3GB / 100GB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a local profile falls back to Remote / Local', (tester) async {
    await _pumpCard(tester, const {
      'id': 2,
      'name': 'Local B',
      'remote': false,
    });
    expect(find.text('Local'), findsOneWidget);
    expect(find.byType(ExpireChip), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero usage and unlimited quotas keep the FlClash fallback', (
    tester,
  ) async {
    await _pumpCard(tester, {..._full, 'trafficUsed': 0, 'trafficTotal': 0});
    expect(find.text('Remote'), findsOneWidget);

    await _pumpCard(tester, {
      ..._full,
      'trafficUsed': 0,
      'trafficTotal': 107374182400,
    });
    expect(find.text('0B / 100GB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the card fits a narrow width at 1.4 text scale', (tester) async {
    await _pumpCard(tester, _full, width: 240, textScale: 1.4);
    final text = tester.widget<Text>(find.text('12.3GB / 100GB'));
    expect(text.maxLines, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the expiry chip measures the title instead of using a fixed cutoff',
    (tester) async {
      // A short title leaves room for the chip even in a narrow card.
      await _pumpCard(tester, {..._full, 'name': 'A'}, width: 240);
      expect(find.byType(ExpireChip), findsOneWidget);

      // A title that would be squeezed below half the row gives way first.
      await _pumpCard(tester, {
        ..._full,
        'name': 'A very long subscription name that needs the whole row',
      }, width: 240);
      expect(find.byType(ExpireChip), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the card subtitle and expiry chip are localized', (
    tester,
  ) async {
    await _pumpCard(tester, _full, locale: const Locale('zh'));
    expect(find.text('12.3GB / 100GB'), findsOneWidget);
    expect(find.text('2030-01-01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the details page labels the quota and the expiry', (
    tester,
  ) async {
    await _mountApp(tester, [_full]);
    unawaited(
      openForm(
        tester.element(find.byType(HomePage)),
        const ConfigurationDetailsPage(profile: _full),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remaining'), findsOneWidget);
    expect(find.text('87.7 GB'), findsOneWidget);
    expect(find.text('Expires'), findsOneWidget);
    expect(find.text('2030-01-01'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the details page leaves both rows out without the wire fields', (
    tester,
  ) async {
    const local = <String, dynamic>{
      'id': 2,
      'name': 'Local B',
      'remote': false,
    };
    await _mountApp(tester, [local], selected: 2);
    unawaited(
      openForm(
        tester.element(find.byType(HomePage)),
        const ConfigurationDetailsPage(profile: local),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Remaining'), findsNothing);
    expect(find.text('Expires'), findsNothing);
    expect(find.text('Last updated'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a change made while a save is in flight is saved afterwards', (
    tester,
  ) async {
    final saves = <Json>[];
    final firstSave = Completer<void>();
    await _mountApp(
      tester,
      [_full],
      handler: (call) async {
        if (call.method == 'profiles.platform' &&
            json(call.arguments)['op'] == 'save') {
          final payload = json(json(call.arguments)['payload']);
          saves.add(payload);
          if (saves.length == 1) await firstSave.future;
          return 1;
        }
        return null;
      },
    );
    unawaited(
      openForm(
        tester.element(find.byType(HomePage)),
        const ConfigurationDetailsPage(profile: _full),
      ),
    );
    await tester.pumpAndSettle();

    final field = tester.widget<FormRowTextField>(
      find.byWidgetPredicate(
        (widget) =>
            widget is FormRowTextField && widget.controller?.text == 'Remote A',
      ),
    );
    void type(String value) {
      field.controller!.text = value;
      field.onChanged!(value);
    }

    type('First');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(saves, hasLength(1));

    // The debounce fires while the first save is still awaiting the host. The
    // old code returned here and never scheduled another attempt.
    type('Second');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(saves, hasLength(1));

    firstSave.complete();
    await tester.pumpAndSettle();
    expect(saves, hasLength(2));
    expect(saves.last['name'], 'Second');
    expect(tester.takeException(), isNull);
  });
}
