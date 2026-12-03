// In-app update download and verification (the Dart half of the update loop).
//
// The host's checker (`io.nekohasekai.sagernet.update.UpdateChecker`) parses a release's
// `throne-update.json` (buildScript/release_assets.py) and offers the current ABI's APK with
// the expected SHA-256 and size. This module streams that APK into the host's update
// directory, hashes it while streaming and refuses a size or checksum mismatch before the
// install step (`updates.install`, which re-verifies on the Kotlin side) is allowed to run.
//
// Interrupted transfers resume: each attempt writes a `<name>.part.json` sidecar next to
// the part file recording the URL, manifest digest/size and the server ETag. When a
// transport failure (dropped connection, killed process) leaves the pair behind, the next
// attempt sends `Range: bytes=<offset>-`, guarded by `If-Range` when the ETag is known:
// a 206 continues from the offset (its Content-Range start — and total, when present —
// must match), a 200 (Range ignored) truncates the part and restarts, a 416 or a
// mismatched Content-Range drops the part and restarts. The install contract is
// untouched: the whole-file size and SHA-256 checks still gate the rename, cancellations
// and verification refusals still remove the part, and only a fully verified download is
// renamed out of the part name — together with its sidecar, so the update directory never
// keeps metadata for a finished or refused APK.
//
// Pure Dart, like webdav_client.dart: dart:io plus the incremental SHA-256 already in
// backup_store.dart (no package dependency), testable against an in-process HttpServer.
//
// Error texts carry only scrub-safe facts — the asset host and digest prefixes — never the
// full URL: release asset URLs are public, but reports should not echo them back verbatim.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'backup_store.dart' show ThrnSha256;

/// A download refusal with a user-facing message; the text is already scrubbed.
class UpdateDownloadException implements Exception {
  const UpdateDownloadException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// The bytes on the wire did not match the manifest's SHA-256. The two hex digests ride
/// along so a report can show how they differed; only short prefixes are displayed.
class UpdateChecksumException extends UpdateDownloadException {
  UpdateChecksumException(this.expected, this.actual)
    : super(
        'The download does not match its SHA-256 checksum '
        '(${_prefix(actual)}… vs ${_prefix(expected)}…).',
      );

  final String expected, actual;

  static String _prefix(String hex) =>
      hex.length <= 16 ? hex : hex.substring(0, 16);
}

/// The offer has no installable APK (an old release without a manifest, or no manifest
/// entry for this ABI): thrown before any request is made.
class UpdateMissingAssetException extends UpdateDownloadException {
  const UpdateMissingAssetException()
    : super('This update cannot be installed from the app.');
}

/// The download was cancelled mid-stream (the user pressed cancel or the dialog closed).
class UpdateCancelledException extends UpdateDownloadException {
  const UpdateCancelledException() : super('The download was cancelled.');
}

/// Persistent resume metadata for a part file, stored next to it as `<name>.part.json`.
/// A part is only resumed when the sidecar matches the current download on all three
/// manifest fields (URL, SHA-256, size) — anything else restarts from zero, so a stale
/// or foreign part can never poison a verified file. The offset is never stored: it is
/// read back from the part file's actual length at resume time, so the sidecar can be
/// published before any byte lands and a killed process still leaves a consistent pair.
class _PartMeta {
  _PartMeta({
    required this.url,
    required this.sha256,
    required this.size,
    this.etag,
  });

  factory _PartMeta.fromJson(Map<String, Object?> json) => _PartMeta(
    url: json['url'] as String? ?? '',
    sha256: json['sha256'] as String? ?? '',
    size: json['size'] as int? ?? 0,
    etag: json['etag'] as String?,
  );

  factory _PartMeta.fromFile(File file) => _PartMeta.fromJson(
    // A sidecar this module wrote is valid JSON by construction; anything else
    // (truncation, tampering) throws and the caller restarts from zero.
    jsonDecode(file.readAsStringSync()) as Map<String, Object?>,
  );

  final String url;
  final String sha256;
  final int size;

  /// The asset server's ETag for the first response, when it sent one; sent back as
  /// If-Range so a changed resource answers 200 instead of gluing old bytes to new.
  final String? etag;

  Map<String, Object?> toJson() => {
    'url': url,
    'sha256': sha256,
    'size': size,
    if (etag != null) 'etag': etag,
  };

  bool matches({
    required String url,
    required String sha256,
    required int size,
  }) => this.url == url && this.sha256 == sha256 && this.size == size;

  void saveTo(File file) {
    // Built fully in memory before touching the file, so a failure cannot truncate it.
    final encoded = const JsonEncoder.withIndent('  ').convert(toJson());
    file.writeAsStringSync(encoded, flush: true);
  }
}

/// Streams the offered release APK into [updateDir] and verifies it against the manifest
/// digest before the file may reach the installer.
class UpdateDownloader {
  UpdateDownloader({HttpClient Function()? openClient})
    : openClient = openClient ?? _defaultClient;

  /// Test seam (and the host-side seam if the transport ever needs a proxy-aware client).
  final HttpClient Function() openClient;

  bool _cancelled = false;

  /// Aborts an in-flight [download] at the next chunk boundary; the part file is
  /// removed, as with every other refusal — nothing partial may outlive a cancel.
  void cancel() => _cancelled = true;

  /// Inactivity timeout per received chunk, mirroring WebDavClient's read timeout.
  static const Duration _idleTimeout = Duration(seconds: 60);

  static HttpClient _defaultClient() => HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    // The manifest digest is computed over the raw bytes; a transparent gzip layer
    // would desync the announced size.
    ..autoUncompress = false;

  /// Downloads [url] into `updateDir/fileName`, hashing on the way, and renames the
  /// finished part file into place only after the checksum passes. [onProgress] reports
  /// (done, total) as bytes; the total is the manifest size, not the server's header.
  Future<File> download({
    required String url,
    required String sha256,
    required int size,
    required String fileName,
    required Directory updateDir,
    void Function(int done, int total)? onProgress,
  }) async {
    // A browser-only offer (no manifest entry for this ABI) never reaches the network.
    final host = Uri.tryParse(url)?.host ?? '';
    if (url.isEmpty || host.isEmpty || sha256.isEmpty || size <= 0) {
      throw const UpdateMissingAssetException();
    }
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(sha256)) {
      throw const UpdateDownloadException(
        'The update manifest has no usable SHA-256.',
      );
    }
    _cancelled = false;
    final name = _safeName(fileName);
    if (name == null) throw const UpdateMissingAssetException();
    await updateDir.create(recursive: true);
    final separator = Platform.pathSeparator;
    final part = File('${updateDir.path}$separator$name.part');
    final meta = File('${updateDir.path}$separator$name.part.json');
    final target = File('${updateDir.path}$separator$name');
    try {
      final digest = await _stream(
        url: url,
        host: host,
        part: part,
        meta: meta,
        sha256: sha256.toLowerCase(),
        size: size,
        onProgress: onProgress,
      );
      final actual = digest
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join();
      if (actual != sha256.toLowerCase()) {
        throw UpdateChecksumException(sha256.toLowerCase(), actual);
      }
      // A leftover file (a previous verified download) must not block the rename;
      // File.rename throws when it cannot complete.
      if (await target.exists()) await target.delete();
      await _deleteQuietly(meta);
      await part.rename(target.path);
      return target;
    } catch (error) {
      // Refusals leave nothing behind — a wrong-bytes part would be resumed and
      // re-refused forever. Transport failures (a dropped connection, a killed process)
      // are the one exception: the part and its sidecar stay so the next attempt
      // resumes instead of re-downloading from zero. A user cancel is never resumable,
      // even when the wire happened to fail (timeout) before the next chunk boundary.
      final resumable = !_cancelled && error is! UpdateDownloadException;
      if (!resumable) {
        await _deleteQuietly(part);
        await _deleteQuietly(meta);
      }
      rethrow;
    }
  }

  Future<List<int>> _stream({
    required String url,
    required String host,
    required File part,
    required File meta,
    required String sha256,
    required int size,
    required void Function(int done, int total)? onProgress,
  }) async {
    // How much of a previous attempt can be trusted, plus the ETag to guard the range
    // request with. A part without a matching sidecar is deleted outright: resuming
    // unverified bytes would only be caught by the final checksum, after the whole
    // transfer, so starting clean is strictly cheaper.
    var (offset, etag) = await _trustedOffset(
      part: part,
      meta: meta,
      url: url,
      sha256: sha256,
      size: size,
    );
    var digest = ThrnSha256();

    // At most two passes: the only `continue` paths reset to the fresh-download stance,
    // which always returns or throws on its pass.
    for (var attempt = 0; attempt < 2; attempt++) {
      final client = openClient();
      IOSink? sink;
      try {
        if (offset == 0) {
          // Publish the sidecar before any byte lands: a killed process then leaves a
          // consistent (part, sidecar) pair behind for the next attempt to resume.
          _saveMeta(meta, url: url, sha256: sha256, size: size, etag: etag);
        }

        final request = await client.openUrl('GET', Uri.parse(url));
        // GitHub release assets redirect to a CDN; the default follow handles it.
        request.followRedirects = true;
        if (offset > 0) {
          request.headers.set('Range', 'bytes=$offset-');
          // With a known ETag the server either confirms the revision (206) or answers
          // 200/416; without one the bare Range still saves a re-download when honored,
          // and the checksum catches any mismatched bytes either way.
          if (etag != null) request.headers.set('If-Range', etag);
        }
        final response = await request.close().timeout(_idleTimeout);
        final status = response.statusCode;

        // --- Stance checks: decide where the body starts before writing anything. ---
        if (offset > 0 && status == 416) {
          // The stored part no longer lines up with the server's resource: drop it and
          // restart the whole download from zero.
          await response.drain<void>();
          await _deleteQuietly(part);
          await _deleteQuietly(meta);
          offset = 0;
          etag = null;
          digest = ThrnSha256();
          continue;
        }
        if (offset > 0 && status == 206) {
          final range = _parseContentRange(
            response.headers.value('Content-Range'),
          );
          final total = range?.total;
          if (range == null ||
              range.start != offset ||
              (total != null && total != size)) {
            // A 206 that does not start exactly at our offset — or covers a different
            // total — is unusable: the server's word on where its bytes begin outranks
            // our guess, so start over.
            await response.drain<void>();
            await _deleteQuietly(part);
            await _deleteQuietly(meta);
            offset = 0;
            etag = null;
            digest = ThrnSha256();
            continue;
          }
        }
        if (status < 200 || status >= 300) {
          await response.drain<void>();
          throw UpdateDownloadException(
            'The release server answered HTTP $status for $host.',
          );
        }
        if (offset > 0 && status == 200) {
          // The server ignored the Range request: the body starts at zero, so the part
          // must be truncated before anything is appended to it.
          await part.writeAsString('', flush: true);
          offset = 0;
          digest = ThrnSha256();
        }
        final resumed = offset > 0;

        sink = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
        if (resumed) {
          // Hash the bytes already on disk so the final digest still covers the whole
          // file; streamed in chunks, never materialized whole in memory.
          await _hashPrefix(part, offset, digest);
        }

        var done = offset;
        var lastReport = DateTime.now();
        void report() {
          final now = DateTime.now();
          if (now.difference(lastReport) >= const Duration(milliseconds: 200)) {
            lastReport = now;
            onProgress?.call(done, size);
          }
        }

        final announced = response.contentLength;
        // The size check first, so a wrong-size download says so even when its digest is
        // also wrong — the same order UpdateVerifier uses on the install side. On a 206
        // the announced length covers only the remaining range, so it is checked against
        // what is left, not the whole file.
        final expectedHere = resumed ? size - offset : size;
        if (announced >= 0 && announced != expectedHere) {
          await response.drain<void>();
          throw const UpdateDownloadException(
            'The download does not have the expected size.',
          );
        }
        // Remember the server's ETag for a future resume (it may appear on any stance);
        // refreshed in place before the body streams so a kill keeps the newest value.
        final responseEtag = response.headers.value('ETag');
        if (responseEtag != null && responseEtag != etag) {
          etag = responseEtag;
          _saveMeta(meta, url: url, sha256: sha256, size: size, etag: etag);
        }
        await for (final chunk in response.timeout(_idleTimeout)) {
          if (_cancelled) throw const UpdateCancelledException();
          sink.add(chunk);
          digest.update(chunk);
          done += chunk.length;
          if (done > size) {
            throw const UpdateDownloadException(
              'The download does not have the expected size.',
            );
          }
          report();
        }
        if (done != size) {
          throw const UpdateDownloadException(
            'The download does not have the expected size.',
          );
        }
        onProgress?.call(done, size);
        return digest.finalize();
      } finally {
        await sink?.flush();
        await sink?.close();
        client.close(force: true);
      }
    }
    // Unreachable: both `continue` paths reset to the fresh stance, which returns or
    // throws on its pass.
    throw StateError('unreachable download loop exit');
  }

  /// How many bytes of a previous attempt can be trusted, if any, and the sidecar's
  /// ETag for the If-Range guard. The part is only resumed when it and a sidecar that
  /// matches the current download's URL, digest and size both exist, and the part is a
  /// strict prefix of the expected file.
  Future<(int, String?)> _trustedOffset({
    required File part,
    required File meta,
    required String url,
    required String sha256,
    required int size,
  }) async {
    if (!await part.exists() || !await meta.exists()) {
      await _deleteQuietly(part);
      await _deleteQuietly(meta);
      return (0, null);
    }
    _PartMeta parsed;
    try {
      parsed = _PartMeta.fromFile(meta);
    } catch (_) {
      await _deleteQuietly(part);
      await _deleteQuietly(meta);
      return (0, null);
    }
    if (!parsed.matches(url: url, sha256: sha256, size: size)) {
      await _deleteQuietly(part);
      await _deleteQuietly(meta);
      return (0, null);
    }
    final length = await part.length();
    if (length == 0 || length >= size) {
      // An empty or already-complete part carries no partial state worth negotiating
      // over; a fresh start re-verifies everything.
      await _deleteQuietly(part);
      await _deleteQuietly(meta);
      return (0, null);
    }
    return (length, parsed.etag);
  }

  /// Feeds the first [offset] bytes of [part] into [digest], reading in fixed chunks so
  /// a resumed multi-megabyte APK never sits twice in memory at once.
  Future<void> _hashPrefix(File part, int offset, ThrnSha256 digest) async {
    final random = await part.open();
    try {
      const chunkSize = 1 << 16;
      var remaining = offset;
      while (remaining > 0) {
        final bytes = await random.read(
          remaining < chunkSize ? remaining : chunkSize,
        );
        if (bytes.isEmpty) break; // torn tail; the final size check catches it
        digest.update(bytes);
        remaining -= bytes.length;
      }
    } finally {
      await random.close();
    }
  }

  /// Parses a 206 Content-Range (`bytes start-end/total`) into its start offset
  /// and total; null when the header is missing or malformed, a null total when the
  /// server sent `*` (unknown length).
  static ({int start, int? total})? _parseContentRange(String? contentRange) {
    if (contentRange == null) return null;
    final match = RegExp(r'^bytes\s+(\d+)-\d+/(\d+|\*)$')
        .firstMatch(contentRange.trim());
    if (match == null) return null;
    final totalGroup = match.group(2)!;
    return (
      start: int.parse(match.group(1)!),
      total: totalGroup == '*' ? null : int.parse(totalGroup),
    );
  }

  static void _saveMeta(
    File meta, {
    required String url,
    required String sha256,
    required int size,
    required String? etag,
  }) {
    try {
      // Built fully in memory before touching the file, so a failure cannot truncate
      // it. The sidecar is a resume cache; losing the write just means a fresh start.
      _PartMeta(url: url, sha256: sha256, size: size, etag: etag).saveTo(meta);
    } catch (_) {
      /* best effort */
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      /* cleanup of a cache artifact is best-effort */
    }
  }

  /// The manifest names the APK asset; keep only a plain file name out of it.
  ///
  /// SEC-2: this refuses a name that is not already plain instead of rewriting
  /// it, and the host half (`UpdateManager.safeAssetName` in Kotlin) refuses
  /// exactly the same set — no `'/'`, no `'\\'`, no embedded `..`, no NUL, no
  /// leading/trailing whitespace, and not `''`/`'.'`/`'..'`. A name that used to
  /// be rewritten was downloaded under a name the host gate never validated, so
  /// it is a missing asset now.
  static String? _safeName(String fileName) {
    if (fileName.isEmpty || fileName != fileName.trim()) return null;
    if (fileName == '.' || fileName == '..') return null;
    if (fileName.contains('/') || fileName.contains('\\')) return null;
    if (fileName.contains('..')) return null;
    if (fileName.contains('\u0000')) return null;
    return fileName;
  }
}

/// The full Dart half of the loop: download → verify → install. [install] runs only after
/// [UpdateDownloader.download] has verified the checksum — the order the tests pin, so a
/// refused download can never reach the host's installer.
Future<File> downloadAndInstallUpdate({
  required String url,
  required String sha256,
  required int size,
  required String fileName,
  required Directory updateDir,
  required Future<void> Function(String path) install,
  void Function(int done, int total)? onProgress,
  UpdateDownloader? downloader,
}) async {
  final file = await (downloader ?? UpdateDownloader()).download(
    url: url,
    sha256: sha256,
    size: size,
    fileName: fileName,
    updateDir: updateDir,
    onProgress: onProgress,
  );
  await install(file.path);
  return file;
}
