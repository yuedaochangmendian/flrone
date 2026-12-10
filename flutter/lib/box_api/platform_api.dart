part of '../box.dart';

extension UrlApi on BoxController {
  Future<bool> openUrl(String url) => act('url.open', {'url': url});
}

extension NotificationPermissionApi on BoxController {
  /// Host notification permission/enablement state: {granted, enabled}.
  Future<Json> notificationPermissionState() async =>
      (await call('notifications.state') ?? const <String, Object?>{}) as Json;

  /// Opens the OS notification settings page for this app.
  Future<void> openNotificationSettings() async {
    await call('notifications.openSettings');
  }
}

extension PermissionsApi on BoxController {
  /// Asks the host for the camera permission before the host's scanner opens.
  Future<bool> ensureCameraPermission() async =>
      await call('permissions.camera') == true;

  /// Opens the host's ZXing scan activity and returns the decoded payload. Multi-frame
  /// symbols are assembled on the host; null means the activity was dismissed.
  Future<String?> scanQrCode() async => await call('scan.qr') as String?;
}

extension DocumentApi on BoxController {
  /// The host's log redactor on its own. A caller assembling a document from
  /// parts redacts the free-text parts here and saves with `redact: false`, so a
  /// section it already made safe is not redacted a second time.
  Future<String> textRedact(String content) async =>
      await call('text.redact', {'content': content}) as String? ?? content;

  Future<dynamic> documentSave(
    String name,
    String content, {
    bool redact = false,
  }) => call('document.save', {
    'name': name,
    'content': content,
    if (redact) 'redact': true,
  });
}

extension AppsApi on BoxController {
  Future<dynamic> appsList(Json args) => call('apps.list', args);

  /// Every installed package the host classifies as a mainland app (package prefix, publisher
  /// certificate country, or component names) — the access screen's smart selection.
  Future<dynamic> appsChina() => call('apps.china');
}

extension AutostartApi on BoxController {
  /// Opens the vendor's autostart screen (MIUI/HyperOS, EMUI/HarmonyOS, ColorOS,
  /// OriginOS, Flyme, ZUI), falling back to the app's own details page. The host
  /// answers with the refreshed settings wire so the battery subtitle follows.
  Future<void> openAutostartSettings() async {
    await call('system.autostart');
  }
}

extension ShareApi on BoxController {
  /// The Android share sheet for one profile link.
  Future<dynamic> shareText(dynamic content) =>
      call('share.text', {'content': content});
}

extension ServiceApi on BoxController {
  /// The dashboard's "restart required" Apply.
  ///
  /// Records the deliberate relaunch in the boot guard before the host kills the process
  /// ([BootStage.restarting]). The badge only exists while the service runs, so the sticky
  /// service may be restarted by Android in the next process; the host gates that automatic
  /// start on the marker, and without the record the previous launch still reads as `running`
  /// — the start is not gated, and a start that crashes the relaunch repeats on every launch.
  /// A deliberate restart is not a failed launch, so the next boot guard decision stays clean.
  Future<bool> restartApp() async {
    try {
      final previous = BootRecord.fromJson(
        preferences[BootGuard.preferenceKey],
      );
      final profileId =
          previous?.profileId ??
          (selectedConfigurationId > 0 ? selectedConfigurationId : null);
      await setPreferences({
        BootGuard.preferenceKey: BootRecord(
          stage: BootStage.restarting,
          profileId: profileId,
          startedAt: DateTime.now().millisecondsSinceEpoch,
          failureCount: previous?.failureCount ?? 0,
        ).encode(),
      });
    } catch (error) {
      // Bookkeeping must never be why the restart fails.
      report(error);
    }
    return serviceReload(restart: true);
  }

  Future<bool> serviceReload({bool restart = false}) async {
    // An AppRestart-level change (the log buffer) only takes effect in a new process. The host's
    // `app.restart` stops the service and relaunches; the channel works in both driver modes.
    if (restart) return await call('app.restart') == true;
    if (kernel.ffiMode) {
      return _kernelOp(
        this,
        () => kernel.reloadService(reason: 'service.reload from the UI'),
      );
    }
    return act('service.reload', restart ? {'restart': true} : null);
  }

  Future<bool> serviceStart() async {
    if (!kernel.ffiMode) {
      // Starting the Android service is what spawns the service engine. The
      // engine auto-starts the core, but the UI still has to attach to it to
      // receive dashboard/rates events — the channel no longer pushes those in
      // FFI mode, so waiting for the port is part of the start.
      if (!await act('service.start')) return false;
      if (kernel.remote) {
        try {
          // attachKernel, not a bare connect: the start's own connect is the
          // path that used to leave a live proxy with no event listener (every
          // driver event silently dropped while `active` reported true).
          await attachKernel(timeout: const Duration(seconds: 10));
        } catch (error) {
          // The engine did not come up in time: unanswered, not refused. The
          // caller keeps its optimistic state and the reconnect loop converges.
          if (kernelUnanswered(error)) rethrow;
          report(error);
          return false;
        }
      }
    }
    return _serviceOp(this, kernel.startService);
  }

  Future<bool> serviceStop() async {
    if (kernel.ffiMode) {
      final stopped = await _serviceOp(this, kernel.stopService);
      if (stopped) return true;
      // The service engine may have gone down with a killed process; the
      // platform channel is still the authority for the Android service.
    }
    return act('service.stop');
  }
}
