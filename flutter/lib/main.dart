import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show FlutterError, LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsFlutterBinding, imageCache, runApp;

import 'app.dart';
import 'box.dart';
import 'ui_engine.dart';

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
  // Single engine (phase 2): this engine drives the FFI kernel directly
  // (`KernelService(this)`, BoxController's default control) and owns the
  // profiles document. No KernelProxy, no second engine, no IPC handshake.
  final controller = BoxController();
  installSingleEngine(controller);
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
