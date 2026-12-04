import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flrone/app.dart';
import 'package:flrone/widgets.dart';
import 'package:flrone/data/configuration_document_status.dart';
import 'package:flrone/pages/backup_page.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flrone/services/backup_webdav.dart';
import 'package:flrone/services/backup_store.dart';
import 'package:flrone/services/webdav_account.dart' show secureChannelName;
import 'package:flrone/services/webdav_client.dart' show WebDavException;

import 'support/errors.dart';
import 'support/fake_webdav_backup.dart';

const _sample = {
  'format': 'flrone-1',
  'profiles': [
    {'id': 1, 'name': 'Synthetic', 'content': '{}'},
  ],
};
const _account = {
  'uri': 'https://dav.example.test/directory',
  'user': 'account',
  'password': 'synthetic',
  'fileName': 'test.json',
};

Future<BoxController> _mount(
  WidgetTester tester,
  Future<dynamic> Function(MethodCall) handler, {
  String strategy = 'Compatible',
  Future<bool> Function(Map<String, dynamic>?)? webDavChecker,
  Map<String, dynamic>? account,
  bool Function()? failAccountSave,
  List<MethodCall>? recordCalls,
  WebDavBackupTransport? webDavBackup,
  Future<ConfigurationDocumentStatus> Function()? documentStatus,
  Future<Map<String, dynamic>> Function()? kotlinView,
  List<String> restoreWarnings = const [],
}) async {
  // ADR 0005 phase 4: backup.create/restore are Dart-owned now. The widget
  // tests still assert on the old channel calls as the envelope contract, so
  // the injected write functions record an equivalent MethodCall and delegate
  // to the test's handler — the page and assertions stay byte-for-byte the same.
  Future<dynamic> createStub(String scope) async {
    recordCalls?.add(const MethodCall('backup.create'));
    return handler(const MethodCall('backup.create'));
  }

  Future<List<String>> restoreStub(
    dynamic backup,
    String scope,
    String strategy,
  ) async {
    recordCalls?.add(
      MethodCall('backup.restore', {
        'backup': backup,
        'scope': scope,
        'strategy': strategy,
      }),
    );
    await handler(
      MethodCall('backup.restore', {
        'backup': backup,
        'scope': scope,
        'strategy': strategy,
      }),
    );
    // The production path answers the RestoreResult; the injected one answers
    // the warning list, which is what the page's result dialog renders.
    return restoreWarnings;
  }

  reportFlutterErrors();
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  const channel = MethodChannel('test.backup');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  // The account is a Dart-owned `webdavAccount` value in the preferences
  // document. `ready` carries it; there is no webdav.get/set channel and the
  // legacy Room fold is gone. preferences.set is the persistence path.
  final preferences = <String, dynamic>{
    'locale': 'en',
    'restoreStrategy': strategy,
    'webdavAccount': ?account,
  };
  messenger.setMockMethodCallHandler(channel, (call) async {
    recordCalls?.add(call);
    if (call.method == 'ready') {
      return {
        'version': 'test',
        'coreVersion': 'test',
        'dashboard': {'status': 'Stopped'},
        'preferences': Map<String, dynamic>.from(preferences),
      };
    }
    if (call.method == 'preferences.set') {
      if (failAccountSave?.call() == true) {
        throw PlatformException(
          code: 'disk',
          message: 'Synthetic account save failed',
        );
      }
      final values = json(call.arguments)['value'] as Map<String, dynamic>;
      values.forEach((key, value) {
        if (value == null) {
          preferences.remove(key);
        } else {
          preferences[key] = value;
        }
      });
      return Map<String, dynamic>.from(preferences);
    }
    return handler(call);
  });
  addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  // S10: the account's password is sealed by the Keystore channel before it is
  // written. The test host has no device key, so one deterministic stand-in
  // stands in for it — the assertions below then see the envelope the store
  // actually persists, not a plaintext password the store would refuse to write.
  const secure = MethodChannel(secureChannelName);
  messenger.setMockMethodCallHandler(secure, (call) async {
    final value = (call.arguments as Map)['value'] as String;
    return switch (call.method) {
      'seal' => 'enc:v1:test:$value',
      'open' =>
        value.startsWith('enc:v1:test:')
            ? value.substring('enc:v1:test:'.length)
            : null,
      _ => null,
    };
  });
  addTearDown(() => messenger.setMockMethodCallHandler(secure, null));
  final box = BoxController(
    channel: channel,
    events: const Stream.empty(),
    // WebDAV connectivity is pure Dart now; inject a deterministic probe so
    // the page never opens a socket in a widget test.
    webDavChecker: webDavChecker ?? (_) async => true,
    // ADR 0005 phase 4: the WebDAV backup transport is Dart-owned; inject a fake.
    webDavBackupFactory: (_, {appVersion = ''}) => webDavBackup,
    // S-07: widget tests run in a fake-async zone, where real file I/O never
    // completes. Stage the fake transport's bytes synchronously and hand the
    // controller a `thrPath` envelope — the same shape the streamed production
    // path produces.
    webDavRestoreStager: webDavBackup == null
        ? null
        : (entry) async {
            final bytes = await webDavBackup.download(entry);
            final container = thrnDecode(bytes);
            final dir = Directory.systemTemp.createTempSync('thrn-webdav-');
            final file = File('${dir.path}/${entry.file}');
            file.writeAsBytesSync(bytes, flush: true);
            return <String, dynamic>{
              'format': container.version,
              'createdAt': container.createdAt,
              // The synthetic DB has no profiles table: an empty preview, as
              // on a stock device, so the page's scope rules stay testable.
              'profiles': const <Map<String, dynamic>>[],
              'thrPath': file.path,
              // Same envelope shape as the streamed path: the UI payload comes
              // from the container meta and drives the kept-keys preview.
              'ui': container.flroneUi,
            };
          },
    // ADR 0005 phase 4: the backup write path is Dart-owned; inject stubs that
    // preserve the old channel-call contract the assertions below rely on.
    backupCreator: createStub,
    backupRestorer: restoreStub,
    configurationDocumentStatusFn: documentStatus,
    profileDocumentKotlinViewFn: kotlinView,
  );
  await tester.pumpWidget(BoxApp(controller: box));
  await tester.pumpAndSettle();
  unawaited(
    openPage(tester.element(find.byType(HomePage)), const BackupPage()),
  );
  await tester.pumpAndSettle();
  return box;
}

Future<void> _scrollTo(WidgetTester tester, String key) async {
  await tester.scrollUntilVisible(
    find.byKey(ValueKey(key)),
    160,
    scrollable: find
        .descendant(
          of: find.byType(BackupPage),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
}

Future<void> _tapRow(WidgetTester tester, String key) async {
  await _scrollTo(tester, key);
  await tester.tap(find.byKey(ValueKey(key)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'canceled local pickers never report success or restore data; exports use compact JSON',
    (tester) async {
      final calls = <MethodCall>[];
      await _mount(tester, (call) async {
        calls.add(call);
        if (call.method == 'backup.create') return _sample;
        if (call.method == 'backup.open') return _sample;
        if (call.method == 'document.save') return false;
        return null;
      });
      await _tapRow(tester, 'local-backup');
      expect(find.text('Backup complete'), findsNothing);
      final content =
          json(
                calls
                    .singleWhere((call) => call.method == 'document.save')
                    .arguments,
              )['content']
              as String;
      expect(content, jsonEncode(_sample));
      await _tapRow(tester, 'local-restore');
      await tester.tap(find.text('Restore profiles only'));
      await tester.pumpAndSettle();
      // The read comes first now, so it carries no scope; the choice is what the dialog is for.
      expect(
        calls.singleWhere((call) => call.method == 'backup.open').arguments,
        isNull,
      );
      expect(find.text('Restore 1 profiles?'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(calls.where((call) => call.method == 'backup.restore'), isEmpty);
      expect(find.text('Restore complete'), findsNothing);
      expect(find.byType(BackupPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a cancelled local picker asks nothing further and restores nothing',
    (tester) async {
      final calls = <MethodCall>[];
      await _mount(tester, (call) async {
        calls.add(call);
        // The bridge answers null when the user backs out of the file picker.
        if (call.method == 'backup.open') return null;
        return null;
      });
      await _tapRow(tester, 'local-restore');
      expect(find.text('No backup to restore'), findsNothing);
      expect(find.text('Restore profiles only'), findsNothing);
      expect(calls.where((call) => call.method == 'backup.restore'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a backup without profiles refuses a profiles-only restore', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    await _mount(tester, (call) async {
      calls.add(call);
      if (call.method == 'backup.open') {
        return {'format': 'flrone-1', 'profiles': <Json>[]};
      }
      return null;
    });
    await _tapRow(tester, 'local-restore');
    await tester.tap(find.text('Restore profiles only'));
    await tester.pumpAndSettle();
    expect(find.text('This backup holds no profiles'), findsOneWidget);
    expect(find.text('Restore 0 profiles?'), findsNothing);
    expect(calls.where((call) => call.method == 'backup.restore'), isEmpty);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  for (final (scope, strategy) in [
    ('profiles', 'Override'),
    ('all', 'Compatible'),
  ]) {
    testWidgets(
      'restore passes $scope/$strategy and a failed restore remains retryable',
      (tester) async {
        final calls = <MethodCall>[];
        var reject = true;
        await _mount(tester, (call) async {
          calls.add(call);
          if (call.method == 'backup.open') return _sample;
          if (call.method == 'backup.restore') {
            if (reject) {
              throw PlatformException(
                code: 'restore',
                message: 'Synthetic restore failed',
              );
            }
            return 1;
          }
          return null;
        }, strategy: strategy);
        for (var attempt = 0; attempt < 2; attempt++) {
          await _tapRow(tester, 'local-restore');
          await tester.tap(
            find.text(
              scope == 'profiles'
                  ? 'Restore profiles only'
                  : 'Restore all data',
            ),
          );
          await tester.pumpAndSettle();
          // Both strategies replace the profile set; they differ only in the
          // route tables (the old copy promised a Compatible merge that never
          // existed).
          expect(
            find.text(
              'All current profiles are replaced by this backup; profiles missing from it will be removed.',
            ),
            findsOneWidget,
          );
          expect(
            find.text(
              strategy == 'Override' ? 'Route tables will also be replaced.' : 'Route tables are kept. Choose Override to also replace them.',
            ),
            findsOneWidget,
          );
          await tester.tap(find.text('Restore').last);
          await tester.pumpAndSettle();
          final args = json(
            calls
                .lastWhere((call) => call.method == 'backup.restore')
                .arguments,
          );
          expect(args['scope'], scope);
          expect(args['strategy'], strategy);
          expect(args['backup'], _sample);
          if (attempt == 0) {
            expect(find.text('Restore complete'), findsNothing);
            expect(find.byType(BackupPage), findsOneWidget);
            reject = false;
          } else {
            expect(find.text('Restore complete'), findsOneWidget);
            await tester.tap(find.text('Close'));
            await tester.pumpAndSettle();
          }
        }
        expect(
          calls.where((call) => call.method == 'backup.restore'),
          hasLength(2),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'WebDAV upload takes bytes from backup.create and uses the Dart transport, not a picker',
    (tester) async {
      final calls = <MethodCall>[];
      final containerBytes = utf8.encode('THRN-synthetic-container');
      final envelope = {
        'format': 2,
        'thr': base64Encode(containerBytes),
        'scope': 'all',
        'profiles': <dynamic>[],
      };
      final uploaded = Completer<void>();
      final fake = FakeWebDavBackup(uploadCompleter: uploaded.future);
      await _mount(
        tester,
        (call) async {
          calls.add(call);
          if (call.method == 'backup.create') return envelope;
          return null;
        },
        account: _account,
        webDavBackup: fake,
      );
      await tester.tap(find.byKey(const ValueKey('remote-backup')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Backup complete'), findsNothing);
      // The scope-derived parts and the native-exported bytes reach the Dart
      // transport; there is no webdav.upload channel and no document.save.
      expect(fake.uploaded, isEmpty); // still awaiting the server
      expect(
        calls.where((call) => call.method == 'backup.create'),
        hasLength(1),
      );
      expect(calls.where((call) => call.method == 'webdav.upload'), isEmpty);
      expect(calls.where((call) => call.method == 'document.save'), isEmpty);
      uploaded.complete();
      await tester.pumpAndSettle();
      expect(fake.uploaded, hasLength(1));
      expect(fake.uploaded.single, containerBytes);
      expect(
        fake.uploadedParts.single,
        containsAll(['profiles', 'routes', 'settings']),
      );
      expect(find.text('Backup complete'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'WebDAV remote restore reads a Dart-decoded container and hands the same envelope to backup.restore',
    (tester) async {
      final calls = <MethodCall>[];
      final container = thrnEncode(
        thrnAndroidMeta(
          parts: const ThrnParts(profiles: true, settings: true),
          appVersion: '4.10.1',
          deviceId: 'device-A',
          deviceName: 'Pixel',
          createdAt: 'Thu Sep 24 03:43:00 2026',
        ),
        {thrnDatabase: utf8.encode('SQLite format 3\u0000')},
      );
      final entry = WebDavBackupEntry(
        file: 'throne_backup_test.thrbackup',
        createdAt: 1,
        size: container.length,
        deviceName: 'Pixel',
        platform: 'android',
        appVersion: '4.10.1',
        parts: const ['profiles'],
        indexed: true,
        thisDevice: false,
      );
      final fake = FakeWebDavBackup(entries: [entry], downloadBytes: container);
      await _mount(
        tester,
        (call) async {
          calls.add(call);
          if (call.method == 'backup.restore') return null;
          return null;
        },
        account: _account,
        webDavBackup: fake,
      );
      await _tapRow(tester, 'remote-restore');
      await tester.pumpAndSettle();
      expect(fake.downloadCount, 1);
      // No webdav.read channel; the read came from the Dart transport.
      expect(calls.where((call) => call.method == 'webdav.read'), isEmpty);
      // A synthetic DB has no profiles table, so the preview count is 0; choose
      // "all" scope, which allows a zero-profile restore to proceed.
      await tester.tap(find.text('Restore all data'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Restore').last);
      await tester.pumpAndSettle();
      final restore = json(
        calls.lastWhere((call) => call.method == 'backup.restore').arguments,
      );
      expect(restore['scope'], 'all');
      // S-07: the envelope names the staged container file; its bytes are the
      // downloaded container, no base64 round trip.
      final staged = File(restore['backup']['thrPath'] as String);
      expect(staged.path, endsWith('.thrbackup'));
      // The restore consumed (deleted) the staged container. Its bytes are
      // checked at the transport/codec layer (backup_webdav_test,
      // backup_store_test); here the contract is the envelope and cleanup.
      expect(staged.existsSync(), isFalse);
      expect(find.text('Restore complete'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('WebDAV remote restore with no backups shows the empty message', (
    tester,
  ) async {
    final fake = FakeWebDavBackup(entries: const []);
    await _mount(
      tester,
      (call) async => null,
      account: _account,
      webDavBackup: fake,
    );
    await _tapRow(tester, 'remote-restore');
    await tester.pumpAndSettle();
    expect(find.text('No remote backup found'), findsOneWidget);
    expect(fake.downloadCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('WebDAV remote restore with a failing transport stays usable', (
    tester,
  ) async {
    final fake = FakeWebDavBackup(listError: const WebDavException('auth'));
    await _mount(
      tester,
      (call) async => null,
      account: _account,
      webDavBackup: fake,
    );
    await _tapRow(tester, 'remote-restore');
    await tester.pumpAndSettle();
    // The error is reported through box.report, but the page survives.
    expect(find.byType(BackupPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'WebDAV form validates its directory URL and preserves edits after failed save and canceled dismissal',
    (tester) async {
      final calls = <MethodCall>[];
      var reject = true;
      await _mount(
        tester,
        (call) async {
          // preferences.set is handled by _mount for the account; this handler sees
          // only non-account methods. The account save is simulated as failing by
          // throwing from the shared mock below (see the reject flag on 'save').
          return null;
        },
        failAccountSave: () => reject,
        recordCalls: calls,
      );
      await tester.tap(find.text('Bind'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(
        find.text('Enter a WebDAV HTTP or HTTPS directory address'),
        findsOneWidget,
      );
      expect(calls.where((call) => call.method == 'webdav.set'), isEmpty);
      // The startup boot marker writes preferences too; this assertion is about
      // the WebDAV form not saving anything before it validates.
      expect(
        calls.where(
          (call) =>
              call.method == 'preferences.set' &&
              (json(call.arguments)['value'] as Map).containsKey(
                'webdavAccount',
              ),
        ),
        isEmpty,
      );
      final fields = find.byType(TextFormField);
      await tester.enterText(
        fields.at(0),
        'https://dav.example.test/directory',
      );
      await tester.enterText(fields.at(1), 'account');
      await tester.enterText(fields.at(2), 'synthetic');
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      // The form shows the inline error and the error-level banner echoes it.
      expect(find.text('Synthetic account save failed'), findsWidgets);
      final formContext = tester.element(find.byType(WebDAVForm));
      final dismissed = SheetDismissScope.of(formContext)!.value!();
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await dismissed;
      expect(find.byType(WebDAVForm), findsOneWidget);
      expect(
        tester.widget<TextFormField>(fields.at(0)).controller!.text,
        'https://dav.example.test/directory',
      );
      reject = false;
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(WebDAVForm), findsNothing);
      // ADR 0005 phase 1: the account saves through preferences.set (webdav.set is
      // gone); the value is one `webdavAccount` object in the document.
      final accountWrite =
          json(
                calls
                    .lastWhere((call) => call.method == 'preferences.set')
                    .arguments,
              )['value']
              as Map<String, dynamic>;
      // S10: the password is the Keystore envelope, not the text the form showed;
      // the form itself keeps showing the plaintext (webdavSet echoes it).
      expect(accountWrite['webdavAccount'], {
        'uri': 'https://dav.example.test/directory',
        'user': 'account',
        'password': 'enc:v1:test:synthetic',
        'fileName': defaultBackupFileName,
      });
      expect(find.text('account'), findsOneWidget);
      // The connectivity probe reads the Dart-owned account and runs the injected
      // checker; there is no webdav.get / webdav.check channel method anymore.
      expect(calls.where((call) => call.method == 'webdav.get'), isEmpty);
      expect(calls.where((call) => call.method == 'webdav.check'), isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'BackupPage renders the ok and missing configuration-document statuses',
    (tester) async {
      await _mount(
        tester,
        (call) async => null,
        documentStatus: () async =>
            const ConfigurationDocumentOk(groups: 1, profiles: 2, bytes: 512),
      );
      expect(find.byKey(const ValueKey('document-status')), findsOneWidget);
      expect(find.textContaining('1 configurations / 2 nodes'), findsOneWidget);
      expect(find.textContaining('512 bytes'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('BackupPage renders the missing configuration-document status', (
    tester,
  ) async {
    await _mount(
      tester,
      (call) async => null,
      documentStatus: () async => const ConfigurationDocumentMissing(),
    );
    expect(
      find.text('profiles.json is missing (not migrated yet)'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('the host view shows the counts and directory the host reads', (
    tester,
  ) async {
    // Diagnostics case: Dart's status says the document has rows, and the host's
    // own view is the only place that can disagree.
    await _mount(
      tester,
      (call) async => null,
      documentStatus: () async =>
          const ConfigurationDocumentOk(groups: 1, profiles: 1),
      kotlinView: () async => {
        'directory': '/data/user/0/com.throneflclash/files/documents',
        'exists': true,
        'groups': 1,
        'profiles': 1,
        'error': '',
      },
    );
    expect(find.byKey(const ValueKey('document-host-view')), findsOneWidget);
    await _scrollTo(tester, 'document-host-view');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('document-host-view')),
        matching: find.textContaining('1 configurations / 1 nodes'),
      ),
      findsOneWidget,
    );
    await _scrollTo(tester, 'document-directory');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('document-directory')),
        matching: find.textContaining('/files/documents'),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'the host view surfaces a parse error the Dart status cannot see',
    (tester) async {
      await _mount(
        tester,
        (call) async => null,
        documentStatus: () async =>
            const ConfigurationDocumentOk(groups: 1, profiles: 1),
        kotlinView: () async => {
          'directory': '/data/user/0/com.throneflclash/files/documents',
          'exists': true,
          'groups': -1,
          'profiles': -1,
          'error':
              'org.json.JSONException: Unterminated object at character 12',
        },
      );
      await _scrollTo(tester, 'document-host-view');
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('document-host-view')),
          matching: find.textContaining('unavailable: org.json.JSONException'),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('the host view distinguishes a missing file from empty rows', (
    tester,
  ) async {
    await _mount(
      tester,
      (call) async => null,
      documentStatus: () async => const ConfigurationDocumentMissing(),
      kotlinView: () async => {
        'directory': '/data/user/0/com.throneflclash/files/documents',
        'exists': false,
        'groups': -1,
        'profiles': -1,
        'error': '',
      },
    );
    await _scrollTo(tester, 'document-host-view');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('document-host-view')),
        matching: find.textContaining(
          'profiles.json is missing (not migrated yet)',
        ),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('an externally opened .thrbackup asks scope and confirmation before any write '
      '(the path main.dart routes intent payloads through)', (tester) async {
    final calls = <MethodCall>[];
    final box = await _mount(tester, (call) async {
      calls.add(call);
      return null;
    }, recordCalls: calls);
    final context = tester.element(find.byType(BackupPage));

    // Dismiss the scope sheet from outside (its option rows have no cancel
    // row; the barrier is what a real tap-outside hits): nothing is written.
    unawaited(restoreBackupFile(context, _sample, box: box));
    await tester.pumpAndSettle();
    expect(find.text('Restore profiles only'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('Restore profiles only'), findsNothing);
    expect(calls.where((call) => call.method == 'backup.restore'), isEmpty);

    // Cancel at the destructive confirmation: still nothing written.
    unawaited(restoreBackupFile(context, _sample, box: box));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore profiles only'));
    await tester.pumpAndSettle();
    expect(find.text('Restore 1 profiles?'), findsOneWidget);
    expect(
      find.text(
        'All current profiles are replaced by this backup; profiles missing from it will be removed.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(calls.where((call) => call.method == 'backup.restore'), isEmpty);

    // Confirming is the only thing that reaches the restore.
    unawaited(restoreBackupFile(context, _sample, box: box));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore profiles only'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restore').last);
    await tester.pumpAndSettle();
    final restore = json(
      calls.lastWhere((call) => call.method == 'backup.restore').arguments,
    );
    expect(restore['backup'], _sample);
    expect(restore['scope'], 'profiles');
    expect(find.text('Restore complete'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  group('S-01/S-02 WebDAV opt-in and restore preview', () {
    Finder formSwitch() => find.descendant(
      of: find.byType(WebDAVForm),
      matching: find.byType(Switch),
    );

    /// Every `webdavAccount` value the form wrote to the preferences document.
    List<Map<String, dynamic>> accountWrites(List<MethodCall> calls) => [
      for (final call in calls)
        if (call.method == 'preferences.set')
          if ((json(call.arguments)['value'] as Map)['webdavAccount']
              case final Map account)
            Map<String, dynamic>.from(account),
    ];

    testWidgets('the cleartext opt-in is off by default and gates an http '
        'account', (tester) async {
      final calls = <MethodCall>[];
      await _mount(tester, (call) async => null, recordCalls: calls);
      await tester.tap(find.text('Bind'));
      await tester.pumpAndSettle();

      // S-01: default off, exactly like the transport policy.
      expect(tester.widget<Switch>(formSwitch()).value, isFalse);

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'http://127.0.0.1:8080/dav');
      await tester.enterText(fields.at(1), 'account');
      await tester.enterText(fields.at(2), 'synthetic');
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();

      // The form shows the transport's own wording, so the two cannot drift.
      expect(
        find.text('Cleartext HTTP needs an explicit local-network opt-in'),
        findsWidgets,
      );
      expect(accountWrites(calls), isEmpty);
    });

    testWidgets('the opt-in saves with the account and shows the risk text', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _mount(tester, (call) async => null, recordCalls: calls);
      await tester.tap(find.text('Bind'));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'http://127.0.0.1:8080/dav');
      await tester.tap(formSwitch());
      await tester.pumpAndSettle();
      // The section hint becomes the cleartext warning while the opt-in is on.
      expect(
        find.textContaining('Cleartext HTTP is only for a WebDAV server'),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();
      expect(find.byType(WebDAVForm), findsNothing);
      final written = accountWrites(calls).last;
      expect(written['uri'], 'http://127.0.0.1:8080/dav');
      expect(written['allowCleartext'], isTrue);
    });

    testWidgets('a public http host is refused even with the opt-in on', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      await _mount(tester, (call) async => null, recordCalls: calls);
      await tester.tap(find.text('Bind'));
      await tester.pumpAndSettle();

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'http://dav.example.test/dav');
      await tester.tap(formSwitch());
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Save'));
      await tester.pumpAndSettle();

      // The opt-in lifts the loopback/private rule only; a public cleartext
      // host stays refused.
      expect(
        find.text(
          'Cleartext HTTP is only allowed for loopback or private network hosts',
        ),
        findsWidgets,
      );
      expect(accountWrites(calls), isEmpty);
    });

    test('the restore preview names the sensitive settings and device-local '
        'keys', () async {
      final container = thrnEncode(
        {
          'parts': <String, Object?>{'profiles': true, 'settings': true},
          'flrone_ui': <String, Object?>{
            'preferences': <String, Object?>{
              'webdavAccount': 'enc:v1:x',
              'kernel_applied_options': 'secret',
              'theme': 'dark',
            },
          },
        },
        {thrnDatabase: utf8.encode('SQLite format 3\u0000')},
      );
      final kept = await restoreKeptKeys({'thr': base64Encode(container)});
      expect(
        kept.settings,
        containsAll(<String>[
          'allowLan',
          'inboundAuth',
          'serviceMode',
          'core_box_api_secret',
        ]),
      );
      expect(
        kept.deviceLocal,
        containsAll(<String>['webdavAccount', 'kernel_applied_options']),
      );
      expect(
        kept.deviceLocal,
        isNot(contains('theme')),
        reason: 'a user preference the restore does take is not "kept"',
      );

      // A container this build cannot read still reports the static policy and
      // never throws: the dialog is not a second decoder.
      final broken = await restoreKeptKeys({
        'thr': base64Encode(utf8.encode('not a container')),
      });
      expect(broken.settings, isNotEmpty);
      expect(broken.deviceLocal, isEmpty);

      // S-07: the same preview over a staged container file (no base64 member
      // and no entry buffering) must name exactly the same kept keys.
      final dir = await Directory.systemTemp.createTemp('thrn-kept-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final staged = File('${dir.path}/container.thrbackup')
        ..writeAsBytesSync(container, flush: true);
      final stagedKept = await restoreKeptKeys({'thrPath': staged.path});
      expect(stagedKept.deviceLocal, kept.deviceLocal);
      expect(stagedKept.settings, kept.settings);
    });

    testWidgets('the confirmation previews the kept keys and the result '
        'dialog lists the warnings', (tester) async {
      final container = thrnEncode(
        {
          'parts': <String, Object?>{'profiles': true, 'settings': true},
          'flrone_ui': <String, Object?>{
            'preferences': <String, Object?>{'webdavAccount': 'enc:v1:x'},
          },
        },
        {thrnDatabase: utf8.encode('SQLite format 3\u0000')},
      );
      final entry = WebDavBackupEntry(
        file: 'throne_backup_test.thrbackup',
        createdAt: 1,
        size: container.length,
        deviceName: 'Pixel',
        platform: 'android',
        appVersion: '4.10.1',
        parts: const ['profiles'],
        indexed: true,
        thisDevice: false,
      );
      final fake = FakeWebDavBackup(entries: [entry], downloadBytes: container);
      await _mount(
        tester,
        (call) async => null,
        account: _account,
        webDavBackup: fake,
        restoreWarnings: const [
          'This device kept its own values for the security-sensitive settings '
              'allowLan.',
        ],
      );

      await _tapRow(tester, 'remote-restore');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore all data'));
      await tester.pumpAndSettle();

      // S-02/D-05: before the write, name what the restore refuses to take.
      expect(find.textContaining('keep this device'), findsOneWidget);
      expect(
        find.textContaining('allowLan, core_box_api_secret'),
        findsOneWidget,
      );
      expect(find.textContaining('webdavAccount'), findsOneWidget);

      await tester.tap(find.text('Restore').last);
      await tester.pumpAndSettle();

      // …and the result dialog reports them instead of a bare "Restore
      // complete".
      expect(find.text('Restore complete'), findsOneWidget);
      expect(
        find.textContaining('security-sensitive settings allowLan'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
