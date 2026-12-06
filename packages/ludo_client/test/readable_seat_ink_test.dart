// A player's name drawn in their seat colour on a light card must stay
// readable. The yellow seat (FBC02D) on paperElevated measures about 1.6:1,
// so "Karim took this one" on the loser's end card failed WCAG 1.4.3 even
// at headline size (3:1 for large text). readableSeatInk keeps the hue and
// darkens only as far as the large-text floor needs.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/theme.dart';

void main() {
  const Color surface = LudoColors.paperElevated;

  test('the yellow seat on paperElevated is below 3:1 as drawn today', () {
    expect(contrastRatio(LudoColors.seats[2], surface), lessThan(3.0));
  });

  for (int seat = 0; seat < LudoColors.seats.length; seat++) {
    final Color raw = LudoColors.seats[seat];

    test('seat $seat ink reaches at least 3:1 on paperElevated', () {
      final Color ink = readableSeatInk(raw, surface);
      expect(
        contrastRatio(ink, surface),
        greaterThanOrEqualTo(3.0),
        reason: 'seat $seat ink $ink on $surface',
      );
    });

    test('seat $seat ink keeps its hue', () {
      final double rawHue = HSLColor.fromColor(raw).hue;
      final double inkHue = HSLColor.fromColor(readableSeatInk(raw, surface))
          .hue;
      final double diff = (rawHue - inkHue).abs();
      expect(
        diff < 180 ? diff : 360 - diff,
        lessThanOrEqualTo(4.0),
        reason: 'seat $seat hue moved from $rawHue to $inkHue',
      );
    });

    test('seat $seat is returned unchanged when it already reads', () {
      if (contrastRatio(raw, surface) >= 3.0) {
        expect(readableSeatInk(raw, surface), raw);
      }
    });
  }

  test('the yellow seat is darkened only as far as needed', () {
    final Color ink = readableSeatInk(LudoColors.seats[2], surface);
    expect(
      contrastRatio(ink, surface),
      lessThan(4.0),
      reason: 'over-darkened yellow stops reading as the yellow seat',
    );
  });
}
