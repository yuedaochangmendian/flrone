// Real host payloads do not always carry the type each screen assumes: the
// profiles wire can hand a row over without a numeric `id` (the stats strip was
// already hardened for exactly that shape, see configuration_stats_test.dart),
// and a node document edited as raw JSON can carry a quoted port. Both crashed
// a build before this file existed.
import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/pages/protocol_form_page.dart';
import 'package:flrone/pages/test_panel_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('test.payload-types');

class _Harness {
  late final StreamController<dynamic> events;
  late final BoxController box;

  void start() {
    events = StreamController<dynamic>.broadcast();
    box = BoxController(channel: _channel, events: events.stream);
  }

  Future<void> mount(WidgetTester tester) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_channel, (call) async {
      if (call.method == 'ready') {
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped', 'modes': <String>[]},
          'profiles': <Object>[],
          'preferences': {'locale': 'en'},
        };
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(_channel, null));
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await events.close();
    });
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
  }
}

void main() {
  testWidgets('a profile row without a numeric id does not kill the grid', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    harness.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Primary profile'},
        // Partial wire row: no id at all, which the host can publish while a
        // document is still being seeded.
        {'name': 'Partial profile', 'remote': true},
      ],
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('Profiles').last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Partial profile'), findsOneWidget);
  });

  testWidgets('a quoted server_port keeps the typed node form editable', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    final rootContext = tester.element(find.byType(HomePage));
    unawaited(
      openForm<void>(
        rootContext,
        const ProtocolFormPage(
          id: 0,
          draft: {
            'groupId': 1,
            'name': 'Quoted port',
            // A node document edited through the raw JSON page can quote the port.
            'json': '{"type":"shadowsocks","server":"example.com","server_port":"443","method":"none"}',
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('443'), findsWidgets);
  });

  testWidgets('the test panel scope picker skips a profile without an id', (
    tester,
  ) async {
    final harness = _Harness()..start();
    await harness.mount(tester);
    harness.events.add({
      'type': 'profiles',
      'value': [
        {'id': 1, 'name': 'Primary profile'},
        {'name': 'Partial profile', 'remote': true},
      ],
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    final rootContext = tester.element(find.byType(HomePage));
    unawaited(openPage<void>(rootContext, const TestPanelPage()));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Scope'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // The picker lists the profile that has an id and skips the partial one;
    // the row labels the current scope, so the primary name appears twice.
    expect(find.text('Primary profile'), findsWidgets);
    expect(find.text('Partial profile'), findsNothing);
  });
}
