import '../widgets.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../common/log_level.dart';
import 'notification_rows.dart';

export 'dns_page.dart';

// The Throne settings pages. The controls they build with live in
// components/settings_controls.dart.

// --------------------------------------------------------------------------------------------- inbound

class InboundPage extends ConsumerWidget {
  const InboundPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The capability manifest only knows the API level; whether the system proxy can be
    // written also depends on the service mode, which the dashboard tracks live.
    // Narrow reads: the controls watch their own keys, so the page only needs
    // these two scalars instead of a rebuild on every state event.
    final systemProxyAvailable = ref.watch(
      dashboardLayoutProvider.select((d) => d.systemProxy),
    );
    return BoxPage(
      title: 'Inbound',
      actions: [
        restoreDefaultsAction(context, const [
          'inboundSocksPort',
          'randomInboundPort',
          'allowLan',
          'coreDnsInPort',
          'disableMixedInbound',
          'inboundAuth',
          'inboundUser',
          'inboundPass',
          'appendHttpProxy',
          'httpProxyBypass',
        ]),
      ],
      children: [
        generateSection(
          items: [
            SettingNumber(
              'Mixed port',
              'inboundSocksPort',
              min: 1,
              max: 65535,
              autoRestart: true,
            ),
            SettingToggle('Random inbound port', 'randomInboundPort'),
            SettingToggle('Allow LAN access', 'allowLan', autoRestart: true),
            SettingNumber(
              'DNS inbound port',
              'coreDnsInPort',
              min: 1,
              max: 65535,
              autoRestart: true,
            ),
            SettingToggle(
              'Disable the mixed inbound',
              'disableMixedInbound',
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Inbound authentication'),
          items: [
            SettingToggle(
              'Enable authentication',
              'inboundAuth',
              autoRestart: true,
            ),
            SettingText('Username', 'inboundUser'),
            SettingText('Password', 'inboundPass'),
          ],
        ),
        if (systemProxyAvailable)
          generateSection(
            title: context.tr('System proxy'),
            items: [
              SettingToggle(
                'Append the HTTP proxy',
                'appendHttpProxy',
                autoRestart: true,
              ),
              SettingLines(
                'Proxy bypass',
                'httpProxyBypass',
                hint: 'One host or CIDR per line. Empty means the proxy is applied to every connection.',
              ),
            ],
          ),
      ],
    );
  }
}

// ------------------------------------------------------------------------------------------------- tun

class TunPage extends ConsumerWidget {
  const TunPage({super.key});
  // The conditional "Private ranges" row must rebuild when the toggle flips;
  // `ref.read` left it stale until the page was reopened.
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowBypass = ref.watch(
      settingsProvider.select((s) => s['allowBypass'] == true),
    );
    return BoxPage(
      title: 'TUN',
      actions: [
        // One key per row this page renders: a row the list omits keeps its
        // value through a "Restore defaults", which reads as the button being
        // broken (the TUN address rows were added back without their keys).
        restoreDefaultsAction(context, const [
          'vpnMtu',
          'vpnIpv6',
          'allowBypass',
          'vpnPrivateRanges',
          'enableTunRouting',
          'vpnAllowBypass',
          'vpnTunIpv4Cidr',
          'vpnTunIpv6Cidr',
        ]),
      ],
      children: [
        generateSection(
          items: [
            SettingNumber(
              'MTU',
              'vpnMtu',
              min: 1000,
              max: 10000,
              autoRestart: true,
            ),
            SettingToggle('TUN IPv6', 'vpnIpv6', autoRestart: true),
          ],
        ),
        generateSection(
          title: context.tr('Routing'),
          items: [
            SettingToggle(
              'Bypass private ranges',
              'allowBypass',
              autoRestart: true,
            ),
            if (allowBypass)
              SettingLines(
                'Private ranges',
                'vpnPrivateRanges',
                hint: 'One CIDR per line. These are reached directly instead of through the tunnel.',
              ),
            SettingToggle('Route through TUN', 'enableTunRouting'),
            SettingToggle(
              'Allow VPN bypass',
              'vpnAllowBypass',
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('TUN address'),
          items: [
            SettingText('TUN IPv4 CIDR', 'vpnTunIpv4Cidr'),
            SettingText('TUN IPv6 CIDR', 'vpnTunIpv6Cidr'),
          ],
        ),
      ],
    );
  }
}

// --------------------------------------------------------------------------------------- notification

/// The notification's own page. These rows sat under Appearance because upstream
/// groups them there (`settings_appearance.xml`), but what they configure is the
/// service notification, not how the app looks — so they stand at the same level
/// as the other settings pages.
class NotificationPage extends StatelessWidget {
  const NotificationPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BoxPage(
      title: 'Notification',
      children: [
        generateSection(
          items: [
            const NotificationPermissionRow(),
            const SettingToggle(
              'Show group name in the notification',
              'showGroupInNotification',
              restart: false,
            ),
            const SettingToggle(
              'Show direct speed',
              'showDirectSpeed',
              restart: false,
            ),
            const NotificationActionsSetting(),
            // The OEM keep-alive switch (Bettbox's high-priority channel); the
            // row confirms before it raises the notification's importance.
            const NotificationHighPrioritySetting(),
          ],
        ),
      ],
    );
  }
}

// --------------------------------------------------------------------------------------------- routing
//
// The routing screens live in pages/routing_page.dart and the editor
// pages beside it; this file keeps the non-route settings surfaces.

// ------------------------------------------------------------------------------------------------ core

class CorePage extends ConsumerWidget {
  const CorePage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (clashApi, boxApi) = ref.watch(
      settingsProvider.select(
        (settings) => (
          settings['clashApiEnabled'] == true,
          settings['boxApiEnabled'] == true,
        ),
      ),
    );
    final coreVersion = ref.watch(coreVersionProvider);
    final coreRef = ref.watch(coreRefShortProvider);
    return BoxPage(
      title: 'Core',
      actions: [
        restoreDefaultsAction(context, const [
          'skipCert',
          'useMozillaCerts',
          'clashApiEnabled',
          'clashApiPort',
          'clashApiListenAddr',
          'clashApiSecret',
          'boxApiEnabled',
          'boxApiPort',
          'boxApiSecret',
          'enableNtp',
          'ntpServerAddress',
          // The Logging section's own row; it was missing, so a restore left
          // the log level at whatever the user had picked.
          'logLevel',
        ]),
      ],
      children: [
        // The log level is owned by General → Logs now (the log page's own
        // recording-level picker is gone); the log buffer keeps the host default.
        // The categories and their order are otherwise Throne's settings_core.
        generateSection(
          title: context.tr('Logging'),
          items: [
            // Upstream keeps the recording level on Core (`settings_core.xml`).
            SettingChoice<String>(
              'Log level',
              'logLevel',
              options: coreLogLevels,
              text: (value) => value,
              autoRestart: true,
            ),
          ],
        ),
        generateSection(
          title: context.tr('Version'),
          items: [
            ListItem(
              title: Text(context.tr('Core version')),
              subtitle: Text(
                [
                  coreVersion,
                  coreRef,
                ].where((part) => part.isNotEmpty).join(' · '),
              ),
            ),
          ],
        ),
        generateSection(
          title: context.tr('Clash API'),
          items: [
            SettingToggle(
              'Enable Clash API',
              'clashApiEnabled',
              autoRestart: true,
            ),
            if (clashApi) ...[
              SettingNumber(
                'Port',
                'clashApiPort',
                min: 1,
                max: 65535,
                autoRestart: true,
              ),
              SettingText('Listen address', 'clashApiListenAddr'),
              // The host generates and persists a secret when this is cleared while the API is on
              // (ControllerSecret: an open controller always has one). The save answers with the whole
              // settings wire, so the generated value appears here without a second read.
              SettingText(
                'Secret',
                'clashApiSecret',
                hint: 'Generated when empty',
              ),
            ],
          ],
        ),
        generateSection(
          title: context.tr('API dashboard'),
          items: [
            SettingToggle(
              'Enable core API',
              'boxApiEnabled',
              autoRestart: true,
            ),
            if (boxApi) ...[
              SettingNumber(
                'Port',
                'boxApiPort',
                min: 1,
                max: 65535,
                autoRestart: true,
              ),
              SettingText('Secret', 'boxApiSecret'),
            ],
          ],
        ),
        generateSection(
          title: context.tr('Security'),
          items: [
            SettingToggle('Skip certificate verification', 'skipCert'),
            SettingToggle('Use the Mozilla root store', 'useMozillaCerts'),
          ],
        ),
        generateSection(
          title: context.tr('NTP'),
          items: [
            SettingToggle('Enable NTP', 'enableNtp', autoRestart: true),
            SettingText('NTP server', 'ntpServerAddress'),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------------------------- testing
//
// The testing parameters (and the node/speed/traffic/exit controls behind them) are the network
// toolbox now (pages/network_toolbox.dart). The speed-test modes stay here because the test panel
// reaches them through widgets.dart.

const speedTestModes = [0, 1, 2, 3, 4];

String speedTestModeName(int value) => switch (value) {
  1 => 'Download',
  2 => 'Upload',
  3 => 'Simple download',
  4 => 'Country',
  _ => 'Download and upload',
};

// ------------------------------------------------------------------------------------------ node presets

const muxProtocols = ['h2mux', 'smux', 'yamux'];
const muxModes = ['max_streams', 'max_connections'];
const fragmentImplementations = ['built-in', 'custom'];
const utlsFingerprints = [
  '',
  'chrome',
  'firefox',
  'edge',
  'safari',
  '360',
  'qq',
  'ios',
  'android',
  'random',
  'randomized',
  'unsafe',
];

/// The defaults the importer stamps on the nodes it builds — Mux, fragment, TLS tricks,
/// HTTP/2 tuning and the QUIC dialer. A running configuration is never rebuilt from these;
/// they apply to the next import or creation, exactly as the native preset screen does.
class PresetsPage extends ConsumerWidget {
  const PresetsPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (muxMode, fragmentImplementation, fingerprint, muxBrutal) = ref.watch(
      settingsProvider.select(
        (settings) => (
          settings['muxMode']?.toString() ?? 'max_streams',
          settings['fragmentImplementation'],
          settings['utlsFingerprint']?.toString() ?? '',
          settings['muxBrutal'] == true,
        ),
      ),
    );
    final fragmentCustom = fragmentImplementation == 'custom';
    final fingerprints = utlsFingerprints.contains(fingerprint)
        ? utlsFingerprints
        : [fingerprint, ...utlsFingerprints];
    return BoxPage(
      title: 'Node presets',
      actions: [
        restoreDefaultsAction(context, const [
          'muxProtocol',
          'muxMode',
          'muxConcurrency',
          'muxMaxConnections',
          'muxMinStreams',
          'muxPadding',
          'muxDefaultOn',
          'muxBrutal',
          'muxBrutalUpMbps',
          'muxBrutalDownMbps',
          'h2IdleTimeout',
          'h2KeepAlivePeriod',
          'h2StreamReceiveWindow',
          'h2ConnectionReceiveWindow',
          'h2MaxConcurrentStreams',
          'quicInitialPacketSize',
          'quicDisablePathMtuDiscovery',
          'fragmentDefaultOn',
          'fragmentImplementation',
          'fragmentSize',
          'fragmentSleep',
          // The TLS tricks switch is gone (the pinned kernel has no tls_tricks
          // field), so its key had no row left to restore. The three TLS spoof
          // rows that replaced it were missing here, which left them untouched by
          // a restore.
          'tlsSpoofDefaultOn',
          'tlsSpoof',
          'tlsSpoofMethod',
          'utlsFingerprint',
        ]),
      ],
      children: [
        generateSection(
          title: context.tr('Mux'),
          items: [
            SettingChoice<String>(
              'Mux protocol',
              'muxProtocol',
              options: muxProtocols,
              text: (value) => value,
            ),
            SettingChoice<String>(
              'Mux mode',
              'muxMode',
              options: muxModes,
              text: _muxModeName,
            ),
            if (muxMode == 'max_connections')
              SettingNumber('Mux max connections', 'muxMaxConnections', min: 1)
            else
              SettingNumber('Mux concurrency', 'muxConcurrency', min: 1),
            if (muxMode == 'max_connections')
              SettingNumber('Mux min streams', 'muxMinStreams', min: 0),
            SettingToggle('Mux padding', 'muxPadding'),
            SettingToggle('Enable Mux by default', 'muxDefaultOn'),
            SettingToggle('Brutal congestion', 'muxBrutal'),
            if (muxBrutal) ...[
              SettingNumber('Brutal upload', 'muxBrutalUpMbps', min: 0),
              SettingNumber('Brutal download', 'muxBrutalDownMbps', min: 0),
            ],
          ],
        ),
        // Throne keeps these on the preset screen as the importer's defaults.
        // The receive windows are size strings, not integers, so they are text.
        generateSection(
          // One group, as Throne names it: these h2_* values are the QUIC dialer's
          // fallbacks in this kernel (config_build_quic.go), so separate "HTTP/2"
          // and "QUIC" sections would misdescribe what they do.
          title: context.tr('HTTP/2 and QUIC'),
          items: [
            SettingText('Idle timeout', 'h2IdleTimeout'),
            SettingText('Keep-alive period', 'h2KeepAlivePeriod'),
            SettingText('Stream receive window', 'h2StreamReceiveWindow'),
            SettingText(
              'Connection receive window',
              'h2ConnectionReceiveWindow',
            ),
            SettingNumber(
              'Max concurrent streams',
              'h2MaxConcurrentStreams',
              min: 0,
            ),
            SettingNumber(
              'Initial packet size',
              'quicInitialPacketSize',
              min: 0,
            ),
            SettingToggle(
              'Disable path MTU discovery',
              'quicDisablePathMtuDiscovery',
            ),
          ],
        ),
        generateSection(
          title: context.tr('Fragment'),
          items: [
            SettingChoice<String>(
              'Fragment implementation',
              'fragmentImplementation',
              options: fragmentImplementations,
              text: _fragmentImplementationName,
            ),
            SettingText(
              'Fragment size',
              'fragmentSize',
              enabled: fragmentCustom,
              hint: 'custom only: e.g. 10-100, empty uses the built-in range',
            ),
            SettingText(
              'Fragment sleep',
              'fragmentSleep',
              enabled: fragmentCustom,
              hint: 'custom only: e.g. 2-5, empty uses the built-in range',
            ),
            SettingToggle('Fragment by default', 'fragmentDefaultOn'),
          ],
        ),
        generateSection(
          title: context.tr('TLS tricks'),
          items: [
            // "TLS tricks by default" is gone: the pinned kernel has no tls_tricks
            // field, so the switch promised a change that could never happen.
            // The kernel carries these on a rule action
            // (option/rule_action.go: tls_spoof / tls_spoof_method).
            SettingToggle('TLS spoof by default', 'tlsSpoofDefaultOn'),
            SettingText('TLS spoof', 'tlsSpoof'),
            SettingChoice<String>(
              'TLS spoof method',
              'tlsSpoofMethod',
              options: tlsSpoofMethods,
              text: _tlsSpoofMethodName,
            ),
          ],
        ),
        generateSection(
          title: context.tr('uTLS'),
          items: [
            SettingChoice<String>(
              'uTLS fingerprint',
              'utlsFingerprint',
              options: fingerprints,
              text: _utlsFingerprintName,
            ),
          ],
        ),
      ],
    );
  }
}

String _muxModeName(String value) =>
    value == 'max_connections' ? 'Max connections' : 'Max streams';

String _fragmentImplementationName(String value) =>
    value == 'custom' ? 'Custom (dialer)' : 'Built-in (sing-box)';

String _utlsFingerprintName(String value) => value.isEmpty ? 'Default' : value;

// ---------------------------------------------------------------------------------------- subscriptions

class SubscriptionPage extends ConsumerWidget {
  const SubscriptionPage({super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final autoUpdate = ref.watch(
      settingsProvider.select((s) => s['subAutoUpdateEnabled'] == true),
    );
    return BoxPage(
      title: 'Subscriptions',
      actions: [
        restoreDefaultsAction(context, const [
          'userAgent',
          'netUseProxy',
          'netInsecure',
          'subSendHwid',
          'subAutoUpdateEnabled',
          'subAutoUpdateMinutes',
          'subRespectServerInterval',
          'allowStoppingActiveProfile',
        ]),
      ],
      children: [
        generateSection(
          title: context.tr('Request'),
          items: [
            SettingText(
              'User agent',
              'userAgent',
              hint: 'empty means the built-in user agent',
            ),
            SettingToggle('Fetch through the proxy', 'netUseProxy'),
            SettingToggle('Allow insecure TLS', 'netInsecure'),
            SettingToggle('Send device identifier', 'subSendHwid'),
          ],
        ),
        generateSection(
          title: context.tr('Automatic updates'),
          items: [
            SettingToggle('Update subscriptions', 'subAutoUpdateEnabled'),
            if (autoUpdate)
              SettingNumber(
                'Update interval',
                'subAutoUpdateMinutes',
                min: 30,
                unit: 'min',
              ),
            SettingToggle(
              'Respect the server interval',
              'subRespectServerInterval',
            ),
          ],
        ),
        generateSection(
          title: context.tr('Updating'),
          items: [
            SettingToggle(
              'Allow stopping the running profile',
              'allowStoppingActiveProfile',
            ),
          ],
        ),
      ],
    );
  }
}

// Update settings moved to the About page (pages/about_page.dart), beside the
// version badge; there is no longer a separate Updates settings page.

/// The kernel's tls_spoof_method enum (option/rule_action.go). Empty means the
/// kernel's own default.
const tlsSpoofMethods = [
  '',
  'wrong-sequence',
  'wrong-checksum',
  'wrong-ack',
  'wrong-md5',
  'wrong-timestamp',
];

String _tlsSpoofMethodName(String value) => value.isEmpty ? 'Default' : value;
