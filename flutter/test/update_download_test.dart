// The Dart half of the in-app update loop: streaming download, on-the-fly SHA-256,
// refusal on mismatch, HTTP-range resume after a transport break, and the gate that
// keeps `updates.install` behind verification.

import 'dart:async';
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

/// A scriptable in-process asset server (the same pattern the WebDAV backup tests use):
/// serves [body] in three-byte chunks so the streaming loop actually runs, and records
/// every request's headers so the tests can assert what the resume logic actually sent.
class _AssetServer {
  _AssetServer(this.body);

  final List<int> body;

  HttpServer? _server;
  int requests = 0;

  /// Headers of every request received, oldest first.
  final requestHeaders = <HttpHeaders>[];

  /// Status code of every response sent (or attempted), oldest first.
  final responseStatuses = <int>[];

  /// Overrides the status code for the next request (null = decided per stance).
  final nextStatus = <int>[];

  /// When set, the next request is answered with a hard socket drop (no response at
  /// all) after [dropAfterBytes] body bytes — simulating a mid-stream transport break.
  bool dropNext = false;
  int dropAfterBytes = 0;

  /// Content-Length the drop response advertises (null = the honest remainder). A
  /// lying length makes the client see a mid-body connection loss even after every
  /// body byte has arrived — the "complete-length but never verified" part shape.
  int? dropAdvertisedLength;

  /// ETag sent with 200/206 responses (null = no ETag header at all).
  String? etag;

  /// Range the next 206 claim starts at; null = honor the request's Range header.
  int? forcedRangeStart;

  Future<void> start() async {
    final server = _server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    server.listen((request) async {
      requests++;
      requestHeaders.add(request.headers);
      final rangeHeader = request.headers.value('Range');
      final match = rangeHeader == null
          ? null
          : RegExp(r'^bytes=(\d+)-').firstMatch(rangeHeader);

      if (dropNext) {
        dropNext = false;
        // The shape of a mid-stream transport break: a well-formed response head with
        // an honest Content-Length, a few body bytes, then the wire is cut. Setting
        // contentLength before detachSocket commits that head; detaching first would
        // emit a chunked head and the raw bytes after it would parse as garbage.
        final start = match?.group(1) != null ? int.parse(match!.group(1)!) : 0;
        final remaining = body.length - start;
        final response = request.response
          ..statusCode = 200
          ..contentLength = dropAdvertisedLength ?? remaining;
        if (etag != null) response.headers.set('ETag', etag!);
        final socket = await response.detachSocket();
        var sent = 0;
        for (
          var i = start;
          i < body.length && sent < dropAfterBytes;
          i += 3, sent += 3
        ) {
          socket.add(
            body.sublist(i, i + 3 > body.length ? body.length : i + 3),
          );
        }
        await socket.flush();
        socket.destroy();
        return;
      }

      // Status overrides only apply to answered requests, not to dropped ones.
      final status = nextStatus.isNotEmpty ? nextStatus.removeAt(0) : null;
      final effectiveStatus =
          status ?? ((match != null && startUsable(match)) ? 206 : 200);
      responseStatuses.add(effectiveStatus);
      final response = request.response;
      if (effectiveStatus == 206) {
        final start = forcedRangeStart ?? int.parse(match!.group(1)!);
        response.statusCode = 206;
        response.headers.set(
          'Content-Range',
          'bytes $start-${body.length - 1}/${body.length}',
        );
        response.contentLength = body.length - start;
        if (etag != null) response.headers.set('ETag', etag!);
        await response.addStream(
          Stream.fromIterable([
            for (var i = start; i < body.length; i += 3)
              body.sublist(i, i + 3 > body.length ? body.length : i + 3),
          ]),
        );
        await response.close();
        return;
      }
      response.statusCode = effectiveStatus;
      if (effectiveStatus == 200) {
        response.contentLength = body.length;
        if (etag != null) response.headers.set('ETag', etag!);
        await response.addStream(
          Stream.fromIterable([
            for (var i = 0; i < body.length; i += 3)
              body.sublist(i, i + 3 > body.length ? body.length : i + 3),
          ]),
        );
      }
      await response.close();
    });
  }

  // A forced start outside the resource still counts as "usable" for the forced-start
  // scenario; honored only when the client actually sent a range.
  bool startUsable(RegExpMatch match) => true;

  String get url => 'http://127.0.0.1:${_server!.port}/asset.apk';

  String get host => '127.0.0.1:${_server!.port}';

  /// The Range header of the request [index] (0-based), or null.
  String? rangeOf(int index) => requestHeaders[index].value('Range');

  String? ifRangeOf(int index) => requestHeaders[index].value('If-Range');

  Future<void> stop() => _server?.close(force: true) ?? Future.value();
}

/// The path of the sidecar for a download of [fileName] into [updateDir].
File sidecarOf(Directory updateDir, String fileName) =>
    File('${updateDir.path}${Platform.pathSeparator}$fileName.part.json');

File partOf(Directory updateDir, String fileName) =>
    File('${updateDir.path}${Platform.pathSeparator}$fileName.part');

/// The update directory's regular files, as path strings (File instances do not
/// compare equal by path).
List<String> fileNamesIn(Directory updateDir) =>
    updateDir.listSync().whereType<File>().map((file) => file.path).toList();

void main() {
  late Directory updateDir;

  setUp(() async {
    updateDir = await Directory.systemTemp.createTemp('flrone_update_test');
  });

  tearDown(() async {
    await updateDir.delete(recursive: true);
  });

  group('plain download (no resume)', () {
    test(
      'verified download installs: file matches, install runs after verify',
      () async {
        final payload = Uint8List.fromList(List.filled(97, 0x5A));
        final server = _AssetServer(payload);
        await server.start();

        final progress = <List<int>>[];
        final installPaths = <String>[];
        final file = await downloadAndInstallUpdate(
          url: server.url,
          sha256: _shaHex(payload),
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
        // Neither the part file nor the sidecar survive a finished download.
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test(
      'checksum mismatch refuses: no install, part and sidecar removed',
      () async {
        final payload = Uint8List.fromList(List.filled(64, 0x11));
        final server = _AssetServer(payload);
        await server.start();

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
        expect(fileNamesIn(updateDir), isEmpty);
        await server.stop();
      },
    );

    test('wrong size refuses before the digest is even considered', () async {
      final payload = Uint8List.fromList(List.filled(64, 0x22));
      final server = _AssetServer(payload);
      await server.start();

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
      expect(fileNamesIn(updateDir), isEmpty);
      await server.stop();
    });

    test(
      'missing asset (no manifest entry) throws before any request',
      () async {
        final server = _AssetServer([0x00]);
        await server.start();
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
        await server.stop();
      },
    );

    test('a manifest name that is not already plain is refused, not renamed', () async {
      // SEC-2: `_safeName` used to rewrite '/'/'\\'/'..' to a space and trim,
      // which downloaded the APK under a name the host's
      // `UpdateManager.safeAssetName` (Kotlin) never accepted. It refuses them
      // now, so both halves reject the same names and no request is made.
      final payload = [0x00];
      final server = _AssetServer(payload);
      await server.start();
      for (final name in <String>[
        'sub/x.apk', // '/'
        r'sub\x.apk', // '\'
        'a..b.apk', // embedded ".."
        ' a.apk', // leading whitespace (trim would change it)
        'a.apk ', // trailing whitespace
        '.', // stays '.', not a file name to write
        '..', // trims to nothing
        '', // empty
        'x\u0000.apk', // NUL: File would throw on it
      ]) {
        await expectLater(
          UpdateDownloader().download(
            url: server.url,
            sha256: _shaHex(payload),
            size: payload.length,
            fileName: name,
            updateDir: updateDir,
          ),
          throwsA(isA<UpdateMissingAssetException>()),
          reason: 'accepted a name the host half refuses: $name',
        );
      }
      // Nothing was requested and nothing was written.
      expect(server.requests, 0);
      expect(fileNamesIn(updateDir), isEmpty);
      await server.stop();
    });

    test('an HTTP error surfaces the host, not the URL or path', () async {
      final payload = [0x00];
      final server = _AssetServer(payload);
      await server.start();
      server.nextStatus.add(404);
      await expectLater(
        UpdateDownloader().download(
          url: server.url,
          sha256: _shaHex(payload),
          size: 1,
          fileName: 'a.apk',
          updateDir: updateDir,
        ),
        throwsA(
          isA<UpdateDownloadException>()
              .having(
                (error) => error.message,
                'message',
                contains('127.0.0.1'),
              )
              .having(
                (error) => error.message,
                'message',
                isNot(contains('/asset.apk')),
              ),
        ),
      );
      expect(fileNamesIn(updateDir), isEmpty);
      await server.stop();
    });
  });

  group('resume', () {
    test(
      'transport break keeps the part; second attempt sends Range and finishes',
      () async {
        final payload = Uint8List.fromList(List.generate(120, (i) => i & 0xFF));
        final server = _AssetServer(payload);
        await server.start();

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        // First attempt: the server rips the socket out after 30 bytes — a transport
        // failure, not a refusal — so the call throws but the part survives.
        server.dropNext = true;
        server.dropAfterBytes = 30;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );
        final part = partOf(updateDir, 'a.apk');
        final sidecar = sidecarOf(updateDir, 'a.apk');
        expect(await part.exists(), isTrue);
        expect(await part.length(), 30);
        expect(await sidecar.exists(), isTrue);

        // Second attempt: resumes from byte 30 and completes; the final bytes are exact.
        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        // The resume request carried the offset; the finished directory keeps no part
        // file and no sidecar.
        expect(server.rangeOf(1), 'bytes=30-');
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test(
      'resume with a known ETag sends If-Range and continues from the offset',
      () async {
        final payload = Uint8List.fromList(
          List.generate(90, (i) => 0x40 + (i % 26)),
        );
        final server = _AssetServer(payload);
        await server.start();
        server.etag = '"asset-v1"';

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        server.dropNext = true;
        server.dropAfterBytes = 24;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );
        expect(await partOf(updateDir, 'a.apk').length(), 24);

        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        // The guarded resume: Range plus If-Range both present on the second request.
        expect(server.rangeOf(1), 'bytes=24-');
        expect(server.ifRangeOf(1), '"asset-v1"');
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test(
      'a server that ignores Range (200) truncates the part and restarts',
      () async {
        final payload = Uint8List.fromList(List.generate(80, (i) => i + 1));
        final server = _AssetServer(payload);
        await server.start();
        // The server never honors ranges: even with a Range header it answers 200 with
        // the full body.
        server.nextStatus.add(200);

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        server.dropNext = true;
        server.dropAfterBytes = 20;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );
        // The break lands somewhere within the first ~21 bytes (three-byte chunks); the
        // exact offset only matters for the Range header asserted below.
        final brokenLength = await partOf(updateDir, 'a.apk').length();
        expect(brokenLength, inInclusiveRange(18, 21));

        // Seed the part with junk instead of the real prefix — same length, wrong bytes.
        // The 200-stance truncation must wipe this junk: if the stale prefix were kept,
        // the assembled file could not match the manifest.
        await partOf(
          updateDir,
          'a.apk',
        ).writeAsBytes(List.filled(brokenLength, 0xEE), flush: true);

        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        expect(server.rangeOf(1), 'bytes=$brokenLength-');
        // Even with a Range header the answer was the uncut 200 body. (Only the second
        // request was answered; the first was the dropped one.)
        expect(server.responseStatuses, [200]);
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test('416 drops the part and the retry starts from zero', () async {
      final payload = Uint8List.fromList(List.generate(72, (i) => i * 2));
      final server = _AssetServer(payload);
      await server.start();

      final downloader = UpdateDownloader();
      final arguments = (
        url: server.url,
        sha256: _shaHex(payload),
        size: payload.length,
        fileName: 'a.apk',
      );

      server.dropNext = true;
      server.dropAfterBytes = 18;
      await expectLater(
        downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        ),
        throwsA(isA<IOException>()),
      );
      expect(await partOf(updateDir, 'a.apk').exists(), isTrue);

      // The server rejects the range with 416.
      server.nextStatus.add(416);
      final file = await downloader.download(
        url: arguments.url,
        sha256: arguments.sha256,
        size: arguments.size,
        fileName: arguments.fileName,
        updateDir: updateDir,
      );
      expect(await file.readAsBytes(), payload);
      expect(server.rangeOf(1), 'bytes=18-');
      // The recovery request went out without a Range header.
      expect(server.rangeOf(2), isNull);
      expect(fileNamesIn(updateDir), [file.path]);
      await server.stop();
    });

    test(
      'a mismatched Content-Range start drops the part and restarts',
      () async {
        final payload = Uint8List.fromList(List.generate(66, (i) => 0xFF - i));
        final server = _AssetServer(payload);
        await server.start();

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        server.dropNext = true;
        server.dropAfterBytes = 15;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );
        expect(await partOf(updateDir, 'a.apk').length(), 15);

        // The server claims a start that does not match the stored offset.
        server.forcedRangeStart = 7;
        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        expect(server.rangeOf(1), 'bytes=15-');
        expect(server.rangeOf(2), isNull);
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test(
      'a sidecar for a different URL restarts instead of resuming',
      () async {
        final payload = Uint8List.fromList(List.generate(60, (i) => i + 3));
        final server = _AssetServer(payload);
        await server.start();

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        server.dropNext = true;
        server.dropAfterBytes = 12;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );
        expect(await partOf(updateDir, 'a.apk').length(), 12);

        // Retarget the sidecar to a different URL: the pair no longer describes this
        // download, so the attempt must start clean (no Range header sent).
        final sidecar = sidecarOf(updateDir, 'a.apk');
        final json = await sidecar.readAsString();
        await sidecar.writeAsString(
          json.replaceFirst(server.host, 'other-host.example'),
        );

        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        expect(server.rangeOf(1), isNull);
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test(
      'cancel during a resumed download removes the part, like any refusal',
      () async {
        final payload = Uint8List.fromList(List.generate(600, (i) => i & 0xFF));
        final server = _AssetServer(payload);
        await server.start();

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        server.dropNext = true;
        server.dropAfterBytes = 10;
        await expectLater(
          downloader.download(
            url: arguments.url,
            sha256: arguments.sha256,
            size: arguments.size,
            fileName: arguments.fileName,
            updateDir: updateDir,
          ),
          throwsA(isA<IOException>()),
        );

        // Cancel before the retry starts streaming: the download must abort at a chunk
        // boundary and clean up, never leave a part behind.
        server.dropNext = false;
        final outcome = downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        downloader.cancel();
        await expectLater(outcome, throwsA(isA<UpdateCancelledException>()));
        expect(fileNamesIn(updateDir), isEmpty);
        await server.stop();
      },
    );

    test(
      'a part that is already the full expected size is not resumed',
      () async {
        final payload = Uint8List.fromList(
          List.generate(50, (i) => 9 * (i % 7)),
        );
        final server = _AssetServer(payload);
        await server.start();

        final downloader = UpdateDownloader();
        final arguments = (
          url: server.url,
          sha256: _shaHex(payload),
          size: payload.length,
          fileName: 'a.apk',
        );

        // Plant the shape a killed process leaves behind when it died right after the
        // last byte was appended but before verification: a complete-length part with a
        // matching sidecar. Resume must refuse it and start clean — there is no range
        // left to request, and the bytes were never checksummed.
        await partOf(updateDir, 'a.apk').writeAsBytes(payload, flush: true);
        await sidecarOf(updateDir, 'a.apk').writeAsString(
          '{"url": "${arguments.url}", "sha256": "${arguments.sha256}", '
          '"size": ${payload.length}}',
          flush: true,
        );

        final file = await downloader.download(
          url: arguments.url,
          sha256: arguments.sha256,
          size: arguments.size,
          fileName: arguments.fileName,
          updateDir: updateDir,
        );
        expect(await file.readAsBytes(), payload);
        expect(server.requests, 1);
        expect(server.rangeOf(0), isNull);
        expect(fileNamesIn(updateDir), [file.path]);
        await server.stop();
      },
    );

    test('cancel before a transport break still removes the part', () async {
      final payload = Uint8List.fromList(List.generate(40, (i) => i + 1));
      final server = _AssetServer(payload);
      await server.start();
      server.dropNext = true;
      server.dropAfterBytes = 0;

      final downloader = UpdateDownloader();
      final outcome = downloader.download(
        url: server.url,
        sha256: _shaHex(payload),
        size: payload.length,
        fileName: 'a.apk',
        updateDir: updateDir,
      );
      // The wire fails before any chunk reaches the client, so the failure is an
      // IOException rather than UpdateCancelledException; the cancel flag must still
      // veto the resume cache instead of leaving the pair behind.
      downloader.cancel();
      await expectLater(outcome, throwsA(isA<IOException>()));
      expect(fileNamesIn(updateDir), isEmpty);
      await server.stop();
    });
  });
}
