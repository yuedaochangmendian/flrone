import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show FlutterError, LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsFlutterBinding, imageCache, runApp;

import 'app.dart';
import 'box.dart';
import 'core/kernel_proxy.dart';
import 'service_entry.dart' as service;

/// The second Flutter engine (`ServiceEngineManager.ensureStarted`) runs this
/// by name. It must live in the root library: a library only imported by an
/// unreachable file is not part of the AOT snapshot, so the entrypoint would
/// be missing at runtime. The `vm:entry-point` pragma keeps it past tree-shaking.
@pragma('vm:entry-point')
Future<void> serviceMain(List<String> args) => service.serviceMain(args);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  LicenseRegistry.addLicense(() async* {
    for (final entry in const {
      'FlClash': 'LICENSE',
      'cilium/ebpf': 'cilium-ebpf-LICENSE',
      'ulikunitz/xz': 'xz-LICENSE',
      'JetBrains Mono': 'JetBrainsMono-OFL.txt',
      'Twemoji (Mozilla)': 'Twemoji-Mozilla.txt',
    }.entries) {
      yield LicenseEntryWithLineBreaks([
        entry.key,
      ], await rootBundle.loadString('assets/licenses/${entry.value}'));
    }
  });
  // Cap the decoded-image cache so a long session cannot grow it without bound.
  imageCache.maximumSizeBytes = 50 << 20;
  // Attach to the service engine without blocking the first frame: an already
  // running tunnel is found immediately, and a cold start with no engine simply
  // stays on the channel until the user connects (serviceStart waits for the port).
  final proxy = KernelProxy();
  late final BoxController controller;
  controller = BoxController(
    kernelControl: proxy,
    // S6: the UI engine is a read-only view of documents/profiles.json. Every
    // structural document write is relayed through Kotlin's owner writer to the
    // service engine's kernelWorker (the single owner). Kotlin forwards the op
    // opaquely; no profile logic lives in Kotlin.
    documentRelay: (method, args) => controller.call(
      'profiles.relay',
      <String, dynamic>{'method': method, 'args': args},
    ),
  );
  // Transport lag (send stamp to receive): the only window that covers the
  // receiving isolate's deserialization of a service-engine message.
  proxy.diagnose = (text) => unawaited(
    controller.call('log.note', {'text': text}).then((_) {}, onError: (_) {}),
  );
  // Framework and engine errors reach the same banner the bridge uses, instead
  // of only going to logcat where the user never sees them.
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    controller.report(details.exception);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    controller.report(error);
    return true;
  };
  // One ProviderScope overrides the box controller with the very same instance
  // BoxScope hands out. It lives inside BoxApp (not only in main) so every page
  // that pumps a BoxApp in tests inherits the same scope, and the root never
  // becomes a second source of truth: nothing writes back to Riverpod.
  runApp(BoxApp(controller: controller));
}
