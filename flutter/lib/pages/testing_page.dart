// Upstream `settings_testing.xml`: the URL test, exit-country lookup, speed
// test and service-check parameters. The two test tools themselves are entries
// here, so a parameter and the screen that reads it stay one tap apart.

import '../widgets.dart';
import '../components/tool_icon.dart';
import 'compound_test_page.dart';
import 'connectivity/connectivity_page.dart';
import '../common/speed_test_modes.dart';
import 'speed_test_page.dart';

const exitLookupProviders = [
  'auto',
  'ip-api',
  'ipwho',
  'ipinfo',
  'ipapi-co',
  'freeipapi',
];

/// ip-api's free endpoint is plain HTTP: name that in the picker instead of
/// letting the choice look like it did nothing.
String exitLookupProviderName(String value) =>
    value == 'ip-api' ? 'Lookup provider cleartext' : value;

class TestingPage extends StatelessWidget {
  const TestingPage({super.key});

  @override
  Widget build(BuildContext context) => BoxPage(
    title: 'Testing',
    actions: [
      restoreDefaultsAction(context, const [
        'testUrl',
        'directTestUrl',
        'exitCountryLookup',
        'exitLookupProvider',
        'speedTestMode',
        'speedTestTimeoutMs',
        'simpleDlUrl',
        'compoundTestUrl',
        'compoundTestSpeed',
        'compoundTestServices',
        'compoundTestRemoveUnavailable',
      ]),
    ],
    children: [
      generateSection(
        title: context.tr('Tools'),
        items: [
          ToolEntry(
            glyph: AppGlyphs.speed,
            color: ToolColors.blue,
            title: context.tr('Speed test'),
            page: const SpeedTestPage(),
          ),
          ToolEntry(
            glyph: AppGlyphs.link,
            color: ToolColors.cyan,
            title: context.tr('Connectivity test'),
            page: const ConnectivityPage(),
          ),
          ToolEntry(
            glyph: AppGlyphs.bolt,
            color: ToolColors.purple,
            title: context.tr('Compound test'),
            page: const CompoundTestPage(),
          ),
        ],
      ),
      generateSection(
        title: context.tr('URL test'),
        items: [
          SettingText('Test URL', 'testUrl'),
          SettingText('Direct test URL', 'directTestUrl'),
        ],
      ),
      generateSection(
        title: context.tr('Exit detection'),
        items: [
          SettingToggle('Look up exit country', 'exitCountryLookup'),
          SettingChoice<String>(
            'Lookup provider',
            'exitLookupProvider',
            options: exitLookupProviders,
            text: exitLookupProviderName,
          ),
        ],
      ),
      generateSection(
        title: context.tr('Speed test settings'),
        items: [
          SettingChoice<int>(
            'Speed test mode',
            'speedTestMode',
            options: speedTestModes,
            text: speedTestModeName,
          ),
          SettingNumber(
            'Speed test timeout',
            'speedTestTimeoutMs',
            min: 1000,
            max: 120000,
          ),
          SettingText('Simple download URL', 'simpleDlUrl'),
        ],
      ),
      // Upstream's compound test: which steps one run performs
      // (`compound_test_*`, dialog_compound_test.cpp).
      generateSection(
        title: context.tr('Compound test'),
        items: [
          SettingToggle('URL test', 'compoundTestUrl'),
          SettingToggle('Speed test', 'compoundTestSpeed'),
          SettingToggle('Service check', 'compoundTestServices'),
          SettingToggle(
            'Remove unavailable nodes',
            'compoundTestRemoveUnavailable',
          ),
        ],
        footer: context.tr(
          'The steps one compound run performs, in this order.',
        ),
      ),
    ],
  );
}
