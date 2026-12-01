import 'package:flrone/services/connectivity_checker.dart';
import 'package:flrone/services/connectivity_store.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reference snapshot of the pre-refactor switch in
/// `lib/services/connectivity_checker.dart`. The private `_probeSpecs` table
/// is validated through the package-private surface Dart test exposure
/// (`@visibleForTesting` re-export on the checker); the assertions lock the
/// exact table content the refactor must preserve: trace domains, mirrors,
/// fallback URLs, unsupported-region sets and the status-rule probe URLs.
void main() {
  final specs = ConnectivityChecker.probeSpecsForTest;

  final expectedTraceDomains = <String, String>{
    'openai': 'chatgpt.com',
    'claude': 'api.anthropic.com',
    'grok': 'api.x.ai',
    'openrouter': 'openrouter.ai',
    'poe': 'poe.com',
    'suno': 'suno.com',
    'cloudflare': 'api.cloudflare.com',
    'perplexity': 'www.perplexity.ai',
    'crunchyroll': 'crunchyroll.com',
    'missav': 'missav.ws',
    'ehentai': 'e-hentai.org',
    'cloudflarecn': 'www.cloudflare-cn.com',
    'x': 'x.com',
    'discord': 'gateway.discord.gg',
    'v2ex': 'v2ex.com',
    'medium': 'medium.com',
    'stackoverflow': 'stackoverflow.com',
    'quora': 'www.quora.com',
    'gitlab': 'gitlab.com',
    'npm': 'registry.npmjs.org',
    'cdnjs': 'cdnjs.cloudflare.com',
    'unpkg': 'unpkg.com',
    'nodejs': 'nodejs.org',
    'epic': 'store.epicgames.com',
    'ubisoft': 'store.ubisoft.com',
    'humblebundle': 'humblebundle.com',
    'coinbase': 'www.coinbase.com',
    'okx': 'www.okx.com',
    'kraken': 'www.kraken.com',
    'cryptocom': 'crypto.com',
    'phantom': 'phantom.com',
  };

  final expectedStatusUrls = <String, String>{
    'netease':
        'https://necaptcha.nosdn.127.net/ab7f4275c1744aa28e0a8f3a1c58c532.png',
    'douyin': 'https://perfops.byte-test.com/500b-bench.jpg',
    'viutv': 'https://www.viu.com/ott/hk/en/',
    'hoytv': 'https://hoy.tv/',
    'rthk': 'https://www.rthk.hk/',
  };

  test('every trace service keeps its domain', () {
    specs.forEach((id, spec) {
      if (!spec.isCloudflareTrace) return;
      expect(
        expectedTraceDomains[id],
        spec.domain,
        reason: 'trace domain of $id changed',
      );
    });
    expect(specs.keys.toSet(), containsAll(expectedTraceDomains.keys));
  });

  test('mirrors and fallback URL are unchanged', () {
    expect(specs['missav']!.fallbackDomains, ['missav.ai']);
    expect(specs['x']!.fallbackUrl, 'https://x.com/');
    // No other row carries mirrors or a fallback URL.
    specs.forEach((id, spec) {
      if (id == 'missav') return;
      if (spec.isCloudflareTrace) {
        expect(spec.fallbackDomains, isEmpty, reason: id);
      }
      if (id != 'x') {
        expect(spec.fallbackUrl, isNull, reason: id);
      }
    });
  });

  test('unsupported-region sets are unchanged', () {
    final openai = specs['openai']!.unsupported!;
    final claude = specs['claude']!.unsupported!;
    expect(openai, hasLength(18));
    expect(claude, hasLength(20));
    // The sets differ exactly in: claude adds VN/TR, both carry the rest.
    expect(claude.difference(openai), {'VN', 'TR'});
    expect(openai.difference(claude), isEmpty);
    // The sets are shared constants — mutating the table must not mutate them.
    expect(identical(openai, claude), isFalse);
    expect(
      specs['grok']!.unsupported,
      isNull,
      reason: 'services without an unsupported set must keep it null',
    );
  });

  test('status-rule rows keep URL, method and fixed region', () {
    specs.forEach((id, spec) {
      if (spec.isCloudflareTrace) return;
      expect(
        expectedStatusUrls[id],
        spec.url,
        reason: 'probe URL of $id changed',
      );
    });
    expect(specs['netease']!.head, isTrue);
    expect(specs['douyin']!.head, isTrue);
    expect(specs['viutv']!.head, isFalse);
    expect(specs['hoytv']!.head, isFalse);
    expect(specs['rthk']!.head, isFalse);
    expect(specs['netease']!.fixedRegion, 'CN');
    expect(specs['douyin']!.fixedRegion, 'CN');
    expect(specs['viutv']!.fixedRegion, 'HK');
    expect(specs['hoytv']!.fixedRegion, 'HK');
    expect(specs['rthk']!.fixedRegion, 'HK');
    // Region-confirmation is on for exactly the five status rows.
    expect(
      specs.entries
          .where((e) => e.value.status == ProbeSpecStatus.statusCodeAndRegion)
          .map((e) => e.key)
          .toSet(),
      {'netease', 'douyin', 'viutv', 'hoytv', 'rthk'},
    );
    // The China rows report 'CN' even when inconclusive (pre-refactor
    // behaviour); the HK rows only report on success.
    expect(specs['netease']!.unlockedOnlyRegion, isFalse);
    expect(specs['douyin']!.unlockedOnlyRegion, isFalse);
    expect(specs['viutv']!.unlockedOnlyRegion, isTrue);
    expect(specs['hoytv']!.unlockedOnlyRegion, isTrue);
    expect(specs['rthk']!.unlockedOnlyRegion, isTrue);
    // The China rows answer `failed` (no answer) when neither the IP header
    // nor a 200 confirms the probe; the HK rows answer `blocked` (rejection)
    // on a non-200 — the exact pre-refactor status mapping.
    expect(specs['netease']!.inconclusiveStatus, MediaUnlockStatus.failed);
    expect(specs['douyin']!.inconclusiveStatus, MediaUnlockStatus.failed);
    expect(specs['viutv']!.inconclusiveStatus, MediaUnlockStatus.blocked);
    expect(specs['hoytv']!.inconclusiveStatus, MediaUnlockStatus.blocked);
    expect(specs['rthk']!.inconclusiveStatus, MediaUnlockStatus.blocked);
  });

  test('the table covers exactly the homogeneous services', () {
    final listed = connectivityServices.map((s) => s.id).toSet();
    final dedicated = {
      'gemini',
      'netflix',
      'disney',
      'youtube',
      'youtubemusic',
      'spotify',
      'tiktok',
      'bilibili',
      'iqiyi',
      'tencent',
      'alibaba',
      'reddit',
      'telegram',
      'github',
      'wikipedia',
      'apple',
      'onetrust',
      'steam',
      'paypal',
      'mytvsuper',
    };
    expect(
      specs.keys.toSet().difference(listed),
      isEmpty,
      reason: 'table ids must all be listed on the page',
    );
    expect(
      listed.difference(specs.keys.toSet()),
      dedicated,
      reason: 'only the dedicated-function ids may miss a table row',
    );
    expect(specs.keys.toSet().length, listed.length - dedicated.length);
  });
}
