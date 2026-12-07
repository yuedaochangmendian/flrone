import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flrone/services/subscription_transport.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<HttpServer> serve(
    Future<void> Function(HttpRequest request) handler,
  ) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      unawaited(
        handler(request).catchError((Object error) {
          request.response.statusCode = 500;
          request.response.write('$error');
          return request.response.close();
        }),
      );
    });
    addTearDown(() => server.close(force: true));
    return server;
  }

  String base(HttpServer server) => 'http://127.0.0.1:${server.port}';

  test('fetch decodes a plain body and its metadata', () async {
    final server = await serve((request) async {
      request.response.headers.set(
        'Subscription-UserInfo',
        'upload=10; download=20; total=100; expire=1700000000',
      );
      request.response.headers.set(
        'Profile-Title',
        'base64:${base64.encode(utf8.encode('Node Pool'))}',
      );
      request.response.headers.set(
        'Content-Disposition',
        "attachment; filename*=UTF-8''%E8%8A%82%E7%82%B9.txt",
      );
      request.response.write('#profile-update-interval: 12\n');
      request.response.write('ss://example');
      await request.response.close();
    });

    final result = await SubscriptionHttpTransport(allowLoopbackCleartext: true)
        .fetch('${base(server)}/sub');
    expect(result.body, contains('#profile-update-interval: 12'));
    expect(result.metadata.title, 'Node Pool');
    expect(result.metadata.upload, 10);
    expect(result.metadata.download, 20);
    expect(result.metadata.total, 100);
    expect(result.metadata.serverInterval, 12);
    expect(result.metadata.hasQuota, isTrue);
    expect(result.fileName, '节点.txt');
  });

  test('fetch decodes labeled gzip and unlabeled zlib', () async {
    final payload = utf8.encode('vmess://abc\n');
    final gzipServer = await serve((request) async {
      final bytes = gzip.encode(payload);
      request.response.headers.contentType = ContentType.binary;
      request.response.add(bytes);
      await request.response.close();
    });
    final zlibServer = await serve((request) async {
      final bytes = zlib.encode(payload);
      request.response.headers.contentType = ContentType.binary;
      request.response.add(bytes);
      await request.response.close();
    });
    final transport = SubscriptionHttpTransport(allowLoopbackCleartext: true);
    expect((await transport.fetch(base(gzipServer))).body, 'vmess://abc\n');
    expect((await transport.fetch(base(zlibServer))).body, 'vmess://abc\n');
  });

  test('the body cap aborts a large response', () async {
    final server = await serve((request) async {
      request.response.add(List<int>.filled(1024, 0x41));
      await request.response.close();
    });
    final transport = SubscriptionHttpTransport(
      maxBodyBytes: 64,
      allowLoopbackCleartext: true,
    );
    await expectLater(
      transport.fetch(base(server)),
      throwsA(
        isA<SubscriptionTransportException>().having(
          (error) => error.message,
          'message',
          contains('size limit'),
        ),
      ),
    );
  });

  test('the stall timer settles exactly once alongside the body cap', () async {
    // The cap fires on the first chunk; the connection then stays open past
    // the stall window. Only the size-limit error may surface, exactly once.
    final server = await serve((request) async {
      request.response.bufferOutput = false;
      request.response.add(List<int>.filled(1024, 0x41));
      await request.response.flush();
      await Future<void>.delayed(const Duration(milliseconds: 300));
    });
    final transport = SubscriptionHttpTransport(
      allowLoopbackCleartext: true,
      maxBodyBytes: 64,
      readStallTimeout: const Duration(milliseconds: 100),
    );
    await expectLater(
      transport.fetch(base(server)),
      throwsA(
        isA<SubscriptionTransportException>().having(
          (error) => error.message,
          'message',
          contains('size limit'),
        ),
      ),
    );
  });

  test('a slow-drip body hits the read-stall timeout', () async {
    // One byte every 100 ms and never closed: dart:io's idle timeout is reset
    // by each drip forever, so only the stall timer can settle this fetch.
    // bufferOutput=false is required on Windows: with it on, the server-side
    // response buffers the body until close and no chunk ever drips.
    final server = await serve((request) async {
      try {
        request.response.bufferOutput = false;
        for (var i = 0; i < 50; i++) {
          request.response.add([0x41]);
          await request.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        await request.response.close();
      } on Object {
        // The client went away after the stall timeout; nothing to report.
      }
    });
    final transport = SubscriptionHttpTransport(
      allowLoopbackCleartext: true,
      readStallTimeout: const Duration(milliseconds: 50),
    );
    final watch = Stopwatch()..start();
    await expectLater(
      transport.fetch(base(server)),
      throwsA(
        isA<SubscriptionTransportException>().having(
          (error) => error.message,
          'message',
          contains('timed out'),
        ),
      ),
    );
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test(
    'a half-open response (headers but no body) hits the read-stall timeout',
    () async {
      // Headers plus one chunk, then the socket goes silent: no terminator, no
      // onDone, and no further chunk ever arrives to reset the timer.
      final server = await serve((request) async {
        request.response.bufferOutput = false;
        request.response.add([0x41]);
        await request.response.flush();
      });
      final transport = SubscriptionHttpTransport(
        allowLoopbackCleartext: true,
        readStallTimeout: const Duration(milliseconds: 50),
      );
      final watch = Stopwatch()..start();
      await expectLater(
        transport.fetch(base(server)),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
      watch.stop();
      expect(watch.elapsedMilliseconds, lessThan(1000));
    },
  );

  test('a server that never answers hits the total fetch deadline', () async {
    // The request is accepted but never answered: the read-stall timer never
    // starts because _readCapped is not reached, so the total deadline is the
    // only bound.
    final server = await serve((request) async {});
    final transport = SubscriptionHttpTransport(
      allowLoopbackCleartext: true,
      hungFetchTimeout: const Duration(milliseconds: 100),
    );
    final watch = Stopwatch()..start();
    await expectLater(
      transport.fetch(base(server)),
      throwsA(
        isA<SubscriptionTransportException>().having(
          (error) => error.message,
          'message',
          contains('timed out'),
        ),
      ),
    );
    watch.stop();
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test(
    'after a stall timeout the client is released and a new fetch succeeds',
    () async {
      final hanging = await serve((request) async {
        // Sends headers and one chunk, then never finishes: the read stalls and
        // the fetch times out instead of hanging forever.
        request.response.bufferOutput = false;
        request.response.add([0x41]);
        await request.response.flush();
      });
      final healthy = await serve((request) async {
        request.response.write('ok');
        await request.response.close();
      });
      final transport = SubscriptionHttpTransport(
        allowLoopbackCleartext: true,
        readStallTimeout: const Duration(milliseconds: 50),
      );
      await expectLater(
        transport.fetch(base(hanging)),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('timed out'),
          ),
        ),
      );
      // The timed-out fetch must not leave a hung socket behind.
      final result = await transport.fetch(base(healthy));
      expect(result.body, 'ok');
    },
  );

  test(
    'redirects on an opted-in loopback hop never carry credentials',
    () async {
      final captured = <String?>[];
      final serverB = await serve((request) async {
        captured.add(request.headers.value(HttpHeaders.authorizationHeader));
        request.response.write('ok');
        await request.response.close();
      });
      final serverA = await serve((request) async {
        captured.add(request.headers.value(HttpHeaders.authorizationHeader));
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set('location', '${base(serverB)}/final');
        await request.response.close();
      });

      final transport = SubscriptionHttpTransport(allowLoopbackCleartext: true);
      final result = await transport.fetch(
        '${base(serverA)}/start',
        headers: {'authorization': 'Basic dXNlcjpwYXNz', 'x-hwid': 'device-1'},
      );
      expect(result.body, 'ok');
      expect(
        captured,
        [isNull, isNull],
        reason:
            'a cleartext hop (first or redirected) must not carry credentials',
      );
    },
  );

  test(
    'cleartext policy: default refusal, opt-in, public hosts and userinfo',
    () async {
      final server = await serve((request) async {
        request.response.write('ok');
        await request.response.close();
      });
      // Default: loopback http is refused before any socket opens.
      await expectLater(
        SubscriptionHttpTransport().fetch(base(server)),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('opt-in'),
          ),
        ),
      );
      // Opt-in still refuses a public cleartext host…
      await expectLater(
        SubscriptionHttpTransport(allowLoopbackCleartext: true)
            .fetch('http://example.com/sub'),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('loopback or private'),
          ),
        ),
      );
      // …and URL userinfo is a credential the cleartext policy never accepts.
      await expectLater(
        SubscriptionHttpTransport(allowLoopbackCleartext: true)
            .fetch('http://user:pass@127.0.0.1:${server.port}/sub'),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('Credentials cannot be sent over a cleartext connection'),
          ),
        ),
      );
    },
  );

  test('the redirect cap stops a loop', () async {
    late HttpServer server;
    server = await serve((request) async {
      request.response.statusCode = HttpStatus.found;
      request.response.headers.set('location', '${base(server)}/again');
      await request.response.close();
    });
    final transport = SubscriptionHttpTransport(
      maxRedirects: 2,
      allowLoopbackCleartext: true,
    );
    await expectLater(
      transport.fetch(base(server)),
      throwsA(
        isA<SubscriptionTransportException>().having(
          (error) => error.message,
          'message',
          contains('Too many redirects'),
        ),
      ),
    );
  });

  test('https to http redirects are refused by policy', () {
    expect(
      SubscriptionHttpTransport.allowsRedirect(
        Uri.parse('https://example.com/a'),
        Uri.parse('http://example.com/b'),
      ),
      isFalse,
    );
    expect(
      SubscriptionHttpTransport.allowsRedirect(
        Uri.parse('https://example.com/a'),
        Uri.parse('https://example.com/b'),
      ),
      isTrue,
    );
  });

  test('metadata falls back to body comments and base64 values', () {
    final metadata = SubscriptionHttpTransport.parseMetadata(
      const <String, String>{'content-type': 'text/plain'},
      '# profile-title: base64:${base64.encode(utf8.encode('Title'))}\n'
      '//profile-update-interval: 1d\n'
      '# subscription-userinfo: upload=1; download=2; total=3; expire=4\n'
      'ss://not-a-comment',
    );
    expect(metadata.title, 'Title');
    expect(metadata.serverInterval, 24);
    expect(metadata.upload, 1);
    expect(metadata.total, 3);
    expect(metadata.valid, isTrue);
  });

  test('interval and filename parsers match the Kotlin rules', () {
    expect(SubscriptionHttpTransport.parseUpdateInterval('12'), 12);
    expect(SubscriptionHttpTransport.parseUpdateInterval('2d'), 48);
    expect(SubscriptionHttpTransport.parseUpdateInterval('86400s'), 24);
    expect(SubscriptionHttpTransport.parseUpdateInterval('0'), 0);
    expect(SubscriptionHttpTransport.parseUpdateInterval('bad'), 0);

    expect(
      SubscriptionFileName.fromDisposition(
        "attachment; filename*=UTF-8''%E8%8A%82%E7%82%B9.txt",
      ),
      '节点.txt',
    );
    expect(
      SubscriptionFileName.fromDisposition(
        'attachment; filename="dir/sub.txt"',
      ),
      'sub.txt',
    );
    expect(SubscriptionFileName.fromDisposition(null), '');
  });

  test('error messages never keep URL credentials', () {
    final redacted = SubscriptionHttpTransport.redact(
      'SocketException: failed https://user:secret@example.com/sub?token=abc',
    );
    expect(redacted, isNot(contains('secret')));
    expect(redacted, isNot(contains('token=abc')));
    expect(redacted, contains('<url>'));
  });

  test('error messages redact non-http share links wholly', () {
    final redacted = SubscriptionHttpTransport.redact(
      'parse failed at ss://eyJ2IjoiMiJ9@example.org:443 vmess://abc',
    );
    expect(redacted, isNot(contains('eyJ2IjoiMiJ9')));
    expect(redacted, isNot(contains('example.org')));
    expect(redacted, contains('<url>'));
  });

  group('host fetch reply', () {
    test('re-shapes the service engine map into a SubscriptionFetchResult', () {
      final result = SubscriptionHostFetchReply.parse(<String, dynamic>{
        'supported': true,
        'body': 'ss://example',
        'error': null,
        'headers': <String, String>{'content-disposition': 'attachment'},
        'finalUrl': 'https://cdn.example/sub',
        'statusCode': 200,
        'fileName': 'sub.txt',
        'metadata': <String, dynamic>{
          'upload': 10,
          'download': 20,
          'total': 100,
          'expire': 1700000000,
          'hasQuota': true,
          'serverInterval': 12,
          'title': 'Node Pool',
          'webUrl': 'https://panel.example',
          'supportUrl': 'https://support.example',
          'announce': 'hello',
          'valid': true,
        },
      });
      expect(result.body, 'ss://example');
      expect(result.statusCode, 200);
      expect(result.finalUrl, 'https://cdn.example/sub');
      expect(result.fileName, 'sub.txt');
      expect(result.headers['content-disposition'], 'attachment');
      expect(result.metadata.title, 'Node Pool');
      expect(result.metadata.upload, 10);
      expect(result.metadata.hasQuota, isTrue);
      expect(result.metadata.serverInterval, 12);
      expect(result.metadata.valid, isTrue);
    });

    test('a host error is thrown and never carries a URL or credential', () {
      expect(
        () => SubscriptionHostFetchReply.parse(<String, dynamic>{
          'supported': true,
          'error': 'failed https://user:secret@example.com/sub?token=abc',
          'body': '',
        }),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            allOf(
              isNot(contains('secret')),
              isNot(contains('token=abc')),
              contains('<url>'),
            ),
          ),
        ),
      );
    });

    test('an unsupported reply is distinguishable from a transport error', () {
      final reply = <String, dynamic>{
        'supported': false,
        'error': 'unsupported subscription scheme: ftp',
      };
      expect(SubscriptionHostFetchReply.isUnsupported(reply), isTrue);
      expect(
        SubscriptionHostFetchReply.isUnsupported(<String, dynamic>{
          'supported': true,
        }),
        isFalse,
      );
    });

    test('only content URIs force the host seam by URL alone', () {
      expect(
        subscriptionUrlNeedsHost('content://com.example/files/sub'),
        isTrue,
      );
      expect(subscriptionUrlNeedsHost('  content://x/y  '), isTrue);
      expect(subscriptionUrlNeedsHost('https://example.com/sub'), isFalse);
    });
  });

  group('compressed bodies and quota headers', () {
    test('a Subscription-UserInfo expire in milliseconds is normalized', () {
      // SubUserInfo.parseHeader (Kotlin) takes a millisecond stamp as seconds;
      // FlroneCatalog then formats `expire * 1000` as the card date, so an
      // unnormalized value prints a date in the year 55840.
      final quota = SubscriptionHttpTransport.parseQuotaHeader(
        'upload=1; download=2; total=100; expire=1700000000000',
      )!;
      expect(quota.expire, 1700000000);
      expect(
        SubscriptionHttpTransport.parseMetadata(
          const <String, String>{
            'subscription-userinfo':
                'upload=1; download=2; total=100; expire=1700000000000',
          },
          '',
        ).expire,
        1700000000,
      );
    });

    test('a compressed body past the decoded cap is refused', () async {
      // 20 MiB of zeros compresses to a few KiB. The Kotlin reader caps the
      // decoded body at 16 MiB so a bomb is never materialized; the Dart
      // transport must not buffer 128 MiB in the UI isolate.
      final bomb = gzip.encode(List<int>.filled(20 * 1024 * 1024, 0));
      final server = await serve((request) async {
        request.response.add(bomb);
        await request.response.close();
      });
      await expectLater(
        SubscriptionHttpTransport(allowLoopbackCleartext: true).fetch(
          base(server),
        ),
        throwsA(
          isA<SubscriptionTransportException>().having(
            (error) => error.message,
            'message',
            contains('decoded limit'),
          ),
        ),
      );
    });
  });

  group('S-01: URL userinfo Basic auth', () {
    String basic(String raw) =>
        'Basic ${base64.encode(utf8.encode(raw))}';

    test('a token-only userinfo is a username with an empty password', () {
      // https://token@host is the common panel form. RFC 7617 joins the two
      // halves with a colon; the old code base64-decoded `token` alone and
      // sent no colon, so the panel answered 401 on the Dart path only.
      expect(
        SubscriptionHttpTransport.basicAuthorization(
          Uri.parse('https://token@host/sub'),
        ),
        basic('token:'),
      );
    });

    test('user:pass keeps each half and decodes percent escapes', () {
      expect(
        SubscriptionHttpTransport.basicAuthorization(
          Uri.parse('https://user:pass@host/'),
        ),
        basic('user:pass'),
      );
      // A literal colon in the password is percent-encoded, so it must not
      // split the userinfo early.
      expect(
        SubscriptionHttpTransport.basicAuthorization(
          Uri.parse('https://user:pa%3Ass@host/'),
        ),
        basic('user:pa:ss'),
      );
      expect(
        SubscriptionHttpTransport.basicAuthorization(Uri.parse('https://host/')),
        isNull,
      );
    });
  });
}
