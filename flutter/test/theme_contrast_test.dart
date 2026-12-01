// Accent contrast contract. `onPrimary` is the ink on every filled primary
// surface (buttons, switches, chips, the connected toggle), so it must read
// against the accent the user picked, in both brightness modes and every
// color style. A tone threshold used to pick white for light accents (yellow,
// green, grey); measuring contrast keeps those readable.

import 'package:flrone/theme_settings.dart';
import 'package:flrone/ui/color.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

double _contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  test('onPrimary keeps 4.5:1 against every accent, mode and style', () {
    for (final brightness in Brightness.values) {
      for (final style in ColorStyle.values) {
        for (final seed in defaultAccentColors) {
          final scheme = seededColorScheme(
            seedColor: Color(seed),
            brightness: brightness,
            style: style,
          );
          final ratio = _contrast(scheme.primary, scheme.onPrimary);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                'accent ${seed.toRadixString(16)} in $brightness/$style '
                'gives ${ratio.toStringAsFixed(2)}:1',
          );
        }
      }
    }
  });
}
