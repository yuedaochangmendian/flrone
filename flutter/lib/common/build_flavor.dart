library;

/// The build edition (`full` or `lite`), set once from the host `ready` payload
/// (BuildConfig.THRONE_FLAVOR). The lite kernel is built without WireGuard, OpenVPN,
/// OpenConnect and naive, so the UI hides those outbound types instead of offering
/// one the kernel cannot run.
String buildFlavor = 'full';

bool get isLiteBuild => buildFlavor == 'lite';

const liteHiddenProtocols = <String>{
  'wireguard',
  'openvpn',
  'openconnect',
  'naive',
};
