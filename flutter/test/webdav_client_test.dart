import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flrone/services/webdav_client.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tiny in-process WebDAV fake. It records request methods/paths so the test
/// can assert the PROPFIND/MKCOL semantics, and lets each test decide how to
/// answer by returning a status code (or holding the connection for timeouts).
class _FakeDav {
  final List<String> methods = <String>[];
  final List<String> paths = <String>[];
  HttpServer? _server;
  late final Future<void> Function(HttpRequest) _respond;

  Future<void> start(Future<void> Function(HttpRequest) respond) async {
    _respond = respond;
    _server ??= await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen((request) {
      methods.add(request.method);
      paths.add(request.uri.path);
      unawaited(_respond(request));
    });
  }

  String get url => 'http://127.0.0.1:${_server!.port}';
  int get port => _server!.port;

  Future<void> stop() => _server?.close(force: true) ?? Future.value();
}

void main() {
  _FakeDav? dav;

  setUp(() async {
    dav = _FakeDav();
  });

  tearDown(() async {
    await dav?.stop();
  });

  WebDavClient client({
    Duration requestTimeout = const Duration(seconds: 2),
    int? downloadBytesLimit,
    int? documentBytesLimit,
  }) => WebDavClient(
    uri: dav!.url,
    user: 'u',
    password: 'p',
    directory: 'Backups',
    requestTimeout: requestTimeout,
    // The fake is loopback http: the transport policy opt-in is explicit.
    allowCleartext: true,
    downloadBytesLimit: downloadBytesLimit,
    documentBytesLimit: documentBytesLimit,
  );

  test(
    'check: PROPFIND 2xx means connected, with Basic auth and Depth 0',
    () async {
      String? authorization;
      String? depth;
      await dav!.start((request) async {
        authorization = request.headers.value(HttpHeaders.authorizationHeader);
        depth = request.headers.value('Depth');
        request.response.statusCode = HttpStatus.multiStatus;
        await request.response.close();
      });

      expect(await client().check(), isTrue);
      expect(dav!.methods, ['PROPFIND']);
      expect(dav!.paths, ['/Backups/']);
      expect(depth, '0');
      expect(authorization, 'Basic ${base64Encode(utf8.encode('u:p'))}');
    },
  );

  test('check: 404 then MKCOL creates each segment and succeeds', () async {
    var propfindSeen = false;
    await dav!.start((request) async {
      if (request.method == 'PROPFIND') {
        propfindSeen = true;
        request.response.statusCode = HttpStatus.notFound;
      } else if (request.method == 'MKCOL') {
        request.response.statusCode = HttpStatus.created;
      } else {
        request.response.statusCode = HttpStatus.ok;
      }
      await request.response.close();
    });

    expect(await client().check(), isTrue);
    expect(propfindSeen, isTrue);
    expect(dav!.methods, contains('MKCOL'));
  });

  test('check: 401 raises a typed WebDavException', () async {
    await dav!.start((request) async {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
    });

    expect(
      () => client().check(),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.statusCode,
          'statusCode',
          HttpStatus.unauthorized,
        ),
      ),
    );
  });

  test('check: a stalled server times out instead of hanging', () async {
    // Hold the PROPFIND open: never complete the response so the client's own
    // timeout is the only thing that can end it.
    await dav!.start((request) async {
      // Intentionally no response.close().
    });

    expect(
      () => client(requestTimeout: const Duration(milliseconds: 200)).check(),
      throwsA(isA<WebDavException>()),
    );
  });

  test(
    'downloadToFile: missing remote file throws before touching the target',
    () async {
      final temp = await Directory.systemTemp.createTemp('webdav-test-');
      addTearDown(() => temp.delete(recursive: true));
      await dav!.start((request) async {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      });

      final target = File('${temp.path}/backup.bin');
      expect(
        () => client().downloadToFile('missing.thrbackup', target),
        throwsA(
          isA<WebDavException>().having((e) => e.statusCode, 'statusCode', 404),
        ),
      );
      expect(await target.exists(), isFalse);
    },
  );

  test('downloadToFile: bytes are written to a nested temp path', () async {
    final temp = await Directory.systemTemp.createTemp('webdav-test-');
    addTearDown(() => temp.delete(recursive: true));
    final payload = utf8.encode('THRN-synthetic-bytes');
    await dav!.start((request) async {
      request.response.add(payload);
      await request.response.close();
    });

    final target = File('${temp.path}/nested/backup.bin');
    final written = await client().downloadToFile('b.thrbackup', target);
    expect(await written.readAsBytes(), payload);
    expect(dav!.methods, ['GET']);
    expect(dav!.paths, ['/Backups/b.thrbackup']);
  });

  // ------------------------------------------------------------------ S-07 caps
  //
  // The download cap is the OOM bound for the whole WebDAV restore: the bytes are
  // buffered here and then held twice more (THRN decode + the base64 `thr` member
  // handed to Kotlin). These tests drive the refusal with a kilobyte-sized cap so
  // they do not stream the production limit.

  test('S-07: the default caps are the host container ceiling and a document bound', () {
    // Aligned with FlroneImports.MAX_BACKUP_BYTES (64 MiB): a container above it can
    // never be restored, so it must not be downloaded either.
    expect(WebDavClient.maxDownloadBytes, 64 << 20);
    expect(WebDavClient.maxDocumentBytes, 16 << 20);
    expect(
      WebDavClient.maxDownloadBytes,
      greaterThan(WebDavClient.maxDocumentBytes),
    );
  });

  test(
    'S-07: downloadBytes refuses a chunked body over the cap mid-stream',
    () async {
      await dav!.start((request) async {
        // No content-length: the response is chunked, so only the streaming counter
        // can stop it. The client may drop the connection mid-write.
        try {
          for (var i = 0; i < 8; i++) {
            request.response.add(List<int>.filled(512, 7));
            await request.response.flush();
          }
          await request.response.close();
        } catch (_) {
          // expected once the client refuses
        }
      });

      await expectLater(
        client(downloadBytesLimit: 1024).downloadBytes('big.thrbackup'),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.message,
            'message',
            contains('too large'),
          ),
        ),
      );
    },
  );

  test(
    'S-07: a declared content-length over the cap is refused before reading',
    () async {
      await dav!.start((request) async {
        try {
          request.response.contentLength = 4096;
          request.response.add(List<int>.filled(4096, 0));
          await request.response.close();
        } catch (_) {
          // expected: the client drains and hangs up
        }
      });

      await expectLater(
        client(downloadBytesLimit: 1024).downloadBytes('big.thrbackup'),
        throwsA(isA<WebDavException>()),
      );
    },
  );

  test('S-07: downloadToFile refuses over-cap bytes and leaves no partial file', () async {
    final temp = await Directory.systemTemp.createTemp('webdav-test-');
    addTearDown(() => temp.delete(recursive: true));
    await dav!.start((request) async {
      try {
        for (var i = 0; i < 8; i++) {
          request.response.add(List<int>.filled(512, 9));
          await request.response.flush();
        }
        await request.response.close();
      } catch (_) {
        // expected once the client refuses
      }
    });

    final target = File('${temp.path}/partial.thrbackup');
    await expectLater(
      client(downloadBytesLimit: 1024).downloadToFile('big.thrbackup', target),
      throwsA(isA<WebDavException>()),
    );
    // A half-written container on disk would only be found by the restore edge
    // that tries to decode it.
    expect(await target.exists(), isFalse);
  });

  test('S-07: downloadToFile streams a multi-chunk body intact', () async {
    final temp = await Directory.systemTemp.createTemp('webdav-test-');
    addTearDown(() => temp.delete(recursive: true));
    final payload = List<int>.generate(4096, (index) => index % 251);
    await dav!.start((request) async {
      for (var offset = 0; offset < payload.length; offset += 512) {
        request.response.add(
          payload.sublist(offset, math.min(offset + 512, payload.length)),
        );
        await request.response.flush();
      }
      await request.response.close();
    });

    final target = File('${temp.path}/streamed.thrbackup');
    await client().downloadToFile('b.thrbackup', target);
    expect(await target.readAsBytes(), payload);
  });

  test('S-07: send refuses an over-cap document body', () async {
    await dav!.start((request) async {
      try {
        request.response.add(List<int>.filled(4096, 1));
        await request.response.flush();
        await request.response.close();
      } catch (_) {
        // expected once the client refuses
      }
    });

    await expectLater(
      client(documentBytesLimit: 1024).send('GET', 'throne_backups.json'),
      throwsA(isA<WebDavException>()),
    );
  });

  test('S-07: propfindFolder refuses an over-cap listing', () async {
    await dav!.start((request) async {
      try {
        request.response.statusCode = HttpStatus.multiStatus;
        request.response.add(List<int>.filled(4096, 1));
        await request.response.flush();
        await request.response.close();
      } catch (_) {
        // expected once the client refuses
      }
    });

    await expectLater(
      client(documentBytesLimit: 1024).propfindFolder(1),
      throwsA(isA<WebDavException>()),
    );
  });

  test(
    'uploadFromFile: a missing local file throws without any HTTP request',
    () async {
      await dav!.start((request) async {
        request.response.statusCode = HttpStatus.ok;
        await request.response.close();
      });

      expect(
        () => client().uploadFromFile('b.thrbackup', File('/no/such/file')),
        throwsA(isA<WebDavException>()),
      );
      expect(dav!.methods, isEmpty);
    },
  );

  test('uploadBytes: PUT carries the bytes and requires 2xx', () async {
    final received = <int>[];
    await dav!.start((request) async {
      await request.listen(received.addAll).asFuture<void>();
      request.response.statusCode = HttpStatus.created;
      await request.response.close();
    });

    await client().uploadBytes('b.thrbackup', utf8.encode('container'));
    expect(dav!.methods, ['PUT']);
    expect(utf8.decode(received), 'container');
  });

  test(
    'defaultWebDavCheck: null account and auth failure answer false',
    () async {
      expect(await defaultWebDavCheck(null), isFalse);
      expect(await defaultWebDavCheck(<String, dynamic>{}), isFalse);

      await dav!.start((request) async {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
      });
      final account = <String, dynamic>{
        'uri': dav!.url,
        'user': 'u',
        'password': 'p',
        'fileName': 'Backups',
      };
      expect(await defaultWebDavCheck(account), isFalse);
    },
  );

  test('WebDavClient: an invalid URI is rejected up front', () {
    expect(
      () => WebDavClient(uri: 'ftp://example.test'),
      throwsA(isA<WebDavException>()),
    );
  });

  test('WebDavClient: cleartext policy defaults to HTTPS-only', () async {
    // Loopback http without the explicit opt-in is refused up front, before
    // any request is opened; the message carries no URL.
    await expectLater(
      () async => WebDavClient(
        uri: 'http://127.0.0.1:9/dav',
        user: 'u',
        password: 'p',
      ).check(),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.message,
          'message',
          contains('opt-in'),
        ),
      ),
    );
    // With the opt-in the loopback server is reachable…
    await dav!.start((request) async {
      request.response.statusCode = HttpStatus.multiStatus;
      await request.response.close();
    });
    expect(
      await WebDavClient(
        uri: dav!.url,
        user: 'u',
        password: 'p',
        allowCleartext: true,
      ).check(),
      isTrue,
    );
    // …but a public cleartext host stays refused even with the opt-in, and
    // URL userinfo is never accepted.
    await expectLater(
      () async => WebDavClient(
        uri: 'http://example.test/dav',
        allowCleartext: true,
      ).check(),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.message,
          'message',
          contains('loopback or private'),
        ),
      ),
    );
    // URL userinfo is rejected by the URI guard before the policy runs; the
    // credential never reaches the transport.
    await expectLater(
      () async => WebDavClient(
        uri: 'http://u:p@127.0.0.1/dav',
        allowCleartext: true,
      ).check(),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.message,
          'message',
          contains('directory address'),
        ),
      ),
    );
  });

  test('defaultWebDavCheck honours the account cleartext opt-in', () async {
    // S-01: the form stores the opt-in with the account; the probe the page
    // runs must read it, or a saved loopback http account would be unreachable
    // even though the form accepted it.
    await dav!.start((request) async {
      request.response.statusCode = HttpStatus.multiStatus;
      await request.response.close();
    });
    final account = <String, dynamic>{
      'uri': dav!.url,
      'user': 'u',
      'password': 'p',
      'fileName': 'f.json',
    };
    // No flag: the loopback http host is refused before a socket opens.
    expect(await defaultWebDavCheck(account), isFalse);
    // With the flag on the account the probe reaches the server.
    expect(
      await defaultWebDavCheck({...account, webdavAllowCleartextKey: true}),
      isTrue,
    );
  });

  test(
    'check: a refused TLS handshake is a WebDavException, not a raw HandshakeException',
    () async {
      // An expired/self-signed/wrong-host certificate makes HttpClient.openUrl
      // throw a HandshakeException. The transport must answer a WebDavException
      // (a failed check), so defaultWebDavCheck's `on WebDavException` reports
      // `false`; the raw exception escaping was the defect. The injectable
      // client seam keeps this off the network and needs no certificate fixture.
      final client = WebDavClient(
        uri: 'https://dav.example.test/backups',
        user: 'u',
        password: 'p',
        clientFactory: _TlsFailingHttpClient.new,
      );
      await expectLater(
        client.check(),
        throwsA(
          isA<WebDavException>().having(
            (e) => e.message,
            'message',
            contains('secure connection'),
          ),
        ),
      );
      // The raw TLS type never reaches the caller: defaultWebDavCheck catches
      // the mapped WebDavException and answers `false` (its existing 401 test
      // pins that catch), which is exactly the `false`/failed-check contract.
    },
  );
}

/// An [HttpClient] whose every request fails the TLS handshake. Used to prove
/// `WebDavClient` maps a refused certificate to a [WebDavException] without a
/// real server or certificate fixture.
class _TlsFailingHttpClient implements HttpClient {
  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async {
    throw const HandshakeException('certificate verify failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
