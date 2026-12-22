import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/box_providers.dart';
import '../widgets.dart';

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
