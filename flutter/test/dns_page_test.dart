// The DNS forms: the schema-driven rows, the tag dialog, and the rule action
// picker. These pump the editor widgets directly, so the test asserts the form
// surface the schema yields without a service or a settings bridge.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/ui/ui.dart';
import 'package:flrone/data/dns_document.dart';
import 'package:flrone/data/dns_schema.dart';
import 'package:flrone/pages/dns_page.dart';
import 'package:flrone/ui/json/engine/schema_store.dart';

import 'support/test_app.dart';

DnsSchema loadSchema() {
  final text = File('assets/schema/sing-box.json').readAsStringSync();
  final document = SchemaStore.parse(text)!;
  return DnsSchema.fromDocument(document)!;
}

void main() {
  final schema = loadSchema();

  /// The editors put every schema field on one scrolling page: a tall surface
  /// lets a test see the whole form instead of only the rows above the fold.
  void useTallViewport(WidgetTester tester) {
    tester.view.physicalSize = const Size(1200, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  testWidgets('a server editor renders every field of its schema type', (
    tester,
  ) async {
    useTallViewport(tester);
    await tester.pumpWidget(
      TestApp(
        child: DnsServerEditorPage(
          schema: schema,
          initial: DnsServer(
            type: 'udp',
            tag: '',
            fields: <String, Object?>{'server': '1.1.1.1'},
          ),
          takenTags: const <String>{},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Server'), findsOneWidget);
    expect(find.text('server'), findsOneWidget);
    expect(find.text('server_port'), findsOneWidget);
    // The dialer fields wait behind the Advanced toggle.
    expect(find.text('udp_gso'), findsNothing);
    await tester.tap(find.text('Show advanced fields'));
    await tester.pumpAndSettle();
    expect(find.text('udp_gso'), findsOneWidget);
    expect(find.text('connect_timeout'), findsOneWidget);
    expect(find.text('domain_resolver'), findsOneWidget);
  });

  testWidgets('the tag row edits the tag through the app dialog', (
    tester,
  ) async {
    useTallViewport(tester);
    await tester.pumpWidget(
      TestApp(
        child: DnsServerEditorPage(
          schema: schema,
          initial: DnsServer(
            type: 'https',
            tag: '',
            fields: <String, Object?>{'server': 'dns.google'},
          ),
          takenTags: const <String>{},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Required'), findsOneWidget);

    await tester.tap(find.text('Tag'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'dns-remote');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    // The row's trailing label and the page title both carry the new tag.
    expect(find.text('dns-remote'), findsWidgets);
    expect(find.text('Required'), findsNothing);
  });

  testWidgets('the server type picker offers every kernel DNS type', (
    tester,
  ) async {
    useTallViewport(tester);
    await tester.pumpWidget(
      TestApp(
        child: DnsServerEditorPage(
          schema: schema,
          initial: DnsServer(
            type: 'udp',
            tag: '',
            fields: const <String, Object?>{},
          ),
          takenTags: const <String>{},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Type'));
    await tester.pumpAndSettle();
    for (final variant in schema.serverTypes) {
      expect(find.text(variant.name), findsWidgets, reason: variant.name);
    }
  });

  testWidgets('a rule editor lists the filters and offers every action', (
    tester,
  ) async {
    useTallViewport(tester);
    await tester.pumpWidget(
      TestApp(
        child: DnsRuleEditorPage(
          schema: schema,
          initial: DnsRule(
            fields: <String, Object?>{
              'action': 'route',
              'server': 'dns-remote',
            },
          ),
          servers: <DnsServer>[
            DnsServer(
              type: 'https',
              tag: 'dns-remote',
              fields: <String, Object?>{'server': 'dns.google'},
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    // The action row, the server picker over the document's tags, and the match
    // conditions the schema lists.
    expect(find.text('route'), findsOneWidget);
    expect(find.text('dns-remote'), findsWidgets);
    expect(find.text('Match conditions'), findsOneWidget);
    expect(find.text('domain'), findsOneWidget);
    expect(find.text('query_type'), findsOneWidget);
    expect(find.text('rule_set'), findsOneWidget);

    await tester.tap(find.text('Rule action'));
    await tester.pumpAndSettle();
    for (final action in dnsRuleActions) {
      expect(find.text(action), findsWidgets, reason: action);
    }
    await tester.tap(find.text('reject').last);
    await tester.pumpAndSettle();
    expect(find.text('reject'), findsOneWidget);
    // The reject action's own fields replace the route server field.
    expect(find.text('rcode'), findsOneWidget);
  });
}
