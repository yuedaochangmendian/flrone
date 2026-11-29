// The Dart half of the in-app update loop: streaming download, on-the-fly SHA-256,
// refusal on mismatch, and the gate that keeps `updates.install` behind verification.

import 'dart:io';
import 'dart:typed_data';

import 'package:flrone/services/backup_store.dart' show ThrnSha256;
import 'package:flrone/services/update_download.dart';
import 'package:flutter_test/flutter_test.dart';

String _shaHex(List<int> bytes) {
  final digest = ThrnSha256()..update(bytes);
  return digest
      .finalize()
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
}

/// An in-process asset server (the same pattern the WebDAV backup tests use):
/// serves [body] in three-byte chunks so the streaming loop actually runs.
class _AssetServer {
  HttpServer? _server;
  int requests = 0;
  late List<int> body;
  int status = 200;

  Future<void> start(List<int> bytes) async {
    body = bytes;
    final server = _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    server.listen((request) {
      requests++;
      request.response.statusCode = status;
      if (status == 200) {
        request.response.contentLength = body.length;
        for (var i = 0; i < body.length; i += 3) {
          final end = i + 3 > body.length ? body.length : i + 3;
          request.response.add(body.sublist(i, end));
        }
      }
      request.response.close();
    });
  }

  String get url => 'http://127.0.0.1:${_server!.port}/asset.apk';

  Future<void> stop() => _server?.close(force: true) ?? Future.value();
}

void main() {
  late Directory updateDir;
  late _AssetServer server;

  setUp(() async {
    updateDir = await Directory.systemTemp.createTemp('flrone_update_test');
    server = _AssetServer();
  });

  tearDown(() async {
    await server.stop();
    await updateDir.delete(recursive: true);
  });

  test('verified download installs: file matches, install runs after verify', () async {
    final payload = Uint8List.fromList(List.filled(97, 0x5A));
    final sha = _shaHex(payload);
    await server.start(payload);

    final progress = <List<int>>[];
    final installPaths = <String>[];
    final file = await downloadAndInstallUpdate(
      url: server.url,
      sha256: sha,
      size: payload.length,
      fileName: 'Flrone-2.0-arm64-v8a.apk',
      updateDir: updateDir,
      install: (path) async => installPaths.add(path),
      onProgress: (done, total) => progress.add([done, total]),
    );

    // The bytes landed under the manifest's name and survived round-trip.
    expect(
      file.path,
      '${updateDir.path}${Platform.pathSeparator}Flrone-2.0-arm64-v8a.apk',
    );
    expect(await file.readAsBytes(), payload);
    // The installer is a strictly post-verification step, on the verified path.
    expect(installPaths, [file.path]);
    // Progress ends with the full size and never moves backwards.
    expect(progress, isNotEmpty);
    expect(progress.last, [payload.length, payload.length]);
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i][0], greaterThanOrEqualTo(progress[i - 1][0]));
    }
    // The part file is gone once the verified file is in place.
    expect(
      updateDir.listSync().whereType<File>().where(
        (file) => file.path.endsWith('.part'),
      ),
      isEmpty,
    );
  });

  test('checksum mismatch refuses: no install, part file removed', () async {
    final payload = Uint8List.fromList(List.filled(64, 0x11));
    await server.start(payload);

    final installPaths = <String>[];
    await expectLater(
      downloadAndInstallUpdate(
        url: server.url,
        sha256: '00${_shaHex(payload).substring(2)}',
        size: payload.length,
        fileName: 'Flrone-2.0-arm64-v8a.apk',
        updateDir: updateDir,
        install: (path) async => installPaths.add(path),
      ),
      throwsA(isA<UpdateChecksumException>()),
    );
    expect(installPaths, isEmpty);
    // Neither the part file nor an unverified final file may survive a refusal.
    expect(updateDir.listSync().whereType<File>(), isEmpty);
  });

  test('wrong size refuses before the digest is even considered', () async {
    final payload = Uint8List.fromList(List.filled(64, 0x22));
    await server.start(payload);

    final installPaths = <String>[];
    await expectLater(
      downloadAndInstallUpdate(
        url: server.url,
        sha256: _shaHex(payload),
        size: payload.length - 1,
        fileName: 'a.apk',
        updateDir: updateDir,
        install: (path) async => installPaths.add(path),
      ),
      throwsA(
        isA<UpdateDownloadException>().having(
          (error) => error.message,
          'message',
          'The download does not have the expected size.',
        ),
      ),
    );
    expect(installPaths, isEmpty);
    expect(updateDir.listSync().whereType<File>(), isEmpty);
  });

  test('missing asset (no manifest entry) throws before any request', () async {
    await server.start([0x00]);
    await expectLater(
      UpdateDownloader().download(
        url: server.url,
        sha256: '',
        size: 0,
        fileName: 'a.apk',
        updateDir: updateDir,
      ),
      throwsA(isA<UpdateMissingAssetException>()),
    );
    expect(server.requests, 0);
    // The no-URL guard counts as missing too.
    await expectLater(
      UpdateDownloader().download(
        url: '',
        sha256: _shaHex([1]),
        size: 1,
        fileName: 'a.apk',
        updateDir: updateDir,
      ),
      throwsA(isA<UpdateMissingAssetException>()),
    );
    expect(server.requests, 0);
  });

  test('an HTTP error surfaces the host, not the URL or path', () async {
    await server.start([0x00]);
    server.status = 404;
    await expectLater(
      UpdateDownloader().download(
        url: server.url,
        sha256: _shaHex([0]),
        size: 1,
        fileName: 'a.apk',
        updateDir: updateDir,
      ),
      throwsA(
        isA<UpdateDownloadException>()
            .having((error) => error.message, 'message', contains('127.0.0.1'))
            .having(
              (error) => error.message,
              'message',
              isNot(contains('/asset.apk')),
            ),
      ),
    );
    expect(updateDir.listSync().whereType<File>(), isEmpty);
  });
}
