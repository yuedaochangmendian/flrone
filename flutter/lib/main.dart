import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show FlutterError, LicenseRegistry, LicenseEntryWithLineBreaks, debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsFlutterBinding, imageCache, runApp;

import 'app.dart';
import 'box.dart';
import 'core/kernel_service.dart';
import 'core/native_core_bridge.dart';
import 'ui_engine.dart';

/// Declares native UI ownership before any start work. The bridge is attached
/// by the Activity before the first frame; a short retry closes that race. A
/// failure is reported by the first start rather than falling back to a second
/// engine — there is none.
Future<bool> _declareNativeUi(NativeCoreBridge native) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      return await native.setUiMode(true);
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  return false;
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  LicenseRegistry.addLicense(() async* {
    for (final entry in const {
      'FlClash': 'LICENSE',
      'cilium/ebpf': 'cilium-ebpf-LICENSE',
      'ulikunitz/xz': 'xz-LICENSE',
      'JetBrains Mono': 'JetBrainsMono-OFL.txt',
      'Twemoji (Mozilla)': 'Twemoji-Mozilla.txt',
      'circle_flags': 'circle_flags-LICENSE.txt',
    }.entries) {
      yield LicenseEntryWithLineBreaks([
        entry.key,
      ], await rootBundle.loadString('assets/licenses/${entry.value}'));
    }
  });
  // Cap the decoded-image cache so a long session cannot grow it without bound.
  imageCache.maximumSizeBytes = 50 << 20;
  // The process has exactly one kernel owner: NativeCoreOwner. This engine
  // adopts an already-running handle (a tile/boot/previous UI) or starts one
  // through the native owner on the first start. There is no proxy fallback.
  final native = NativeCoreBridge();
  await _declareNativeUi(native);
  final controller = BoxController(
    nativeStart: nativeStartViaBridge(native),
    nativeStop: (handle) async {
      await native.nativeClose(handle: handle);
    },
  );
  final kernel = controller.kernel;
  if (kernel is KernelService) {
    var attached = false;
    try {
      final handle = await native.nativeHandle();
      if (handle > 0) {
        attached = await kernel.adopt(handle, ownsHandle: false);
      } else {
        await kernel.initialize();
        attached = kernel.driverReady;
      }
    } catch (error) {
      controller.report(error);
    }
    if (attached) {
      // The host's ffiMode must be true before the first start's status/rates
      // consumers consult it. The arm is the same one the service engine used.
      try {
        await controller.call('driver.ready', <String, dynamic>{'ready': true});
      } catch (error) {
        debugPrint('main: driver.ready push failed: $error');
      }
      // Install the platform→Dart reload/stop callbacks on this engine.
      try {
        await controller.call('kernel.bindUiKernel');
      } catch (error) {
        debugPrint('main: kernel callback bind failed: $error');
      }
    }
  }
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
  // The document owner must exist before the first Kotlin write can arrive:
  // FlronePlatformBridge.attach() (host side) elects this engine at startup,
  // and a catalog write racing the first frame would otherwise find no
  // profiles_doc handler and fail closed.
  installDocumentOwner(controller);
  // The process owns the controller, not the widget tree: a rebuilt or replaced
  // BoxApp reuses this instance, and only an explicit owner.dispose() (or
  // process death) closes it, after the shell's own teardown has finished.
  final appOwner = AppControllerOwner(controller);
  // One ProviderScope overrides the box controller with the very same instance
  // BoxScope hands out. It lives inside BoxApp (not only in main) so every page
  // that pumps a BoxApp in tests inherits the same scope, and the root never
  // becomes a second source of truth: nothing writes back to Riverpod.
  runApp(BoxApp(controller: controller, owner: appOwner));
}
