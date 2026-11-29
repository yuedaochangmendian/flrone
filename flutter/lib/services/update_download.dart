// In-app update download and verification (the Dart half of the update loop).
//
// The host's checker (`io.nekohasekai.sagernet.update.UpdateChecker`) parses a release's
// `throne-update.json` (buildScript/release_assets.py) and offers the current ABI's APK with
// the expected SHA-256 and size. This module streams that APK into the host's update
// directory, hashes it while streaming and refuses a size or checksum mismatch before the
// install step (`updates.install`, which re-verifies on the Kotlin side) is allowed to run.
//
// Pure Dart, like webdav_client.dart: dart:io plus the incremental SHA-256 already in
// backup_store.dart (no package dependency), testable against an in-process HttpServer.
//
// Error texts carry only scrub-safe facts — the asset host and digest prefixes — never the
// full URL: release asset URLs are public, but reports should not echo them back verbatim.

import 'dart:async';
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

/// Streams the offered release APK into [updateDir] and verifies it against the manifest
/// digest before the file may reach the installer.
class UpdateDownloader {
  UpdateDownloader({HttpClient Function()? openClient})
    : openClient = openClient ?? _defaultClient;

  /// Test seam (and the host-side seam if the transport ever needs a proxy-aware client).
  final HttpClient Function() openClient;

  bool _cancelled = false;

  /// Aborts an in-flight [download] at the next chunk boundary; the part file is removed.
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
    if (name.isEmpty) throw const UpdateMissingAssetException();
    await updateDir.create(recursive: true);
    final separator = Platform.pathSeparator;
    final part = File('${updateDir.path}$separator$name.part');
    final target = File('${updateDir.path}$separator$name');
    try {
      final digest = await _stream(
        url: url,
        host: host,
        part: part,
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
      await part.rename(target.path);
      return target;
    } catch (error) {
      // A refused download leaves nothing behind for the installer to trip over.
      try {
        if (await part.exists()) await part.delete();
      } catch (_) {
        /* the part file is a cache artifact; losing the cleanup is not an error */
      }
      rethrow;
    }
  }

  Future<List<int>> _stream({
    required String url,
    required String host,
    required File part,
    required int size,
    required void Function(int done, int total)? onProgress,
  }) async {
    final client = openClient();
    final digest = ThrnSha256();
    IOSink? sink;
    var done = 0;
    var lastReport = DateTime.now();
    void report() {
      final now = DateTime.now();
      if (now.difference(lastReport) >= const Duration(milliseconds: 200)) {
        lastReport = now;
        onProgress?.call(done, size);
      }
    }

    try {
      final request = await client.openUrl('GET', Uri.parse(url));
      // GitHub release assets redirect to a CDN; the default follow handles it.
      request.followRedirects = true;
      final response = await request.close().timeout(_idleTimeout);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.drain<void>();
        throw UpdateDownloadException(
          'The release server answered HTTP ${response.statusCode} for $host.',
        );
      }
      final announced = response.contentLength;
      // The size check first, so a wrong-size download says so even when its digest is
      // also wrong — the same order UpdateVerifier uses on the install side.
      if (announced >= 0 && announced != size) {
        await response.drain<void>();
        throw const UpdateDownloadException(
          'The download does not have the expected size.',
        );
      }
      sink = part.openWrite();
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

  /// The manifest names the APK asset; keep only a plain file name out of it.
  static String _safeName(String fileName) => fileName
      .replaceAll('/', ' ')
      .replaceAll('\\', ' ')
      .replaceAll('..', ' ')
      .trim();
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
