import 'dart:async';
import 'dart:math' as math;

import 'package:flrone/components/record.dart';
import 'package:flrone/app.dart';
import 'package:flrone/pages/logs_page.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_sliver_list/super_sliver_list.dart';

/// Two tails with interleaved timestamps, so every assertion is also an ordering check.
/// The screen shows each line as it was written: the core's own level prefix is part of
/// the text now that a row has no badge to repeat it.
final _kernel = <Json>[
  {
    'id': 1,
    'level': 'info',
    'message': 'INFO[0001] inbound connection from 10.0.0.2',
    'receivedAt': 1000,
  },
  {
    'id': 2,
    'level': 'warn',
    'message': 'WARN[0002] lookup failed for example.com',
    'receivedAt': 3000,
  },
];
final _logcat = <Json>[
  {
    'id': 1,
    'level': 'debug',
    'message': 'VelocityTracker: speed rezero info dump',
    'receivedAt': 2000,
  },
  {
    'id': 2,
    'level': 'error',
    'message': 'FlroneActivity: no such method',
    'receivedAt': 4000,
  },
];

void main() {
  late StreamController<dynamic> events;
  late BoxController box;
  String? exported;
  final calls = <MethodCall>[];
  final messages = <String>[];
  Object? saveResult = true;
  Object? clearThrow;
  Completer<Object?>? pendingSave;
  Object? readyPreferences;
  Object? readySettings;

  /// Most tests exercise a recording screen, so capture defaults on; the
  /// capture-gate cases pass `capture: false` to start from the off state.
  Future<void> mount(WidgetTester tester, {bool capture = true}) async {
    tester.binding.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.binding.platformDispatcher.clearLocalesTestValue);
    tester.view.physicalSize = const Size(360, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    const channel = MethodChannel('test.logs');
    events = StreamController<dynamic>.broadcast();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    calls.clear();
    messages.clear();
    saveResult = true;
    pendingSave = null;
    exported = null;
    // The host's stored preferences document: `ready` seeds it and every
    // `preferences.set` merges into it, exactly like FlroneUiStore.
    final storedPreferences = <String, Object?>{'openLogs': capture};
    if (readyPreferences is Map) {
      storedPreferences.addAll(
        (readyPreferences as Map).cast<String, Object?>(),
      );
    }
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'ready') {
        final settings = <String, Object?>{'logLevel': 'info'};
        if (readySettings is Map) {
          settings.addAll((readySettings as Map).cast<String, Object?>());
        }
        return {
          'version': 'test',
          'coreVersion': 'test',
          'dashboard': {'status': 'Stopped'},
          'preferences': Map<String, Object?>.of(storedPreferences),
          'settings': settings,
        };
      }
      if (call.method == 'settings.set') {
        // The host answers with the whole settings document.
        final arguments = call.arguments as Map;
        return {'logLevel': arguments['value']};
      }
      if (call.method == 'preferences.set') {
        // The host merges the patch into the stored document and answers the
        // whole thing (FlroneUiStore.writePreferences). Returning only the patch
        // would drop openLogs when the boot guard writes its marker at startup.
        final patch = ((call.arguments as Map)['value'] as Map)
            .cast<String, Object?>();
        storedPreferences.addAll(patch);
        storedPreferences.removeWhere((_, value) => value == null);
        return Map<String, Object?>.of(storedPreferences);
      }
      if (call.method == 'document.save') {
        exported = json(call.arguments)['content'] as String;
        if (saveResult is PlatformException) throw saveResult!;
        return pendingSave == null ? saveResult : await pendingSave!.future;
      }
      if (call.method == 'logs.clear' || call.method == 'logs.logcat.clear') {
        if (clearThrow != null) throw clearThrow!;
        return true;
      }
      return null;
    });
    box = BoxController(channel: channel, events: events.stream);
    // Load `ready` (and with it the capture preference) before the first frame:
    // the page's first build must already see the verdict, not race the shell's
    // own unawaited startup.
    await box.initialize();
    final messageSubscription = box.messageEvents
        .map((e) => e.text)
        .listen(messages.add);
    await tester.pumpWidget(BoxApp(controller: box));
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await messageSubscription.cancel();
      await events.close();
      messenger.setMockMethodCallHandler(channel, null);
    });
    unawaited(
      openPage(tester.element(find.byType(HomePage)), const LogsPage()),
    );
    await tester.pumpAndSettle();
  }

  Scaffold scaffold(WidgetTester tester) => tester.widget<Scaffold>(
    find
        .descendant(of: find.byType(LogsPage), matching: find.byType(Scaffold))
        .first,
  );

  // The toolbar folds whatever does not fit into its overflow menu, so the action is found by
  // label rather than by position.
  IconButtonData action(WidgetTester tester, String tooltip) =>
      scaffold(tester).iconActions
          .firstWhere((item) => item.tooltip == tooltip);

  /// The export action is a menu now: the plain tail and the diagnostics
  /// bundle. This picks one entry the way the user does.
  Future<void> pickExport(WidgetTester tester, String label) async {
    action(tester, 'Export').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  /// The message bodies as rendered, in list order (oldest first: the list is reversed).
  List<String?> bodies(WidgetTester tester) => tester
      .widgetList<SelectableText>(find.byType(SelectableText))
      .map((text) => text.data)
      .toList();

  Future<void> emit(
    WidgetTester tester, {
    List<Json>? kernel,
    List<Json>? logcat,
  }) async {
    if (kernel != null) {
      events.add({
        'type': 'logs',
        'value': {'entries': kernel},
      });
    }
    if (logcat != null) {
      events.add({
        'type': 'logcat',
        'value': {'entries': logcat, 'reset': true},
      });
    }
    // List events coalesce their notifications over a short window, so the clock has
    // to pass it before the list rebuilds.
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 50),
    );
    await tester.pumpAndSettle();
  }

  /// Every `logs.logcat.visible` the page negotiated, oldest first.
  List<Map<Object?, Object?>> negotiated() => [
    for (final call in calls)
      if (call.method == 'logs.logcat.visible')
        (call.arguments as Map).cast<Object?, Object?>(),
  ];

  testWidgets('the export menu is reachable before either tail records', (
    tester,
  ) async {
    await mount(tester);
    expect(find.text('No logs'), findsOneWidget);
    // The diagnostics bundle is useful before any log exists; only the clear
    // waits for content.
    expect(action(tester, 'Export').onPressed, isNotNull);
    expect(action(tester, 'Clear all logs').onPressed, isNull);
    action(tester, 'Export').onPressed!();
    await tester.pumpAndSettle();
    expect(find.text('Export diagnostics'), findsOneWidget);
    expect(find.text('Export logs'), findsNothing);
    await tester.tap(find.text('Export diagnostics'));
    await tester.pumpAndSettle();
    expect(exported, contains('# Flrone diagnostics bundle'));
    expect(messages, ['Exported']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('one list merges both tails in time order and tags each level', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    // Every line as written, oldest first; nothing is re-shaped for the screen.
    expect(bodies(tester), [
      'INFO[0001] inbound connection from 10.0.0.2',
      'VelocityTracker: speed rezero info dump',
      'WARN[0002] lookup failed for example.com',
      'FlroneActivity: no such method',
    ]);
    // The level is a tag again, so a scanning reader can spot error/trace rows.
    expect(find.byType(RecordLabel), findsNWidgets(4));
    for (final level in ['info', 'debug', 'warn', 'error']) {
      expect(find.text(level), findsOneWidget);
    }
    expect(find.byKey(const ValueKey('log-source')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search keeps the raw text of either tail', (tester) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    scaffold(tester).searchState!.onSearch('example');
    await tester.pumpAndSettle();
    expect(bodies(tester), ['WARN[0002] lookup failed for example.com']);
    scaffold(tester).searchState!.onSearch('flroneactivity');
    await tester.pumpAndSettle();
    expect(bodies(tester), ['FlroneActivity: no such method']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rows start below the floating bar without a blank band', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    // The keyword strip is a horizontal ListView too; the log rows live in the vertical one.
    final rows = find.byWidgetPredicate(
      (widget) =>
          widget is SuperListView && widget.scrollDirection == Axis.vertical,
    );
    final list = tester.getRect(rows);
    final page = tester.getRect(find.byType(Scaffold).first);
    final topInset = tester.element(rows).contentTopPadding;
    // With the level chip strip present the scaffold lays the body below its
    // header and reports a zero inset; what matters is that the list starts
    // below the page top and its first row starts at the list top.
    expect(topInset, greaterThanOrEqualTo(0));
    expect(list.top, greaterThanOrEqualTo(page.top + topInset - 0.5));
    final items = find.byType(RecordListItem);
    final top = [
      for (var index = 0; index < items.evaluate().length; index++)
        tester.getRect(items.at(index)).top,
    ].reduce(math.min);
    // No second gap between the list viewport and its first row.
    expect(top - list.top, lessThan(0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long tail is lazy instead of shrink-wrapped', (tester) async {
    await mount(tester);
    final many = <Json>[
      for (var index = 0; index < 60; index++)
        {
          'id': index,
          'level': 'info',
          'message': 'line $index',
          'receivedAt': 1000 + index,
        },
    ];
    await emit(tester, logcat: many);
    final list = tester.widget<SuperListView>(
      find.byWidgetPredicate(
        (widget) =>
            widget is SuperListView && widget.scrollDirection == Axis.vertical,
      ),
    );
    expect(
      list.shrinkWrap,
      isFalse,
      reason: 'past the threshold the list must lay out only visible rows',
    );
    expect(
      find.byType(RecordListItem).evaluate().length,
      lessThan(60),
      reason: 'a shrink-wrapped list would have built every row',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the log level setting reaches the ring on open', (tester) async {
    readySettings = {'logLevel': 'warn'};
    addTearDown(() => readySettings = null);
    await mount(tester);
    // One recording level for both tails: the settings value becomes logcat's filter spec.
    expect(negotiated().first, {'visible': true, 'level': 'warn'});
    await emit(tester, kernel: _kernel, logcat: _logcat);
    expect(bodies(tester), hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('clear empties both tails after confirmation', (tester) async {
    await mount(tester);
    await emit(tester, kernel: _kernel);
    // The kernel tail alone is enough to offer the clear action now.
    expect(action(tester, 'Clear all logs').onPressed, isNotNull);
    await emit(tester, logcat: _logcat);
    action(tester, 'Clear all logs').onPressed!();
    await tester.pumpAndSettle();
    // Irreversible: nothing is cleared until the confirmation is accepted.
    expect(calls.where((call) => call.method == 'logs.clear'), isEmpty);
    expect(calls.where((call) => call.method == 'logs.logcat.clear'), isEmpty);
    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'logs.clear'), hasLength(1));
    expect(
      calls.where((call) => call.method == 'logs.logcat.clear'),
      hasLength(1),
    );
    // Both tails report empty afterwards; the screen must dispose the reversed list
    // without a null-check crash and offer the empty state again.
    await emit(tester, kernel: const [], logcat: const []);
    expect(find.text('No logs'), findsOneWidget);
    expect(action(tester, 'Clear all logs').onPressed, isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clear reports a host refusal and keeps the rows on screen', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel);
    clearThrow = PlatformException(code: 'busy', message: 'Core busy');
    addTearDown(() => clearThrow = null);
    action(tester, 'Clear all logs').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pump(const Duration(milliseconds: 50));
    // The failure is reported to the host (the app's own error surface) and
    // the rows stay on screen rather than being silently discarded.
    expect(messages, contains('Core busy'));
    expect(bodies(tester), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clear drops this process\'s FFI kernel rows too', (
    tester,
  ) async {
    await mount(tester);
    await emit(
      tester,
      kernel: [
        {
          'id': 0x10000002,
          'level': 'error',
          'message': 'ERROR[0002] kernel row',
          'receivedAt': 2000,
        },
      ],
    );
    expect(box.logs, isNotEmpty);
    action(tester, 'Clear all logs').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pumpAndSettle();
    // The channel reset keeps high-id kernel rows by design; the clear operation must
    // remove them itself or the kernel tail would survive "Clear all logs".
    expect(
      box.logs.where((entry) => (entry['id'] as num? ?? 0) >= 0x10000000),
      isEmpty,
    );
    expect(find.text('No logs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a long tail can be cleared without a list crash', (
    tester,
  ) async {
    await mount(tester);
    final many = [
      for (var id = 1; id <= 400; id++)
        {
          'id': id,
          'level': id % 7 == 0 ? 'error' : 'info',
          'message': 'INFO[0000] core: line $id',
          'receivedAt': 1000 + id,
        },
    ];
    final manyCat = [
      for (var id = 1; id <= 400; id++)
        {
          'id': id,
          'level': id % 5 == 0 ? 'warn' : 'debug',
          'message': 'Flrone: line $id',
          'receivedAt': 1000 + id,
        },
    ];
    await emit(tester, kernel: many, logcat: manyCat);
    expect(bodies(tester), isNotEmpty);
    action(tester, 'Clear all logs').onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Clear'));
    await tester.pumpAndSettle();
    await emit(tester, kernel: const [], logcat: const []);
    expect(find.text('No logs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the newest line is visible when the list opens at the end', (
    tester,
  ) async {
    await mount(tester);
    final many = [
      for (var id = 1; id <= 120; id++)
        {
          'id': id,
          'level': 'info',
          'message': 'INFO[0000] core: line $id',
          'receivedAt': 1000 + id,
        },
    ];
    await emit(tester, kernel: many);
    expect(find.text('INFO[0000] core: line 120'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping and dragging a row does not throw', (tester) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    final body = find.byType(SelectableText).first;
    await tester.tap(body);
    await tester.pumpAndSettle();
    await tester.drag(
      find.byWidgetPredicate(
        (widget) =>
            widget is SuperListView && widget.scrollDirection == Axis.vertical,
      ),
      const Offset(0, 120),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('level facets count and filter the merged tails', (tester) async {
    await mount(tester);
    // Two levels only: the chip strip is a horizontal list and four chips would
    // push the warn chip off-screen at the test width.
    await emit(tester, kernel: _kernel);
    expect(find.text('all 2'), findsOneWidget);
    expect(find.text('warn 1'), findsOneWidget);

    await tester.tap(find.text('warn 1'));
    await tester.pumpAndSettle();
    expect(bodies(tester), ['WARN[0002] lookup failed for example.com']);

    await tester.tap(find.text('all 2'));
    await tester.pumpAndSettle();
    expect(bodies(tester), hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('export writes every row even while a filter is active', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    scaffold(tester).searchState!.onSearch('example');
    await tester.pumpAndSettle();
    expect(bodies(tester), hasLength(1));

    await pickExport(tester, 'Export logs');
    final lines = exported!
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    expect(
      lines,
      hasLength(4),
      reason: 'FlClash exports the tail, not the filtered view',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('export writes the merged stream, one line per row', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    await pickExport(tester, 'Export logs');
    final lines = exported!
        .split('\n')
        .where((line) => line.isNotEmpty)
        .toList();
    expect(lines, hasLength(4));
    expect(
      lines[0],
      matches(
        RegExp(r'^\d{2}:\d{2}:\d{2}\.\d{3} INFO\[0001\] inbound connection'),
      ),
    );
    expect(lines[1], contains('VelocityTracker'));
    expect(lines[3], contains('FlroneActivity'));
    // The tail is no longer named: the merged stream is what the screen showed.
    expect(exported, isNot(contains('[kernel]')));
    expect(messages, ['Exported']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('export reports success and failure, and stays quiet on cancel', (
    tester,
  ) async {
    await mount(tester);
    await emit(tester, kernel: _kernel, logcat: _logcat);
    for (final result in [true, false]) {
      messages.clear();
      saveResult = result;
      await pickExport(tester, 'Export logs');
      expect(messages, [result ? 'Exported' : 'Export failed']);
    }
    messages.clear();
    saveResult = null;
    await pickExport(tester, 'Export logs');
    expect(messages, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'export prevents reentry and reports platform errors without losing records',
    (tester) async {
      await mount(tester);
      pendingSave = Completer<Object?>();
      await emit(tester, kernel: _kernel, logcat: _logcat);
      await pickExport(tester, 'Export logs');
      expect(
        calls.where((call) => call.method == 'document.save'),
        hasLength(1),
      );
      // The busy state is what blocks a second export: the toolbar action
      // disables until the pending save answers.
      expect(action(tester, 'Export').onPressed, isNull);
      pendingSave!.complete(null);
      await tester.pumpAndSettle();
      expect(action(tester, 'Export').onPressed, isNotNull);
      pendingSave = null;
      saveResult = PlatformException(
        code: 'failed',
        message: 'Cannot write document',
      );
      await pickExport(tester, 'Export logs');
      expect(messages, ['Cannot write document']);
      expect(bodies(tester), hasLength(4));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'export diagnostics redacts per section and saves without a second pass',
    (tester) async {
      await mount(tester);
      await emit(tester, kernel: _kernel, logcat: _logcat);
      await pickExport(tester, 'Export diagnostics');
      final saves = calls
          .where((call) => call.method == 'document.save')
          .toList();
      expect(saves, hasLength(1));
      final arguments = json(saves.single.arguments);
      // The bundle redacted its own free-text sections through the host redactor
      // before assembly, so the save must NOT ask for a second blanket pass: that
      // pass would also redact [settings], whose long camelCase keys the BASE64
      // rule turns into <key>. The plain log export still saves with redact: true.
      expect(arguments['redact'], isNot(true));
      expect(calls.where((call) => call.method == 'text.redact'), isNotEmpty);
      expect(
        arguments['name'],
        matches(RegExp(r'^Flrone-diagnostics-\d{8}-\d{6}\.log$')),
      );
      final content = arguments['content'] as String;
      // The sections the host and the test cannot answer say so; the ones the
      // controller can answer carry their facts.
      expect(content, contains('# Flrone diagnostics bundle'));
      expect(content, contains('versionName: test'));
      expect(content, contains('[memory]\nunavailable:'));
      expect(content, contains('[crash]\nnone kept'));
      expect(content, contains('[settings]\nlogLevel: info'));
      // The tail lands in the bundle in the export format.
      expect(content, contains('INFO[0001] inbound connection'));
      expect(content, contains('FlroneActivity: no such method'));
      expect(messages, ['Exported']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a burst of log events shares one rebuild', (tester) async {
    await mount(tester);
    var notified = 0;
    box.addListener(() => notified++);
    Json line(int id) => {
      'id': id,
      'level': 'info',
      'message': 'INFO[0001] core: line $id',
    };
    events.add({
      'type': 'logs',
      'value': {
        'reset': false,
        'firstId': 1,
        'entries': [line(1)],
      },
    });
    events.add({
      'type': 'logs',
      'value': {
        'reset': false,
        'firstId': 1,
        'entries': [line(2)],
      },
    });
    await tester.pumpAndSettle();
    expect(box.logs.map((entry) => entry['id']), [1, 2]);
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 50),
    );
    await tester.pumpAndSettle();
    expect(notified, 1);
    expect(
      bodies(tester),
      unorderedEquals(['INFO[0001] core: line 1', 'INFO[0001] core: line 2']),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('each tail keeps a fixed window however long it runs', (
    tester,
  ) async {
    await mount(tester);
    final many = [
      for (var id = 1; id <= BoxController.maxLogLength + 88; id++)
        {'id': id, 'level': 'info', 'message': 'INFO[0000] core: line $id'},
    ];
    events.add({
      'type': 'logs',
      'value': {'entries': many},
    });
    await tester.pump(
      BoxController.batchWindow + const Duration(milliseconds: 50),
    );
    await tester.pumpAndSettle();
    expect(box.logs, hasLength(BoxController.maxLogLength));
    // The oldest fell off the front; the newest is still the last line shown.
    expect(box.logs.first['id'], 89);
    expect(box.logs.last['id'], many.length);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capture off negotiates no tail and offers the switch', (
    tester,
  ) async {
    await mount(tester, capture: false);
    // openLogs is off: both tails ask for visible=false even though the page
    // is on screen.
    expect(negotiated().last, {'visible': false, 'level': 'info'});
    expect(
      calls
          .where((call) => call.method == 'logs.visible')
          .map((call) => json(call.arguments)['visible']),
      everyElement(false),
    );
    // The empty state explains the off state instead of a bare "No logs".
    expect(find.text('Log capture is off'), findsOneWidget);
    expect(find.text('No logs'), findsNothing);
    expect(action(tester, 'Start log capture').isSelected, false);

    // The toolbar toggle writes the preference and re-negotiates both tails.
    action(tester, 'Start log capture').onPressed!();
    await tester.pumpAndSettle();
    expect(
      calls.where((call) => call.method == 'preferences.set').last.arguments,
      {
        'value': {'openLogs': true},
      },
    );
    expect(negotiated().last, {'visible': true, 'level': 'info'});
    expect(
      json(
        calls.where((call) => call.method == 'logs.visible').last.arguments,
      )['visible'],
      true,
    );
    expect(action(tester, 'Log capture').isSelected, true);

    // Turning it back off stops the tails again while the page stays open.
    action(tester, 'Log capture').onPressed!();
    await tester.pumpAndSettle();
    expect(negotiated().last, {'visible': false, 'level': 'info'});
    expect(action(tester, 'Start log capture').isSelected, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('capture on at ready negotiates the tails at once', (
    tester,
  ) async {
    readyPreferences = {'openLogs': true};
    addTearDown(() => readyPreferences = null);
    await mount(tester);
    expect(negotiated().first, {'visible': true, 'level': 'info'});
    expect(action(tester, 'Log capture').isSelected, true);
    // With capture on the ordinary empty state returns.
    expect(find.text('No logs'), findsOneWidget);
    expect(find.text('Log capture is off'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
