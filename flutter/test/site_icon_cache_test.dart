import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flrone/services/site_icon_cache.dart';
import 'package:flutter_test/flutter_test.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAJUlEQVR4nGP8z8Dwn4ECwESJ5lEDIICJgULANGoAw2gYMFAeBgBYbQIe5lO8/AAAAABJRU5ErkJggg==';
const _ico =
    'AAABAAEAEBAAAAAAIABeAAAAFgAAAIlQTkcNChoKAAAADUlIRFIAAAAQAAAAEAgGAAAAH/P/YQAAACVJREFUeJxjZGj4/5+BAsBEieZRAyCAiYFCwDRqAMNoGDBQHgYAXY0CnrJj6LwAAAAASUVORK5CYII=';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('candidates use the site itself, never Google', () {
    final urls = SiteIconCache.candidates('example.com')
        .map((uri) => uri.toString())
        .toList();
    expect(urls, [
      'https://example.com/apple-touch-icon.png',
      'https://example.com/favicon.ico',
    ]);
    expect(urls.any((url) => url.contains('google')), isFalse);
  });

  test('private, loopback and reserved addresses are rejected', () {
    for (final raw in [
      '127.0.0.1',
      '10.0.0.1',
      '172.16.0.1',
      '192.168.1.1',
      '169.254.1.1',
      '100.64.0.1',
      '::1',
      'fc00::1',
      'fe80::1',
      // IPv4-compatible (::/96) and NAT64 (64:ff9b::/96) answers embed an
      // IPv4 address, and a resolver can hand either back from an AAAA
      // record; the embedded address is the one that gets dialled.
      '::127.0.0.1',
      '::10.0.0.1',
      '64:ff9b::10.0.0.1',
      // IPv6 special-purpose blocks that are not public unicast.
      '2001:db8::1',
      'fec0::1',
      '100::1',
    ]) {
      expect(
        SiteIconCache.isPublicAddress(InternetAddress(raw)),
        isFalse,
        reason: raw,
      );
    }
    expect(SiteIconCache.isPublicAddress(InternetAddress('8.8.8.8')), isTrue);
    expect(SiteIconCache.isPublicAddress(InternetAddress('1.1.1.1')), isTrue);
  });

  test('host names must be bare public domains', () {
    expect(SiteIconCache.isPublicHostName('example.com'), isTrue);
    for (final host in [
      'localhost',
      '127.0.0.1',
      'example.com:8443',
      'user@example.com',
      'example.com/path',
      '.example.com',
      'example.com.',
    ]) {
      expect(SiteIconCache.isPublicHostName(host), isFalse, reason: host);
    }
  });

  test('normalizes a PNG into a square', () async {
    final result = await SiteIconCache.normalizeSiteIcon(
      base64Decode(_png),
      32,
    );
    expect(result, isNotNull);
    expect(result!.source, 16);
    expect(_hasPngSignature(result.bytes), isTrue);
  });

  test('decodes the PNG payload inside an ICO', () async {
    final result = await SiteIconCache.normalizeSiteIcon(
      base64Decode(_ico),
      32,
    );
    expect(result, isNotNull);
    expect(result!.source, 16);
    expect(_hasPngSignature(result.bytes), isTrue);
  });

  test('writes an icon once and serves the memory copy afterwards', () async {
    final directory = await Directory.systemTemp.createTemp('flrone_icons_');
    addTearDown(() => directory.delete(recursive: true));
    var fetches = 0;
    final cache = SiteIconCache(
      root: () async => directory,
      fetch: (uri) async {
        fetches++;
        return base64Decode(_png);
      },
    );

    final file = await cache.get('example.com');
    expect(file, isNotNull);
    expect(await file!.exists(), isTrue);
    expect(file.path, endsWith('example.com.png'));
    expect(fetches, 1);

    expect(await cache.get('example.com'), same(file));
    expect(fetches, 1);
  });

  test('remembers a miss without writing an icon', () async {
    final directory = await Directory.systemTemp.createTemp('flrone_icons_');
    addTearDown(() => directory.delete(recursive: true));
    var fetches = 0;
    final cache = SiteIconCache(
      root: () async => directory,
      fetch: (uri) async {
        fetches++;
        return null;
      },
    );

    expect(await cache.get('missing.example'), isNull);
    expect(fetches, 2, reason: 'both candidates are tried once');
    expect(await cache.get('missing.example'), isNull);
    expect(fetches, 2, reason: 'the miss marker suppresses a refetch');
    expect(
      await File(
        '${directory.path}${Platform.pathSeparator}site_icons'
        '${Platform.pathSeparator}missing.example.miss',
      ).exists(),
      isTrue,
    );
  });
}

bool _hasPngSignature(Uint8List bytes) =>
    bytes.length >= 8 &&
    bytes[0] == 0x89 &&
    bytes[1] == 0x50 &&
    bytes[2] == 0x4E &&
    bytes[3] == 0x47;
