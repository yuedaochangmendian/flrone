import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart'
    show
        FlutterError,
        LicenseRegistry,
        LicenseEntryWithLineBreaks,
        debugPrint;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart'
    show WidgetsFlutterBinding, imageCache, runApp;

import 'app.dart';
import 'box.dart';
import 'core/kernel_proxy.dart';
import 'core/kernel_service.dart';
import 'core/native_core_bridge.dart';
import 'service_entry.dart' as service;
import 'ui_engine.dart';

/// The second Flutter engine (`ServiceEngineManager.ensureStarted`) runs this
/// by name. It must live in the root library: a library only imported by an
/// unreachable file is not part of the AOT snapshot, so the entrypoint would
/// be missing at runtime. The `vm:entry-point` pragma keeps it past tree-shaking.
///
/// The entrypoint stays while the service-engine fallback exists: a process
/// that already owns a service engine (a prewarm won the race, or a tile/boot
/// start created it) must keep it. A cold UI with no service owner chooses the
/// native single-engine path below and never creates this engine.
@pragma('vm:entry-point')
Future<void> serviceMain(List<String> args) => service.serviceMain(args);

/// Asks Kotlin which kernel owner this process has. The native bridge is
/// attached by the Activity before the first frame; a very short retry closes
/// the configure/bridge race without delaying the first frame meaningfully.
Future<String> _ownerKind(NativeCoreBridge native) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      return await native.ownerKind();
    } catch (_) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  return 'none';
}

/// Declares native UI ownership, retrying the channel handshake. False means
/// the bridge never came up: the proxy path is then the safe choice, because a
/// service prewarm could otherwise create the second engine.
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
    }.entries) {
      yield LicenseEntryWithLineBreaks([
        entry.key,
      ], await rootBundle.loadString('assets/licenses/${entry.value}'));
    }
  });
  // Cap the decoded-image cache so a long session cannot grow it without bound.
  imageCache.maximumSizeBytes = 50 << 20;
  late final BoxController controller;
  // Which engine owns the kernel is decided once, before the first frame:
  //   * an already-live service engine owns the tunnel; the UI must become its
  //     proxy, never create a second core;
  //   * otherwise this UI engine takes native ownership through the process
  //     owner. Its handle survives this engine, and the service engine is
  //     suppressed for the rest of the process.
  final native = NativeCoreBridge();
  final owner = await _ownerKind(native);
  final useNative = owner != 'service' && await _declareNativeUi(native);
  if (!useNative) {
    // A service engine already owns this process. Clear any stale native-mode
    // flag from an earlier UI session so BaseService keeps the service start
    // path; the proxy is the only writer for that running tunnel.
    try {
      await native.setUiMode(false);
    } catch (_) {
      // The proxy still works; a stale flag is cleared on the next attach.
    }
    final proxy = KernelProxy();
    controller = BoxController(
      kernelControl: proxy,
      // W1: this engine is the OWNER of documents/profiles.json now. Every
      // structural document write is relayed to the local owner (set up by
      // installDocumentOwner below) — the cross-engine profiles.relay hop is
      // retired from this path.
      documentRelay: null,
    );
    // Transport lag (send stamp to receive): the only window that covers the
    // receiving isolate's deserialization of a service-engine message.
    proxy.diagnose = (text) => unawaited(
      controller.call('log.note', {'text': text}).then((_) {}, onError: (_) {}),
    );
  } else {
    // The native owner is the one core in this process. The service engine is
    // suppressed before it can prewarm; a fresh UI engine has no handle yet,
    // while a reopened UI adopts the one a tile/boot/previous UI started.
    controller = BoxController(
      nativeStart: nativeStartViaBridge(native),
      nativeStop: () async {
        await native.nativeClose();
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
        // KitKat-era `driver.ready`: the host's ffiMode must be true before
        // the first start's status/rates consumers consult it. The arm is the
        // same one the service engine uses; a failure is a breadcrumb only.
        try {
          await controller.call('driver.ready', <String, dynamic>{'ready': true});
        } catch (error) {
          debugPrint('main: driver.ready push failed: $error');
        }
        // No ServiceBridge exists on the native path: install the
        // platform→Dart reload/stop callbacks on this engine.
        try {
          await controller.call('kernel.bindUiKernel');
        } catch (error) {
          debugPrint('main: kernel callback bind failed: $error');
        }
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
  // One ProviderScope overrides the box controller with the very same instance
  // BoxScope hands out. It lives inside BoxApp (not only in main) so every page
  // that pumps a BoxApp in tests inherits the same scope, and the root never
  // becomes a second source of truth: nothing writes back to Riverpod.
  runApp(BoxApp(controller: controller));
}
