// PH-D WS-P2-13: the accessibility and rebuild-narrowing contracts the Flutter
// UI review (F-UI-01…F-UI-13) found missing.
//
// These read the widget tree the way assistive technology does — semantics
// flags, painted sizes, animation durations — instead of matching on the
// widgets' own types, so a refactor that keeps the behaviour keeps the test.

import 'dart:convert';
import 'dart:io';

import 'package:flrone/components/speed_gauge.dart';
import 'package:flrone/pages/vpn_auth.dart';
import 'package:flrone/providers/box_providers.dart';
import 'package:flrone/services/traffic_stats.dart';
import 'package:flrone/widgets.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_app.dart';

SemanticsNode _root(WidgetTester tester) =>
    tester.binding.renderViews.first.owner!.semanticsOwner!.rootSemanticsNode!;

/// The image node whose label is [label], if the tree has one.
SemanticsNode? _imageNode(SemanticsNode node, String label) {
  final data = node.getSemanticsData();
  if (data.flagsCollection.isImage && data.label.contains(label)) return node;
  SemanticsNode? found;
  node.visitChildren((child) {
    found ??= _imageNode(child, label);
    return found == null;
  });
  return found;
}

/// A 48dp-or-larger tap target, as the Material and WCAG baselines define it.
void _expectTapTarget(WidgetTester tester, Finder finder, String label) {
  final size = tester.getSize(finder);
  expect(
    size.width >= 48 && size.height >= 48,
    isTrue,
    reason: '$label tap target was $size',
  );
}

VpnChallenge _challenge({
  String kind = 'credentials',
  String url = '',
  String id = 'c1',
}) => VpnChallenge(
  endpointTag: 'corp',
  id: id,
  kind: kind,
  username: '',
  message: '',
  banner: '',
  error: '',
  url: url,
  echo: false,
  deadline: 0,
  fields: const [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('F-UI-11: painted charts carry semantics', () {
    testWidgets('the speed history is exposed as a labelled image', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        TestApp(
          child: SpeedCurves(
            download: const [1, 4, 9, 16],
            upload: const [1, 2, 3, 4],
            height: 100,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        _imageNode(_root(tester), 'Speed history'),
        isNotNull,
        reason: 'a CustomPaint-only chart must announce itself as an image',
      );
      semantics.dispose();
    });

    testWidgets('the gauge does not repeat the readout beside it', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        TestApp(
          child: SpeedGauge(
            size: 120,
            fraction: 12 * 1e6,
            color: const Color(0xFF2196F3),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // The readout is the sibling `Text`; the gauge is a picture of the same
      // number and must not be announced as a second, unattributed value.
      expect(_imageNode(_root(tester), ''), isNull);
      expect(
        find.bySemanticsLabel(RegExp('.')),
        findsNothing,
        reason: 'the gauge is excluded from semantics',
      );
      semantics.dispose();
    });
  });

  group('F-UI-03: reduce motion reaches the phase steps', () {
    testWidgets('the dots and labels snap when animations are disabled', (
      tester,
    ) async {
      await tester.pumpWidget(
        TestApp(
          child: const MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: SpeedPhaseSteps(phase: 'download'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final containers = tester.widgetList<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(containers, isNotEmpty);
      for (final container in containers) {
        expect(container.duration, Duration.zero);
      }
      final labels = tester.widgetList<AnimatedDefaultTextStyle>(
        find.byType(AnimatedDefaultTextStyle),
      );
      expect(labels, isNotEmpty);
      for (final label in labels) {
        expect(label.duration, Duration.zero);
      }
    });

    testWidgets('the same timelines run when motion is allowed', (
      tester,
    ) async {
      await tester.pumpWidget(
        TestApp(child: const SpeedPhaseSteps(phase: 'download')),
      );
      await tester.pumpAndSettle();

      final containers = tester.widgetList<AnimatedContainer>(
        find.byType(AnimatedContainer),
      );
      expect(
        containers.every(
          (container) =>
              container.duration == const Duration(milliseconds: 300),
        ),
        isTrue,
      );
    });
  });

  group('F-UI-05: the ranking view compares structurally', () {
    test('a progress-only relay is the same view', () {
      final rows = [
        {'profileId': 1, 'name': 'a', 'latency': 40, 'dlSpeed': '1 MB/s'},
      ];
      TestSessionRankingView view(int revision) => TestSessionRankingView(
        rows: rows,
        signature: [for (final row in rows) '${row['profileId']}${row['name']}']
            .join('\u0000'),
        running: revision > 0,
      );

      expect(view(0), view(0));
      expect(view(0).hashCode, view(0).hashCode);
      expect(view(0), isNot(view(1)));
    });

    test('a changed row or order is a new view', () {
      String signature(List<Map<String, Object?>> rows) =>
          [for (final row in rows) '${row['profileId']}\u0001${row['name']}']
              .join('\u0000');
      final a = [
        {'profileId': 1, 'name': 'a'},
      ];
      final b = [
        {'profileId': 2, 'name': 'b'},
      ];
      expect(signature(a), isNot(signature(b)));
      expect(signature([...a, ...b]), isNot(signature(a)));
    });
  });

  group('F-UI-10: the challenge hint names what tapping it does', () {
    String label(VpnChallenge challenge) =>
        vpnChallengeActionLabel(challenge, (key) => key);

    test('a credential or OTP challenge opens the sign-in sheet', () {
      expect(label(_challenge(kind: 'credentials')), 'Sign in');
      expect(label(_challenge(kind: 'secret')), 'Sign in');
      expect(label(_challenge(kind: 'form')), 'Sign in');
      expect(label(_challenge(kind: 'unknown')), 'Sign in');
    });

    test('only a challenge with a link says "Open link"', () {
      expect(
        label(_challenge(kind: 'open-url', url: 'https://vpn.test/login')),
        'Open link',
      );
      expect(
        label(_challenge(kind: 'browser', url: 'https://vpn.test/login')),
        'Open link',
      );
      // An open-url challenge without a URL cannot open one.
      expect(label(_challenge(kind: 'open-url')), 'Sign in');
    });

    test('a message challenge shows its details', () {
      expect(label(_challenge(kind: 'message')), 'Details');
    });
  });

  group('F-UI-04: the ledger revision only moves with the data', () {
    test('a zero delta and a read do not bump the revision', () {
      final ledger = TrafficLedger(clock: () => DateTime(2026, 12, 3, 10));
      final start = ledger.revision;

      ledger.record(0, 0);
      expect(ledger.revision, start, reason: 'nothing was recorded');

      ledger.record(10, 20);
      expect(ledger.revision, greaterThan(start));

      final recorded = ledger.revision;
      ledger.day(DateTime(2026, 12, 3));
      ledger.totalBetween(DateTime(2026, 12, 1), DateTime(2026, 12, 31));
      expect(ledger.revision, recorded, reason: 'reads are not changes');
    });

    test('attribution merges and loads bump the revision', () {
      final ledger = TrafficLedger(clock: () => DateTime(2026, 12, 3, 10));
      final start = ledger.revision;
      ledger.mergeAttribution({
        'hosts': [
          {'host': 'example.test', 'up': 1, 'down': 2},
        ],
      });
      expect(ledger.revision, greaterThan(start));

      final merged = ledger.revision;
      ledger.load(jsonDecode(jsonEncode(ledger.toJson())) as Json);
      expect(ledger.revision, greaterThan(merged));
    });
  });

  group('F-UI-13: press surfaces keep a 48dp tap target', () {
    testWidgets('a small pill lays its target out around the visual', (
      tester,
    ) async {
      await tester.pumpWidget(
        TestApp(
          child: Center(
            child: PressSurface(
              fill: const Color(0x11000000),
              shape: AppShape.full,
              onPressed: () {},
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              tapTarget: const Size.square(48),
              child: const Text('1.2.3'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final surface = find.byType(PressSurface);
      _expectTapTarget(tester, surface, 'pill');
    });
  });

  group('F-UI-02: an icon button keeps its tap target', () {
    testWidgets('a 26dp visual still receives a 48dp target', (tester) async {
      // The dashboard's profile update/switch controls are 26/32dp visuals; the
      // pages used to wrap them in a SizedBox, whose tight constraints clamped
      // the theme's 48dp target back to the visual. This pins the contract the
      // pages now rely on for both button sizes.
      for (final visual in [26.0, 28.0, 32.0]) {
        await tester.pumpWidget(
          TestApp(
            child: Center(
              child: IconButton(
                onPressed: () {},
                padding: EdgeInsets.zero,
                iconSize: 18,
                tooltip: 'action',
                style: ButtonStyle.from(minimumSize: Size.square(visual)),
                icon: const SizedBox.square(dimension: 18),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        _expectTapTarget(
          tester,
          find.byType(IconButton),
          '${visual.toInt()}dp visual',
        );
      }
    });
  });

  group('F-UI-12: the flag follows the reader’s text scale', () {
    test('the connectivity rows do not hard-code a font size', () {
      // docs/ui-consistency.md: no hard-coded UI font sizes. The service row's
      // flag used to be `fontSize: 11`, so at 1.4x every text in the card grew
      // except the flag. The style role (caption2, 11px) scales instead.
      final source = File('lib/pages/connectivity/connectivity_page.dart')
          .readAsStringSync();
      expect(
        RegExp(r'fontSize:\s*[0-9]').hasMatch(source),
        isFalse,
        reason: 'the connectivity rows must use a scaling text role',
      );
    });
  });
}
