import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/pages/subscription_page.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'a text setting shows the stored value on the row, the example only as its hint',
    (tester) async {
      tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
      // The toolbox is a card grid; a tall viewport builds every card.
      tester.view.physicalSize = const Size(420, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const channel = MethodChannel('test.setting-text');
      final events = StreamController<dynamic>.broadcast();
      final settings = <String, dynamic>{
        'userAgent': '',
        'testUrl': 'http://cp.cloudflare.com/',
      };
      final edits = <Json>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'ready') {
          return {
            'version': 'test',
            'coreVersion': 'test',
            'dashboard': {'status': 'Started'},
            'settings': settings,
          };
        }
        if (call.method == 'settings.set') {
          final args = json(call.arguments);
          edits.add(args);
          settings[args['key'] as String] = args['value'];
          return settings;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final box = BoxController(channel: channel, events: events.stream);
      await tester.pumpWidget(BoxApp(controller: box));
      await tester.pumpAndSettle();
      unawaited(
        openPage(
          tester.element(find.byType(HomePage)),
          const SubscriptionPage(),
        ),
      );
      await tester.pumpAndSettle();
      const example = 'empty means the built-in user agent';
      // An unconfigured value shows the example in its place on the row.
      expect(find.text(example), findsOneWidget);
      // Configuring goes through the dialog, where the example is the field's hint.
      await tester.ensureVisible(find.text('User agent'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('User agent'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(InputDialog),
          matching: find.text(example),
        ),
        findsOneWidget,
      );
      await tester.enterText(
        find
            .descendant(
              of: find.byType(InputDialog),
              matching: find.byType(EditableText),
            )
            .first,
        'http://example.test/file',
      );
      await tester.tap(find.text('Submit'));
      await tester.pumpAndSettle();
      expect(edits.last, {
        'key': 'userAgent',
        'value': 'http://example.test/file',
      });
      // The row now carries the value, not the example.
      expect(find.text('http://example.test/file'), findsOneWidget);
      expect(find.text(example), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    },
  );
}
