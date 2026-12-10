import 'dart:async';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/components/dashboard_editor.dart';
import 'package:flrone/components/status_panel.dart';
import 'package:flrone/pages/tools_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/errors.dart';

void main() {
  for (final (card, scenario) in [
    for (final card in ['Network speed', 'Network takeover'])
      for (final scenario in ['add-remove', 'reorder', 'failed-save'])
        (card, scenario),
  ]) {
    testWidgets('dashboard edits $card in place: $scenario', (tester) async {
      reportFlutterErrors();
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final events = StreamController<dynamic>.broadcast();
      const channel = MethodChannel('test.dashboard-edit');
      final preferences = <String, dynamic>{'locale': 'en'};
      if (scenario == 'add-remove') {
        preferences.addAll({
          'dashboardCards': [
            'Status',
            'Network speed',
            'Outbound mode',
            'Current profile',
            'StaleCard',
            'Proxy groups',
          ],
          'hiddenCards': ['StaleCard', 'Memory', 'Intranet IP'],
        });
      }
      final systemProxy = card == 'Network takeover';
      if (systemProxy && scenario != 'add-remove') {
        preferences['dashboardCards'] = [
          'Status',
          card,
          'Network speed',
          'Outbound mode',
          'Current profile',
          'Proxy groups',
        ];
      }
      final dashboard = <String, dynamic>{
        'status': 'Started',
        'selectedProfileId': 1,
        'modes': ['rule', 'global', 'direct'],
        'mode': 'rule',
        'systemProxyAvailable': systemProxy,
        'systemProxy': true,
      };
      final calls = <MethodCall>[];
      var reject = scenario == 'failed-save';
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        switch (call.method) {
          case 'ready':
            return {
              'version': 'test',
              'coreVersion': 'test',
              'preferences': preferences,
              'profiles': [
                {'id': 1, 'name': 'Local profile', 'remote': false},
              ],
              'dashboard': dashboard,
            };
          case 'dashboard.egress':
            return {
              'ip': '203.0.113.1',
              'country': 'CN',
              'type': 'Residential',
            };
          case 'systemProxy.set':
            dashboard['systemProxy'] = json(call.arguments)['enabled'];
            events.add({'type': 'dashboard', 'value': dashboard});
            return null;
          case 'preferences.set':
            if (reject) {
              throw PlatformException(code: 'disk', message: 'Save failed');
            }
            preferences.addAll(json((call.arguments as Map)['value']));
            return preferences;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(
        BoxApp(
          controller: BoxController(channel: channel, events: events.stream),
        ),
      );
      await tester.pumpAndSettle();
      if (systemProxy) expect(find.text(card), findsOneWidget);
      final status = tester.state(find.byType(StatusPanel));
      final egressCalls = calls
          .where((call) => call.method == 'dashboard.egress')
          .length;
      Future<void> advance() async {
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        await tester.pump();
      }

      Future<void> revealControl(Finder control, double delta) async {
        await tester.scrollUntilVisible(
          control,
          delta,
          scrollable: find
              .ancestor(
                of: find.byType(DashboardEditor),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await Scrollable.ensureVisible(tester.element(control), alignment: .5);
        await advance();
        expect(control.hitTestable(), findsOneWidget);
      }

      await tester.tap(find.byTooltip('Dashboard cards'));
      await advance();
      expect(find.byType(DashboardEditor), findsOneWidget);
      expect(tester.state(find.byType(StatusPanel)), same(status));
      expect(find.byTooltip('Remove Status'), findsNothing);
      expect(find.byTooltip('Remove StaleCard'), findsNothing);
      expect(find.byTooltip('Add StaleCard'), findsNothing);
      if (scenario == 'reorder') {
        // Find this card's own handle: the default order now carries the
        // Session card after Status, so position 1 is not the card under test.
        final handle = find.descendant(
          of: find.byKey(ValueKey(card)),
          matching: find.byType(ReorderableDelayedDragStartListener),
        );
        // The centre of this tall card can sit behind the navigation bar.
        // Start on its visible upper part, as a finger would on a phone.
        final start = tester.getTopLeft(handle) + const Offset(80, 40);
        final destination =
            tester.getTopLeft(find.byType(StatusPanel)) + const Offset(80, 40);
        final listener = tester.renderObject(
          find.descendant(of: handle, matching: find.byType(Listener)).first,
        );
        expect(
          tester.hitTestOnBinding(start).path.map((entry) => entry.target),
          contains(listener),
          reason:
              'The long press must reach the drag listener at $start (target $destination).',
        );
        if (systemProxy) {
          await tester.tapAt(start);
          await advance();
          expect(
            calls.where((call) => call.method == 'systemProxy.set'),
            isEmpty,
          );
        }
        final gesture = await tester.startGesture(start);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(
          find.byKey(const ValueKey('dashboard-drag-proxy')),
          findsOneWidget,
          reason: 'A long press must lift the card before moving it.',
        );
        await gesture.moveBy(const Offset(0, -20));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        final liftedTop = tester.getTopLeft(
          find.byKey(const ValueKey('dashboard-drag-proxy')),
        );
        for (var step = 1; step <= 10; step++) {
          await gesture.moveTo(
            Offset.lerp(start - const Offset(0, 20), destination, step / 10)!,
          );
          await tester.pump(const Duration(milliseconds: 30));
        }
        expect(
          tester
              .getTopLeft(find.byKey(const ValueKey('dashboard-drag-proxy')))
              .dy,
          lessThan(liftedTop.dy - 80),
          reason: 'The held card must follow the finger to the first row.',
        );
        await tester.pump(const Duration(milliseconds: 600));
        await gesture.up();
        await advance();
        expect(
          calls.where((call) => call.method == 'preferences.set'),
          isNotEmpty,
        );
        final order = preferences['dashboardCards'] as List;
        expect(order.indexOf(card), lessThan(order.indexOf('Status')));
      } else {
        if (systemProxy && scenario == 'add-remove') {
          await revealControl(find.byTooltip('Remove $card'), 250);
        }
        await tester.tap(find.byTooltip('Remove $card'));
        await advance();
        if (scenario == 'failed-save') {
          // The save never reached the prefs, so the editor must go back to
          // the stored layout: the card comes back, with the error banner.
          expect(find.byTooltip('Remove $card'), findsOneWidget);
          // The refused write still reaches the user: the box layer reports it
          // (PlatformException message) and the editor keeps finish()'s banner.
          expect(find.text('Save failed'), findsOneWidget);
          expect(preferences['hiddenCards'], isNull);
          expect(find.byType(DashboardEditor), findsOneWidget);
          reject = false;
        } else {
          expect(find.byTooltip('Remove $card'), findsNothing);
          expect(preferences['hiddenCards'], contains(card));
          expect(preferences['dashboardCards'], isNot(contains('StaleCard')));
          expect(preferences['hiddenCards'], isNot(contains('StaleCard')));
          if (systemProxy) {
            events.add({
              'type': 'dashboard',
              'value': {...dashboard, 'systemProxyAvailable': false},
            });
            await advance();
            expect(find.byTooltip('Add $card'), findsNothing);
            await revealControl(find.byTooltip('Remove Network speed'), -250);
            await tester.tap(find.byTooltip('Remove Network speed'));
            await advance();
            expect(find.byType(DashboardEditor), findsOneWidget);
            expect(preferences['hiddenCards'], contains('Network speed'));
            expect(preferences['dashboardCards'], contains(card));
            expect(preferences['hiddenCards'], contains(card));
            events.add({'type': 'dashboard', 'value': dashboard});
            await advance();
          }
          final addCard = systemProxy ? card : 'Memory';
          await revealControl(find.byTooltip('Add $addCard'), 250);
          await tester.tap(find.byTooltip('Add $addCard'));
          await advance();
          expect(preferences['hiddenCards'], isNot(contains(addCard)));
        }
      }
      await tester.tap(find.byTooltip('Done'));
      await tester.pumpAndSettle();
      expect(find.byType(DashboardEditor), findsNothing);
      if (scenario == 'failed-save') {
        // The rolled-back edit was discarded, not retried.
        expect(preferences['hiddenCards'], isNull);
      }
      if (systemProxy) {
        expect(find.text(card), findsOneWidget);
        if (scenario == 'reorder') {
          await tester.tap(find.text(card));
          await tester.pumpAndSettle();
          final commands = calls.where(
            (call) => call.method == 'systemProxy.set',
          );
          expect(commands, hasLength(1));
          expect(json(commands.single.arguments), {'enabled': false});
        }
      }
      expect(tester.state(find.byType(StatusPanel)), same(status));
      expect(
        calls.where((call) => call.method == 'dashboard.egress'),
        hasLength(egressCalls),
      );
      if (scenario == 'add-remove') {
        await tester.tap(find.text('Tools').last);
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('About'),
          300,
          scrollable: find
              .descendant(
                of: find.byType(ToolsPage),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('Ghostty settings'), findsNothing);
        expect(find.text('Dashboard cards'), findsNothing);
        await tester.tap(find.text('Dashboard').last);
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip('Dashboard cards'));
        await advance();
        expect(find.byType(DashboardEditor), findsOneWidget);
        expect(find.byTooltip('Done').hitTestable(), findsOneWidget);
        expect(find.byType(HomePage), findsOneWidget);
        // The editor kept the position it had at the bottom of the list; the
        // Connectivity card can push Status out of the lazy list's cache.
        final editorScroll = find
            .ancestor(
              of: find.byType(DashboardEditor),
              matching: find.byType(Scrollable),
            )
            .first;
        tester.state<ScrollableState>(editorScroll).position.jumpTo(0);
        await tester.pump();
        expect(tester.state(find.byType(StatusPanel)), same(status));
        await tester.tap(find.byTooltip('Done'));
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await events.close();
    });
  }
}
