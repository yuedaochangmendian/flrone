import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/components/config_restart_notice.dart';
import 'package:flrone/data/configuration_store.dart';
import 'package:flrone/data/configuration_store_source.dart';
import 'package:flrone/data/config_apply.dart';
import 'package:flrone/pages/configuration_details_page.dart';
import 'package:flrone/pages/configuration_editor.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';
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

/// Page-level coverage for the running-service notice (F2/F5): the notice is
/// persistent on both pages, but only the editor's explicit save adds a banner
/// — the details page autosaves, so a banner per save would just repeat it.
void _pageTests() {
  const profile = <String, dynamic>{'id': 1, 'name': 'Local', 'remote': false};
  // The details page's autosaves, counted through the profile duty channel.
  var saves = 0;

  Future<BoxController> mount(
    WidgetTester tester,
    StreamController<dynamic> events,
  ) async {
    reportFlutterErrors();
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('test.config-apply-page');
    // The document the editor reads and writes: the Dart store owns it, so a
    // page test seeds one instead of mocking the channel.
    final store = ConfigurationStore(
      path: '/app/files/documents/profiles.json',
      fs: MemoryConfigurationStoreFs(),
    );
    await store.replaceAll(
      ProfilesDocument(groups: [ConfigurationRow(id: 1, name: 'Local')]),
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          // The host's own catalog, so the details page finds the profile.
          'profiles': [profile],
          'preferences': const {'locale': 'en'},
          // The service runs: a saved document is not live until a restart.
          'dashboard': {'status': 'Started', 'selectedProfileId': 1},
        };
      }
      if (call.method == 'profiles.platform') {
        if (json(call.arguments)['op'] == 'save') saves++;
        return profile;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
    return box;
  }

  testWidgets('the details page shows the running notice and autosaves without '
      'repeating it in a banner', (tester) async {
    final events = StreamController<dynamic>.broadcast();
    addTearDown(events.close);
    await mount(tester, events);
    unawaited(
      openForm(
        tester.element(find.byType(HomePage)),
        const ConfigurationDetailsPage(profile: profile),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ConfigRestartNotice), findsOneWidget);
    expect(find.text(_hint), findsOneWidget);
    expect(find.text('Done'), findsNothing);

    // An edit autosaves after the debounce; the save still goes through.
    await tester.enterText(find.byType(TextField).first, 'Renamed');
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(saves, 1);

    // Still exactly the persistent notice: no Done, no second restart line.
    expect(find.byType(ConfigRestartNotice), findsOneWidget);
    expect(find.text(_hint), findsOneWidget);
    expect(find.text('Done'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'the editor shows the running notice and an explicit save adds the '
    'Done and restart banners once',
    (tester) async {
      final events = StreamController<dynamic>.broadcast();
      addTearDown(events.close);
      await mount(tester, events);
      unawaited(
        openForm(
          tester.element(find.byType(HomePage)),
          const ConfigurationEditor(profile: profile),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ConfigRestartNotice), findsOneWidget);
      expect(find.text(_hint), findsOneWidget);

      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Done'), findsOneWidget);
      expect(find.text(_hint), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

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

  _pageTests();
}
