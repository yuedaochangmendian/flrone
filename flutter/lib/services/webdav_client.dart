// Pure-Dart WebDAV transport (Bettbox data-authority alignment, phase 1 slice).
//
// This is the one WebDAV/backup channel method that is genuinely independent of
// Room: `webdav.check` only needs the account map (Dart-owned since ADR 0005
// phase 1 via `WebDavAccountStore`) and a PROPFIND/MKCOL round trip. The
// remaining methods (`webdav.upload/read` over the THRN container and the
// `throne_backups.json` index) are pure Dart too — `backup_webdav.dart` owns
// the container/index layer, this file only the HTTP verbs (S-07: the download
// caps and the streamed `downloadToFile`). See docs/adr/0002-bettbox-alignment.md.
//
// The behaviour here mirrors Kotlin `WebDavBackup.ensureDirectory()` / `check()`:
// PROPFIND Depth 0 on the collection; on 404 create each path segment with MKCOL;
// Basic auth; redirects NOT followed for WebDAV verbs; connect/read timeouts.
// No package dependencies: dart:io + dart:convert only.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'transport_security.dart' show cleartextPolicyError;

/// An account map as the Dart account store keeps it: `{uri, user, password, fileName}`.
/// The shape is unchanged from the old `webdav.get` answer so the form and probe
/// need no changes (ADR 0005 phase 1).
typedef WebDavAccount = Map<String, dynamic>;

/// S-01: the account field that carries the explicit cleartext opt-in. A bool,
/// so it is not one of the string fields the form edits; an account written
/// before this field existed reads as `false` (the transport's default).
const webdavAllowCleartextKey = 'allowCleartext';

/// The seam the controller uses for the connectivity check, so widget tests can
/// supply a fake without standing up an HTTP server (same pattern as
/// `RouteProfilesAttach` in `data/route_profiles_source.dart`).
typedef WebDavChecker = Future<bool> Function(WebDavAccount? account);

/// Copies response headers into a lower-cased map with joined values.
/// `HttpHeaders` is not a Dart `Map`, so `.map()` is unavailable.
Map<String, String> _headersOf(HttpHeaders headers) {
  final out = <String, String>{};
  headers.forEach((key, values) => out[key.toLowerCase()] = values.join(', '));
  return out;
}

/// A WebDAV error with a user-facing message, mirroring the Kotlin IOException
/// texts from `WebDavBackup.requireOk`.
class WebDavException implements Exception {
  const WebDavException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

/// The raw answer to a WebDAV request: status, body bytes and response headers.
/// Backup callers need the status (a 412 index conflict, a 404 listing) and the
/// ETag, not an exception, so [send] deliberately does not throw on non-2xx —
/// callers decide which codes are answers and which are errors via [requireOk].
class WebDavResponse {
  const WebDavResponse(this.statusCode, this.body, this.headers);

  final int statusCode;
  final List<int> body;
  final Map<String, String> headers;

  String get text => utf8.decode(body, allowMalformed: true);
  String? get etag {
    final value = headers['etag'];
    return value != null && value.isNotEmpty && !value.startsWith('W/')
        ? value
        : null;
  }
}

/// Maps an HTTP status to the Kotlin-mirrored [WebDavException] text. Shared
/// with `backup_webdav.dart` so the two layers cannot drift on error wording.
void requireWebDavOk(int code, String? location) {
  if (code >= 200 && code < 300) return;
  if (code >= 300 && code <= 399) {
    throw WebDavException(
      'The WebDAV server redirected to $location',
      statusCode: code,
    );
  }
  switch (code) {
    case 401:
      throw const WebDavException(
        'WebDAV authentication failed',
        statusCode: 401,
      );
    case 403:
      throw const WebDavException('WebDAV access denied', statusCode: 403);
    case 404:
      throw const WebDavException(
        'The WebDAV folder was not found',
        statusCode: 404,
      );
    default:
      throw WebDavException(
        'The WebDAV server returned an error ($code)',
        statusCode: code,
      );
  }
}

/// Minimal WebDAV client for the backup folder. Files are plain bytes; this
/// owns only the HTTP transport (PROPFIND/MKCOL/GET/PUT/DELETE), while the THRN
/// container and the `throne_backups.json` index are owned by `backup_webdav.dart`.
class WebDavClient {
  WebDavClient({
    required String uri,
    this.user = '',
    this.password = '',
    String directory = '',
    this.connectionTimeout = const Duration(seconds: 15),
    this.requestTimeout = const Duration(seconds: 60),
    // S-01: plain http is refused unless the caller explicitly opts in to a
    // loopback/private-network WebDAV server. Basic auth never goes out in the
    // clear to a public host.
    this.allowCleartext = false,
    // S-07: the size caps, overridable so a test can prove the refusal with a few
    // kilobytes instead of streaming the production limit.
    int? downloadBytesLimit,
    int? documentBytesLimit,
    // The seam the TLS-failure test uses: a factory for the `HttpClient` `_run`
    // drives, so a fake whose `openUrl` throws a `HandshakeException` proves the
    // exception mapping without a real certificate fixture.
    HttpClient Function()? clientFactory,
  }) : base = _parseUri(uri, allowLocalNetwork: allowCleartext),
       downloadLimit = downloadBytesLimit ?? maxDownloadBytes,
       documentLimit = documentBytesLimit ?? maxDocumentBytes,
       _clientFactory = clientFactory {
    final segments = directory
        .trim()
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    // Kotlin WebDavBackup.configured(): a blank path defaults to "Throne".
    _segments = List.unmodifiable(segments.isEmpty ? ['Throne'] : segments);
  }

  final Uri base;
  final String user;
  final String password;
  final Duration connectionTimeout;
  final Duration requestTimeout;
  final bool allowCleartext;
  final HttpClient Function()? _clientFactory;
  late final List<String> _segments;

  static Uri _parseUri(String raw, {bool allowLocalNetwork = false}) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw const WebDavException(
        'Enter a WebDAV HTTP or HTTPS directory address',
      );
    }
    final reason = cleartextPolicyError(
      uri,
      allowLocalNetwork: allowLocalNetwork,
    );
    if (reason != null) throw WebDavException(reason);
    return uri;
  }

  Uri _collection(int depth) {
    final path = <String>[
      ...base.pathSegments.where((s) => s.isNotEmpty),
      ..._segments.take(depth),
      '',
    ];
    return Uri(
      scheme: base.scheme,
      host: base.host,
      port: base.port,
      pathSegments: path,
    );
  }

  /// The configured folder as a collection URL (trailing slash), matching
  /// Kotlin `WebDavBackup.directory`.
  Uri get directory => _collection(_segments.length);

  Uri fileUrl(String name) => directory.resolve(Uri.encodeComponent(name));

  String get _authorization =>
      'Basic ${base64Encode(utf8.encode('$user:$password'))}';

  HttpClient _newClient() {
    final client = _clientFactory?.call() ?? HttpClient();
    client.connectionTimeout = connectionTimeout;
    client.idleTimeout = requestTimeout;
    return client;
  }

  /// Owns the client lifecycle and the transport exception mapping for every
  /// HTTP verb. [mapHttpExceptions] is false for the byte-buffering verbs,
  /// which historically let a malformed response body surface as a raw
  /// [HttpException] rather than a WebDAV one — keep that distinction intact.
  Future<T> _run<T>(
    Future<T> Function(HttpClient client) action, {
    bool mapHttpExceptions = true,
  }) async {
    final client = _newClient();
    try {
      return await action(client);
    } on WebDavException {
      rethrow;
    } on SocketException {
      throw const WebDavException('Could not connect to the WebDAV server');
    } on TimeoutException {
      throw const WebDavException('The WebDAV server did not respond in time');
    } on TlsException {
      // A refused TLS handshake (expired, self-signed or wrong-host certificate)
      // is a transport failure like any other: answer a WebDavException so
      // `defaultWebDavCheck` reports `false` instead of letting the raw
      // HandshakeException escape. Certificate validation itself is untouched —
      // the server is still refused; only the error shape changes.
      throw const WebDavException('Could not establish a secure connection');
    } on HttpException {
      if (!mapHttpExceptions) rethrow;
      throw const WebDavException(
        'The WebDAV server returned an invalid response',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<HttpClientRequest> _open(
    String method,
    Uri url,
    HttpClient client,
  ) async {
    final request = await client.openUrl(method, url).timeout(requestTimeout);
    // PROPFIND/MKCOL/PUT/DELETE must not turn into a GET on a 301/302.
    request.followRedirects = false;
    request.headers.set(HttpHeaders.authorizationHeader, _authorization);
    return request;
  }

  /// `webdav.check`: reach the folder, creating it when it does not exist.
  /// Returns true only when the folder is reachable; any HTTP/auth/transport
  /// error becomes a [WebDavException].
  Future<bool> check() => _run((client) async {
    final probe = await _open('PROPFIND', directory, client);
    probe.headers.set('Depth', '0');
    final response = await probe.close().timeout(requestTimeout);
    await response.drain<void>();
    final missing = response.statusCode == 404;
    if (!missing) {
      _requireOk(response.statusCode, response.headers.value('location'));
      return true;
    }
    for (var depth = 1; depth <= _segments.length; depth++) {
      final mkcol = await _open('MKCOL', _collection(depth), client);
      final made = await mkcol.close().timeout(requestTimeout);
      await made.drain<void>();
      final code = made.statusCode;
      if (code == 405) continue; // already a collection
      if ((code >= 300 && code <= 399) || code == 401 || code == 403) {
        _requireOk(code, made.headers.value('location'));
      }
      if (code < 200 || code >= 300) {
        throw const WebDavException('Could not create the WebDAV directory');
      }
    }
    return true;
  });

  /// Downloads a remote backup file as bytes. Throws a 404 [WebDavException]
  /// when the file is missing. Kept for the backup phase so it can reuse the
  /// same transport without reintroducing a Kotlin HTTP path.
  /// The whole container is buffered before any decoder runs, so a broken or hostile server
  /// must not be able to grow this isolate without bound. The index and THRN decoders have
  /// their own per-entry caps; this is the outer one that covers the bytes before they run.
  ///
  /// S-07: the cap is the container ceiling the host already enforces on a `.thrbackup`
  /// ([FlroneImports.MAX_BACKUP_BYTES] = 64 MiB, the `backup.open` read), not an arbitrary
  /// "big enough" number. At 256 MiB a hostile or corrupted server could make this isolate
  /// allocate a quarter of a gigabyte *before* the first decoder ran, and the restore path
  /// then holds the same payload twice more (`thrnDecode` + the base64 `thr` member of the
  /// envelope handed to Kotlin) — which is what actually OOMs a phone. A container above the
  /// host's own ceiling can never be restored, so downloading it is pure cost.
  static const maxDownloadBytes = 64 << 20;

  /// S-07: the cap for this protocol's *documents* — PROPFIND listings and a PUT/GET body in
  /// [send] — which are parsed whole. A listing is metadata, not a container, and a hostile
  /// server must not be able to stream an unbounded XML/JSON body into this isolate either.
  static const maxDocumentBytes = 16 << 20;

  /// The per-instance caps, defaulting to [maxDownloadBytes]/[maxDocumentBytes]. [downloadLimit]
  /// and [documentLimit] exist so a test can prove the refusal with a few kilobytes instead of
  /// streaming the real limit.
  final int downloadLimit;
  final int documentLimit;

  WebDavException get _downloadTooLarge => WebDavException(
    'The remote backup is too large (over ${downloadLimit ~/ (1 << 20)} MiB)',
  );

  WebDavException get _documentTooLarge =>
      const WebDavException('The WebDAV response is too large');

  Future<List<int>> downloadBytes(String name) => _run((client) async {
    final request = await _open('GET', fileUrl(name), client);
    final response = await request.close().timeout(requestTimeout);
    if (response.statusCode == 404) {
      await response.drain<void>();
      throw WebDavException(
        'The remote backup file is missing',
        statusCode: 404,
      );
    }
    _requireOk(response.statusCode, response.headers.value('location'));
    final declared = response.contentLength;
    if (declared > downloadLimit) {
      await response.drain<void>();
      throw _downloadTooLarge;
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(requestTimeout)) {
      buffer.add(chunk);
      if (buffer.length > downloadLimit) {
        throw _downloadTooLarge;
      }
    }
    return buffer.takeBytes();
  }, mapHttpExceptions: false);

  /// Downloads into [target], creating parent directories. `file not found` on the server throws
  /// before the file is touched.
  ///
  /// S-07: streamed chunk by chunk, so the live set stays at one chunk instead of the whole
  /// container *plus* the write buffer. A refused (over [downloadLimit]) or broken transfer
  /// deletes what it wrote: a half-written container left on disk would only be found later,
  /// by the restore edge that tries to decode it.
  Future<File> downloadToFile(String name, File target) => _run((client) async {
    final request = await _open('GET', fileUrl(name), client);
    final response = await request.close().timeout(requestTimeout);
    if (response.statusCode == 404) {
      await response.drain<void>();
      throw WebDavException(
        'The remote backup file is missing',
        statusCode: 404,
      );
    }
    _requireOk(response.statusCode, response.headers.value('location'));
    final declared = response.contentLength;
    if (declared > downloadLimit) {
      await response.drain<void>();
      throw _downloadTooLarge;
    }
    await target.parent.create(recursive: true);
    final sink = target.openWrite();
    var written = 0;
    var failed = false;
    try {
      await for (final chunk in response.timeout(requestTimeout)) {
        written += chunk.length;
        if (written > downloadLimit) throw _downloadTooLarge;
        sink.add(chunk);
      }
      await sink.flush();
      return target;
    } catch (_) {
      failed = true;
      rethrow;
    } finally {
      // Close before deleting: a target still held open cannot be removed (and the
      // close must not replace the refusal the caller needs to see).
      await _ignoreFailure(sink.close);
      if (failed) await _ignoreFailure(target.delete);
    }
  }, mapHttpExceptions: false);

  /// Sends an arbitrary WebDAV verb to a file in the backup folder and returns
  /// the raw response (no 2xx check). Used by the backup index protocol, which
  /// must inspect 404/412 itself; [headers] may carry an ETag for round 2.
  ///
  /// S-07: the response body is bounded by [documentLimit] while it is read. This verb carries
  /// the index and other small documents, so an unbounded body here is the same OOM surface the
  /// download cap closes.
  Future<WebDavResponse> send(
    String method,
    String name, {
    List<int> body = const <int>[],
    String? contentType,
    Map<String, String> headers = const <String, String>{},
  }) => _run((client) async {
    final request = await _open(method, fileUrl(name), client);
    headers.forEach((key, value) => request.headers.set(key, value));
    if (contentType != null) {
      request.headers.contentType = ContentType.parse(contentType);
    }
    if (body.isNotEmpty || method == 'PUT') {
      request.contentLength = body.length;
      request.add(body);
    }
    final response = await request.close().timeout(requestTimeout);
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(requestTimeout)) {
      buffer.add(chunk);
      if (buffer.length > documentLimit) throw _documentTooLarge;
    }
    return WebDavResponse(
      response.statusCode,
      buffer.takeBytes(),
      _headersOf(response.headers),
    );
  });

  /// PROPFIND [depth] on the backup folder and return the raw multistatus
  /// response. A 404 (folder does not exist) comes back as a response, not an
  /// exception, so callers can treat "no folder yet" as an empty listing.
  Future<WebDavResponse> propfindFolder(int depth) => _run((client) async {
    final request = await _open('PROPFIND', directory, client);
    request.headers.set('Depth', '$depth');
    request.headers.contentType = ContentType.parse(
      'application/xml; charset=utf-8',
    );
    request.add(utf8.encode(_propfindBody));
    final response = await request.close().timeout(requestTimeout);
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(requestTimeout)) {
      buffer.add(chunk);
      if (buffer.length > documentLimit) throw _documentTooLarge;
    }
    return WebDavResponse(
      response.statusCode,
      buffer.takeBytes(),
      _headersOf(response.headers),
    );
  });

  /// [Future]s whose error we deliberately ignore: a refused transfer's cleanup must not
  /// replace the refusal the caller needs to see.
  static Future<void> _ignoreFailure(FutureOr<void> Function() action) async {
    try {
      await action();
    } catch (_) {
      // best effort
    }
  }

  static const _propfindBody =
      '<?xml version="1.0" encoding="utf-8"?>'
      '<d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/>'
      '<d:getlastmodified/><d:getetag/></d:prop></d:propfind>';

  /// Uploads finished container bytes under [name].
  Future<void> uploadBytes(String name, List<int> bytes) =>
      _run((client) async {
        final request = await _open('PUT', fileUrl(name), client);
        request.headers.contentType = ContentType.binary;
        request.contentLength = bytes.length;
        request.add(bytes);
        final response = await request.close().timeout(requestTimeout);
        await response.drain<void>();
        _requireOk(response.statusCode, response.headers.value('location'));
      }, mapHttpExceptions: false);

  /// Uploads from a local file; a missing local file throws a
  /// [WebDavException] before any request is made.
  Future<void> uploadFromFile(String name, File source) async {
    if (!await source.exists()) {
      throw WebDavException('The local backup file is missing: ${source.path}');
    }
    return uploadBytes(name, await source.readAsBytes());
  }

  static void _requireOk(int code, String? location) =>
      requireWebDavOk(code, location);
}

/// The default [WebDavChecker] used by [BoxController]. Connection failures are
/// reported as `false`, mirroring the old Kotlin `checkWebdav()` which caught
/// every error and answered a boolean.
Future<bool> defaultWebDavCheck(WebDavAccount? account) async {
  if (account == null) return false;
  final uri = account['uri'];
  if (uri is! String || uri.trim().isEmpty) return false;
  try {
    final client = WebDavClient(
      uri: uri,
      user: account['user'] is String ? account['user'] as String : '',
      password: account['password'] is String
          ? account['password'] as String
          : '',
      directory: account['fileName'] is String
          ? account['fileName'] as String
          : '',
      // S-01: the account's own opt-in decides whether a loopback/private
      // cleartext server is reachable. A public http host is still refused by
      // `cleartextPolicyError`, so the stored flag can only widen the exception
      // the form already showed the user.
      allowCleartext: account[webdavAllowCleartextKey] == true,
    );
    return await client.check();
  } on WebDavException {
    return false;
  }
}
