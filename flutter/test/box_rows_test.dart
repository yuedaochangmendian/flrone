// Group/node row payloads and isolate hops. Split from box_test.dart; assertions are unchanged.

import 'package:flrone/box.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/box_fakes.dart';
import 'support/box_harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final harness = BoxHarness();
  late BoxController box;
  setUp(() {
    harness.start();
    box = harness.box;
  });
  tearDown(harness.stop);


  // The Proxies screen's node rows ride the bulk lane while it is open; every other screen
  // gets the counts-only map on the ordinary path. Both must land in the same field.
  test('encoded group rows land in groups', () async {
    box.handleEvent({
      'type': 'groups',
      'value': codecBytes([
        {
          'id': 7,
          'tag': 'Primary',
          'nodeCount': 2,
          'items': [
            {
              'id': 70,
              'tag': '香港 01',
              'type': 'vless',
              'delay': 40,
              'testedAt': 1,
            },
            {
              'id': 71,
              'tag': '东京 01',
              'type': 'shadowsocks',
              'delay': 0,
              'testedAt': 0,
            },
          ],
        },
      ]),
    });
    await bulkSettled();

    expect(box.groups, hasLength(1));
    expect(box.groups.single['tag'], 'Primary');
    expect((box.groups.single['items'] as List).map((node) => node['id']), [
      70,
      71,
    ]);
  });

  test('the counts-only group map still applies', () {
    box.handleEvent({
      'type': 'groups',
      'value': [
        {'id': 7, 'tag': 'Primary', 'nodeCount': 3, 'items': <Object?>[]},
      ],
    });

    expect(box.groups.single['nodeCount'], 3);
    expect(box.groups.single['items'], isEmpty);
  });

  test('rows, then counts, then rows again each apply', () async {
    final rows = [
      {
        'id': 7,
        'tag': 'Primary',
        'nodeCount': 1,
        'items': [
          {
            'id': 70,
            'tag': '香港 01',
            'type': 'vless',
            'delay': 40,
            'testedAt': 1,
          },
        ],
      },
    ];
    final counts = [
      {'id': 7, 'tag': 'Primary', 'nodeCount': 1, 'items': <Object?>[]},
    ];

    // Proxies opens: rows on the bulk lane.
    box.handleEvent({'type': 'groups', 'value': codecBytes(rows)});
    await bulkSettled();
    expect(box.groups.single['items'], hasLength(1), reason: 'rows arrived');

    // It closes: the host switches back to the counts map on the priority lane.
    // The rows are kept while the count still describes them, so returning to
    // the tab cannot paint an empty "No results" frame.
    box.handleEvent({'type': 'groups', 'value': counts});
    expect(
      box.groups.single['items'],
      hasLength(1),
      reason: 'a counts-only frame keeps rows whose nodeCount is unchanged',
    );

    // A changed count has no valid rows to keep: wait for the bulk frame.
    box.handleEvent({
      'type': 'groups',
      'value': [
        {'id': 7, 'tag': 'Primary', 'nodeCount': 2, 'items': <Object?>[]},
      ],
    });
    expect(
      box.groups.single['items'],
      isEmpty,
      reason: 'a changed nodeCount drops the stale rows',
    );

    // Reopening sends rows again; the lane mix must not leave the screen on counts.
    box.handleEvent({'type': 'groups', 'value': codecBytes(rows)});
    await bulkSettled();
    expect(box.groups.single['items'], hasLength(1));
  });

  test(
    'a node-row payload above the threshold survives the isolate hop',
    () async {
      // 800 nodes ≈ 85 KiB on the wire, the shape a large catalog produces for the Proxies
      // screen; decoded with the same top-level function `_enqueueBulk` awaits for it.
      final value = [
        for (var group = 0; group < 20; group++)
          {
            'id': group,
            'tag': 'group $group',
            'nodeCount': 40,
            'items': [
              for (var node = 0; node < 40; node++)
                {
                  'id': group * 1000 + node,
                  'tag': 'node $group/$node',
                  'type': 'vless',
                  'delay': 40,
                  'testedAt': 1793030400000,
                },
            ],
          },
      ];
      final bytes = codecBytes(value);
      expect(bytes.length, greaterThan(bulkDecodeBytes));

      final decoded = await decodeBulkPayloadIsolated(bytes) as List;
      expect(decoded, equals(decodeBulkPayload(bytes)));
      expect((decoded.last as Map)['items'], hasLength(40));
    },
  );

  test('a payload above the threshold decodes in another isolate', () async {
    // The same expression BoxController uses for a large batch: the codec and typed-data
    // payload must survive the isolate hop (the widget-test clock cannot drive this branch).
    final value = {
      'entries': [
        for (var id = 0; id < 2000; id++)
          {'id': id, 'level': 'info', 'message': 'line $id'},
      ],
      'reset': true,
    };
    final bytes = codecBytes(value);
    expect(bytes.length, greaterThan(bulkDecodeBytes));
    final decoded = await decodeBulkPayloadIsolated(bytes) as Map;
    expect(decoded['entries'], hasLength(2000));
    expect((decoded['entries'] as List).last['message'], 'line 1999');
  });

  test('a malformed bulk frame is dropped with one diagnostic', () async {
    final messages = <String>[];
    final sub = box.messageEvents.map((e) => e.text).listen(messages.add);
    addTearDown(sub.cancel);
    // 0xFF is not a StandardMessageCodec type: the decode throws "Message corrupted".
    box.handleEvent({
      'type': 'connections',
      'value': Uint8List.fromList([0xFF]),
    });
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(box.connections, isEmpty);
    expect(messages, hasLength(1));
    expect(messages.single, contains('connections payload dropped'));
    // The same feed's next bad frame is not reported again.
    box.handleEvent({
      'type': 'connections',
      'value': Uint8List.fromList([0xFF]),
    });
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(messages, hasLength(1));
  });
}
