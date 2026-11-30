import '../box_types.dart' show Json, json, rows;

/// The LAN half of the controller's state: the host's LAN snapshot plus the
/// proxy toggle's in-flight flag and the rules that decide what it may do.
/// The controller supplies the live service state through callbacks and keeps
/// its existing public read/write surface; this class owns only the data and
/// the refresh/set operations, with no new dispatch or notification behavior.
class LanState {
  LanState({
    required this.isDisposed,
    required this.isRemote,
    required this.isTransitioning,
    required this.isRunning,
    required this.selectedConfigurationId,
    required this.call,
    required this.report,
    required this.notifyState,
  });

  final bool Function() isDisposed;
  final bool Function() isRemote;
  final bool Function() isTransitioning;
  final bool Function() isRunning;
  final int Function() selectedConfigurationId;
  final Future<dynamic> Function(String method, [Map<String, dynamic>? args])
  call;
  final void Function(Object error) report;
  final void Function() notifyState;

  Json lan = {};
  bool changing = false;

  List<String> get addresses =>
      (lan['addresses'] as List? ?? []).whereType<String>().toList();

  bool get canSetProxy =>
      !isRemote() &&
      !isTransitioning() &&
      !changing &&
      lan['canToggle'] == true &&
      lan['profileId'] == selectedConfigurationId();

  List<String> get proxyEndpoints =>
      isRemote() || !isRunning() || lan['running'] != true
      ? []
      : rows(lan['activeBindings'])
            .expand(
              (binding) =>
                  (binding['endpoints'] as List? ?? []).whereType<String>(),
            )
            .toSet()
            .toList();

  String? get copyText {
    final addresses = this.addresses, endpoints = proxyEndpoints;
    for (final address in addresses) {
      for (final endpoint in endpoints) {
        if (endpoint.startsWith('$address:') ||
            endpoint.startsWith('[$address]:')) {
          return endpoint;
        }
      }
    }
    return endpoints.isNotEmpty
        ? endpoints.first
        : addresses.isNotEmpty
        ? addresses.first
        : null;
  }

  Future<void> refresh() async {
    try {
      final value = await call('dashboard.lan.refresh');
      if (!isDisposed() && value is Map) {
        lan = json(value);
        notifyState();
      }
    } catch (error) {
      report(error);
    }
  }

  Future<bool> setProxy(
    bool enabled, {
    int? port,
    int? profileId,
    String? revision,
  }) async {
    if (!canSetProxy) return false;
    final target = profileId ?? selectedConfigurationId();
    if (target != selectedConfigurationId()) {
      report(StateError('Selected profile changed; reload it before saving'));
      return false;
    }
    changing = true;
    notifyState();
    try {
      final value = json(
        await call('dashboard.lan.set', {
          'profileId': target,
          'revision': revision ?? lan['revision'],
          'enabled': enabled,
          'port': ?port,
        }),
      );
      if (!isDisposed() && !isRemote() && selectedConfigurationId() == target) {
        lan = value;
      }
      return true;
    } catch (error) {
      report(error);
      if (!isDisposed()) await refresh();
      return false;
    } finally {
      changing = false;
      if (!isDisposed()) notifyState();
    }
  }
}
