import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

typedef SiteIconImage = ({Uint8List bytes, int source});

/// Disk-backed site-icon cache for the traffic-statistics domain ranking.
///
/// The old widget asked Google's favicon endpoint for every visible domain.
/// This cache fetches the site's own touch icon / favicon, decodes it with the
/// Flutter engine (including the PNG payload inside an ICO), squares it, and
/// keeps the result under `<filesDir>/site_icons`. A miss is remembered for a
/// week, so a site without an icon does not get re-fetched on every rebuild.
class SiteIconCache {
  SiteIconCache({
    Future<Directory?> Function()? root,
    Future<Uint8List?> Function(Uri)? fetch,
  }) : _root = root,
       _fetchOverride = fetch;

  static final instance = SiteIconCache._();

  SiteIconCache._();

  static const _version = '1';
  static const _missTtl = Duration(days: 7);
  static const _unusedTtl = Duration(days: 60);
  static const _timeout = Duration(seconds: 8);
  static const _maxBytes = 512 * 1024;
  static const _maxEntries = 128;
  static const _listSize = 24;
  static const _minSize = 32;
  static const _maxSize = 96;
  static const _maxConcurrent = 4;

  Future<Directory?> Function()? _root;
  Future<Uint8List?> Function(Uri)? _fetchOverride;
  final Map<String, File?> _files = {};
  final Map<String, Future<File?>> _pending = {};
  final List<Completer<void>> _waiting = [];
  Future<Directory?>? _directory;
  int _running = 0;

  /// Points the cache at the app's files directory. Called by the traffic store
  /// once it has the host's `data.path`; a null root disables disk caching.
  void attach(Future<Directory?> Function() root) {
    _root = root;
    _directory = null;
    _files.clear();
    _pending.clear();
  }

  static int get targetSize {
    final ratio = ui.PlatformDispatcher.instance.views.isEmpty
        ? 2.0
        : ui.PlatformDispatcher.instance.views.first.devicePixelRatio;
    return (_listSize * ratio).ceil().clamp(_minSize, _maxSize);
  }

  bool contains(String domain) => _files.containsKey(domain);

  File? peek(String domain) {
    if (!_files.containsKey(domain)) return null;
    final file = _files.remove(domain);
    _files[domain] = file;
    return file;
  }

  Future<File?> get(String domain) {
    if (_files.containsKey(domain)) return Future.value(peek(domain));
    final pending = _pending[domain];
    if (pending != null) return pending;
    late final Future<File?> future;
    future = _load(domain)
        .then((file) {
          _remember(domain, file);
          return file;
        })
        .whenComplete(() {
          if (identical(_pending[domain], future)) _pending.remove(domain);
        });
    _pending[domain] = future;
    return future;
  }

  void _remember(String domain, File? file) {
    _files.remove(domain);
    while (_files.length >= _maxEntries) {
      _files.remove(_files.keys.first);
    }
    _files[domain] = file;
  }

  Future<File?> _load(String domain) async {
    try {
      return await _loadFile(domain);
    } catch (_) {
      return null;
    }
  }

  Future<File?> _loadFile(String domain) async {
    final directory = await _openDirectory();
    if (directory == null) return null;
    final name = _fileName(domain);
    if (name == null) return null;
    final iconFile = File(
      '${directory.path}${Platform.pathSeparator}$name.png',
    );
    if (await iconFile.exists()) {
      await _touch(iconFile);
      return iconFile;
    }
    final missFile = File(
      '${directory.path}${Platform.pathSeparator}$name.miss',
    );
    if (await missFile.exists()) {
      final modified = await missFile.lastModified();
      if (DateTime.now().difference(modified) < _missTtl) return null;
    }
    final bytes = await _fetch(domain);
    if (bytes == null) {
      await missFile.writeAsString('', flush: true);
      return null;
    }
    final temp = File('${iconFile.path}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(iconFile.path);
    if (await missFile.exists()) await missFile.delete();
    return iconFile;
  }

  Future<Directory?> _openDirectory() {
    final existing = _directory;
    if (existing != null) return existing;
    final root = _root;
    if (root == null) return Future.value(null);
    final future = _prepare(root()).catchError((_) => null);
    _directory = future;
    return future;
  }

  Future<Directory?> _prepare(Future<Directory?> rootFuture) async {
    final root = await rootFuture;
    if (root == null) return null;
    final directory = Directory(
      '${root.path}${Platform.pathSeparator}site_icons',
    );
    final versionFile = File(
      '${directory.path}${Platform.pathSeparator}.version',
    );
    if (await versionFile.exists() &&
        await versionFile.readAsString() == _version) {
      await _prune(directory);
      return directory;
    }
    if (await directory.exists()) await directory.delete(recursive: true);
    await directory.create(recursive: true);
    await versionFile.writeAsString(_version, flush: true);
    return directory;
  }

  Future<void> _prune(Directory directory) async {
    final now = DateTime.now();
    try {
      await for (final entity in directory.list()) {
        if (entity is! File || entity.path.endsWith('.version')) {
          continue;
        }
        final ttl = entity.path.endsWith('.png') ? _unusedTtl : _missTtl;
        try {
          if (now.difference(await entity.lastModified()) >= ttl) {
            await entity.delete();
          }
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> _touch(File file) async {
    try {
      final now = DateTime.now();
      if (now.difference(await file.lastModified()) >=
          const Duration(days: 7)) {
        await file.setLastModified(now);
      }
    } catch (_) {}
  }

  Future<Uint8List?> _fetch(String domain) async {
    final override = _fetchOverride;
    if (override != null) {
      for (final uri in candidates(domain)) {
        final bytes = await override(uri);
        if (bytes != null && bytes.isNotEmpty) {
          final normalized = await normalizeSiteIcon(bytes, targetSize);
          if (normalized != null) return normalized.bytes;
        }
      }
      return null;
    }
    // Resolve once, validate every answer, then dial only those addresses:
    // handing the hostname to HttpClient would resolve it again and reopen the
    // DNS-rebinding gap between the check and the dial.
    final addresses = await _publicAddresses(domain);
    if (addresses == null) return null;
    await _acquire();
    try {
      SiteIconImage? best;
      for (final uri in candidates(domain)) {
        final bytes = await _download(uri, addresses);
        if (bytes == null) continue;
        final normalized = await normalizeSiteIcon(bytes, targetSize);
        if (normalized == null) continue;
        if (normalized.source >= targetSize) return normalized.bytes;
        if (best == null || normalized.source > best.source) {
          best = normalized;
        }
      }
      return best?.bytes;
    } finally {
      _release();
    }
  }

  Future<Uint8List?> _download(Uri uri, List<InternetAddress> addresses) async {
    final client = HttpClient()..connectionTimeout = _timeout;
    try {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      request.headers.set(
        HttpHeaders.userAgentHeader,
        'Mozilla/5.0 (Linux; Android) Flrone',
      );
      final response = await request.close().timeout(_timeout);
      // DNS can answer differently between the check above and dart:io's own
      // dial. Only read the response when the connected peer is one of the
      // validated addresses; a mismatch is a miss, not an icon.
      final peer = response.connectionInfo?.remoteAddress;
      if (peer == null || !addresses.any((a) => a.address == peer.address)) {
        await response.drain<void>();
        return null;
      }
      if (response.statusCode != HttpStatus.ok) return null;
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(_timeout)) {
        builder.add(chunk);
        if (builder.length > _maxBytes) return null;
      }
      final bytes = builder.takeBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _acquire() async {
    if (_running < _maxConcurrent) {
      _running++;
      return;
    }
    final completer = Completer<void>();
    _waiting.add(completer);
    await completer.future;
  }

  void _release() {
    if (_waiting.isEmpty) {
      _running--;
      return;
    }
    _waiting.removeAt(0).complete();
  }

  /// Site icons are fetched from the site itself; Google is deliberately not a
  /// fallback, so the traffic view does not disclose every domain to a third party.
  @visibleForTesting
  static List<Uri> candidates(String domain) => [
    Uri.https(domain, '/apple-touch-icon.png'),
    Uri.https(domain, '/favicon.ico'),
  ];

  /// The public addresses [host] resolves to right now, or null when any
  /// answer is not acceptable. It is re-resolved on every fetch (the old check
  /// cached the verdict for the whole process lifetime, so a name had to look
  /// public only once), and [_download] checks the connected peer against this
  /// list. Residual: the check-then-dial window remains for the request line
  /// itself — a name that answers public here and private in dart:io's lookup
  /// can receive the icon GET before the peer check rejects the response.
  Future<List<InternetAddress>?> _publicAddresses(String host) async {
    if (!isPublicHostName(host)) return null;
    try {
      final addresses = await InternetAddress.lookup(host);
      return addresses.isNotEmpty && addresses.every(isPublicAddress)
          ? addresses
          : null;
    } catch (_) {
      return null;
    }
  }

  /// A bare public host name: no literal IP, userinfo, explicit port or path.
  @visibleForTesting
  static bool isPublicHostName(String host) {
    if (!host.contains('.') || host.startsWith('.') || host.endsWith('.')) {
      return false;
    }
    final parsed = Uri.tryParse('https://$host/');
    return parsed != null &&
        parsed.host == host &&
        !parsed.hasPort &&
        parsed.userInfo.isEmpty &&
        InternetAddress.tryParse(host) == null;
  }

  /// Whether [address] is public unicast; the same classes a server-side SSRF
  /// check refuses (loopback, private, link-local, CGNAT, multicast, reserved).
  @visibleForTesting
  static bool isPublicAddress(InternetAddress address) {
    if (address.isLoopback || address.isLinkLocal || address.isMulticast) {
      return false;
    }
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0], b = bytes[1], c = bytes[2];
      if (a == 0 || a == 10 || a == 127 || a >= 224) return false;
      if (a == 100 && b >= 64 && b <= 127) return false;
      if (a == 169 && b == 254) return false;
      if (a == 172 && b >= 16 && b <= 31) return false;
      if (a == 192 && b == 168) return false;
      if (a == 198 && (b == 18 || b == 19)) return false;
      if (a == 192 && b == 0 && c == 0) return false;
      if (a == 192 && b == 0 && c == 2) return false;
      if (a == 198 && b == 51 && c == 100) return false;
      if (a == 203 && b == 0 && c == 113) return false;
      return true;
    }
    if (bytes.every((byte) => byte == 0)) return false;
    if (bytes[0] == 0xff) return false;
    if ((bytes[0] & 0xfe) == 0xfc) return false; // fc00::/7
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0x80) {
      return false; // fe80::/10 link-local
    }
    if (bytes[0] == 0xfe && (bytes[1] & 0xc0) == 0xc0) {
      return false; // fec0::/10 site-local (deprecated, still routes in-site)
    }
    if (_hasPrefix(bytes, const [0x20, 0x01, 0x0d, 0xb8])) {
      return false; // 2001:db8::/32 documentation
    }
    if (bytes[0] == 0x3f && bytes[1] == 0xff && (bytes[2] & 0xf0) == 0xf0) {
      return false; // 3fff::/20 documentation
    }
    if (_hasPrefix(bytes, const [0x01, 0, 0, 0, 0, 0, 0, 0])) {
      return false; // 100::/64 discard-only
    }
    // IPv4-mapped ::ffff:0:0/96, IPv4-compatible ::/96 (deprecated) and the
    // NAT64 well-known prefix 64:ff9b::/96 all carry an IPv4 address in their
    // last four bytes. A resolver can hand any of them back from an AAAA
    // answer, and the embedded address is what the dial actually reaches, so
    // it has to pass the same test.
    final mapped =
        bytes.sublist(0, 10).every((byte) => byte == 0) &&
        bytes[10] == 0xff &&
        bytes[11] == 0xff;
    final compatible = bytes.sublist(0, 12).every((byte) => byte == 0);
    final nat64 =
        _hasPrefix(bytes, const [0x00, 0x64, 0xff, 0x9b]) &&
        bytes.sublist(4, 12).every((byte) => byte == 0);
    if (mapped || compatible || nat64) {
      return isPublicAddress(InternetAddress.fromRawAddress(bytes.sublist(12)));
    }
    return true;
  }

  /// Whether raw [bytes] start with [prefix].
  static bool _hasPrefix(List<int> bytes, List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static String? _fileName(String domain) {
    if (domain.isEmpty || domain.length > 200) return null;
    if (domain.contains('/') ||
        domain.contains('\\') ||
        domain == '.' ||
        domain == '..') {
      return null;
    }
    return Uri.encodeComponent(domain);
  }

  static bool _hasPngSignature(Uint8List bytes, int offset) {
    return offset + 8 <= bytes.length &&
        bytes[offset] == 0x89 &&
        bytes[offset + 1] == 0x50 &&
        bytes[offset + 2] == 0x4E &&
        bytes[offset + 3] == 0x47 &&
        bytes[offset + 4] == 0x0D &&
        bytes[offset + 5] == 0x0A &&
        bytes[offset + 6] == 0x1A &&
        bytes[offset + 7] == 0x0A;
  }

  static Uint8List? _extractIcoPayload(Uint8List bytes) {
    if (bytes.length < 6) return null;
    final data = ByteData.sublistView(bytes);
    final reserved = data.getUint16(0, Endian.little);
    final type = data.getUint16(2, Endian.little);
    if (reserved != 0 || type != 1) return bytes;
    final count = data.getUint16(4, Endian.little);
    final headerEnd = 6 + count * 16;
    if (count == 0 || headerEnd > bytes.length) return null;

    var bestIndex = -1;
    var bestOffset = 0;
    var bestLength = 0;
    var bestArea = -1;
    var bestBits = -1;
    var bestIsPng = false;

    for (var index = 0; index < count; index++) {
      final entry = 6 + index * 16;
      final length = data.getUint32(entry + 8, Endian.little);
      final offset = data.getUint32(entry + 12, Endian.little);
      if (length == 0 || offset < headerEnd || offset + length > bytes.length) {
        continue;
      }
      final isPng = length >= 24 && _hasPngSignature(bytes, offset);
      final int width;
      final int height;
      if (isPng) {
        width = data.getUint32(offset + 16, Endian.big);
        height = data.getUint32(offset + 20, Endian.big);
      } else {
        final rawWidth = bytes[entry];
        final rawHeight = bytes[entry + 1];
        width = rawWidth == 0 ? 256 : rawWidth;
        height = rawHeight == 0 ? 256 : rawHeight;
      }
      if (width <= 0 || height <= 0) continue;
      final bits = isPng
          ? math.max(data.getUint16(entry + 6, Endian.little), 32)
          : data.getUint16(entry + 6, Endian.little);
      final area = width * height;
      if (area > bestArea ||
          (area == bestArea &&
              (bits > bestBits || (bits == bestBits && length > bestLength)))) {
        bestIndex = index;
        bestOffset = offset;
        bestLength = length;
        bestArea = area;
        bestBits = bits;
        bestIsPng = isPng;
      }
    }

    if (bestIndex < 0) return null;
    if (bestIsPng) {
      return Uint8List.sublistView(bytes, bestOffset, bestOffset + bestLength);
    }
    if (count == 1 && bestOffset == 22 && bestLength == bytes.length - 22) {
      return bytes;
    }
    final single = Uint8List(22 + bestLength);
    single[2] = 1;
    single[4] = 1;
    final bestEntry = 6 + bestIndex * 16;
    single.setRange(6, 18, bytes, bestEntry);
    single[18] = 22;
    single.setRange(22, 22 + bestLength, bytes, bestOffset);
    return single;
  }

  /// Decodes PNG/ICO bytes with the Flutter engine, crops the longest side to
  /// [size], centers the result on a transparent square and re-encodes as PNG.
  @visibleForTesting
  static Future<SiteIconImage?> normalizeSiteIcon(
    Uint8List bytes,
    int size,
  ) async {
    if (bytes.length < 8 || size <= 0) return null;
    final payload = _extractIcoPayload(bytes);
    if (payload == null) return null;
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? frameImage;
    ui.Picture? picture;
    ui.Image? squareImage;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(payload);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final sourceWidth = descriptor.width;
      final sourceHeight = descriptor.height;
      if (sourceWidth < 8 || sourceHeight < 8) return null;
      final source = math.max(sourceWidth, sourceHeight);
      final side = math.min(source, size);
      final width = math.max((sourceWidth * side / source).round(), 1);
      final height = math.max((sourceHeight * side / source).round(), 1);
      codec = await descriptor.instantiateCodec(
        targetWidth: width,
        targetHeight: height,
      );
      final frame = await codec.getNextFrame();
      frameImage = frame.image;
      final ui.Image output;
      if (frameImage.width == side &&
          frameImage.height == side &&
          width == side &&
          height == side) {
        output = frameImage;
      } else {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder);
        final dx = ((side - width) ~/ 2).toDouble();
        final dy = ((side - height) ~/ 2).toDouble();
        canvas.drawImageRect(
          frameImage,
          ui.Rect.fromLTWH(
            0,
            0,
            frameImage.width.toDouble(),
            frameImage.height.toDouble(),
          ),
          ui.Rect.fromLTWH(dx, dy, width.toDouble(), height.toDouble()),
          ui.Paint()
            ..isAntiAlias = true
            ..filterQuality = ui.FilterQuality.medium,
        );
        picture = recorder.endRecording();
        squareImage = await picture.toImage(side, side);
        output = squareImage;
      }
      final encoded = await output.toByteData(format: ui.ImageByteFormat.png);
      if (encoded == null) return null;
      return (bytes: Uint8List.sublistView(encoded), source: source);
    } catch (_) {
      return null;
    } finally {
      squareImage?.dispose();
      picture?.dispose();
      frameImage?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }
}
