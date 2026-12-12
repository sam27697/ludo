// Proof for order 762 item X261: home's fairness line (the tagline in the
// gold frame, `home-tagline`) is readable. At text scale 1.0 it is drawn at
// 12 logical px or more, as the player sees it: not shrunk by a FittedBox or
// any other scaling ancestor. It wraps to as many lines as it needs, grows
// with the player's text size, and never overflows.
//
// Every row runs in English and Arabic at 360x640 and at 412x915, at text
// scale 1.0, 1.5 and 2.0, over a real HomeScreen. A failure names the
// variant and the command that reruns it.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/home_screen.dart';

import 'support/c701_harness.dart';

const String _file = 'c762_home_fairness_line_test.dart';
const Key _taglineKey = Key('home-tagline');
const double _minSize = 12;

const List<Size> _sizes = <Size>[Size(360, 640), Size(412, 915)];
const List<double> _scales = <double>[1.0, 1.5, 2.0];

void row(String name, Future<void> Function(C701Rig rig) body) {
  for (final String lang in <String>['en', 'ar']) {
    for (final Size size in _sizes) {
      for (final double scale in _scales) {
        final C701Variant v = C701Variant(Locale(lang), size, scale: scale);
        final String full = '${v.id}: $name';
        testWidgets(full, (WidgetTester tester) async {
          final C701Rig rig = C701Rig(tester, v, file: _file, row: full);
          await runRow(rig, () => body(rig));
        });
      }
    }
  }
}

Finder _line(C701Rig r) => find.descendant(
  of: find.byKey(_taglineKey),
  matching: find.text(r.loc.homeTagline),
);

RenderParagraph _paragraph(C701Rig r) {
  expect(
    _line(r),
    findsOneWidget,
    reason:
        'expected the fairness line "${r.loc.homeTagline}" once inside '
        'home-tagline. ${r.repro}',
  );
  return r.tester.renderObject<RenderParagraph>(_line(r));
}

/// How much the layers above the line scale it on screen (1.0 when none):
/// the width its corners span on screen over the width it lays out at.
double _onScreenScale(C701Rig r, RenderParagraph paragraph) =>
    r.tester.getRect(_line(r)).width / paragraph.size.width;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  row('the line is not scaled down by a FittedBox', (C701Rig r) async {
    await r.mount();
    expect(
      find.ancestor(of: _line(r), matching: find.byType(FittedBox)),
      findsNothing,
      reason:
          'expected no FittedBox above the fairness line, which shrinks it '
          'to fit one line. ${r.repro}',
    );
  });

  row('the line wraps: no line cap, no wrap switch off', (C701Rig r) async {
    await r.mount();
    final Text text = r.tester.widget<Text>(_line(r));
    expect(
      text.maxLines,
      isNull,
      reason:
          'expected maxLines null (as many lines as needed), got '
          '${text.maxLines}. ${r.repro}',
    );
    expect(
      text.softWrap,
      isNot(false),
      reason: 'expected softWrap on, got ${text.softWrap}. ${r.repro}',
    );
    expect(
      text.overflow,
      anyOf(isNull, TextOverflow.clip),
      reason:
          'expected no ellipsis or fade on the line, got ${text.overflow}. '
          '${r.repro}',
    );
  });

  row('the line is drawn at 12 px or more', (C701Rig r) async {
    await r.mount();
    final RenderParagraph paragraph = _paragraph(r);
    final double declared = paragraph.text.style?.fontSize ?? 14;
    final double scale = _onScreenScale(r, paragraph);
    expect(
      declared,
      greaterThanOrEqualTo(_minSize),
      reason:
          'expected a declared font size of $_minSize or more, got '
          '$declared. ${r.repro}',
    );
    expect(
      declared * scale,
      greaterThanOrEqualTo(_minSize - 0.01),
      reason:
          'expected the line drawn at $_minSize logical px or more at text '
          'scale 1.0 (declared $declared, shrunk by x${scale.toStringAsFixed(2)} '
          'on screen = ${(declared * scale).toStringAsFixed(1)}). ${r.repro}',
    );
  });

  row('the line grows with the text scale and does not overflow', (
    C701Rig r,
  ) async {
    await r.mount();
    final RenderParagraph paragraph = _paragraph(r);
    final double declared = paragraph.text.style?.fontSize ?? 14;
    final double shrink = _onScreenScale(r, paragraph);
    final double drawn = declared * r.variant.scale * shrink;
    expect(
      drawn,
      greaterThanOrEqualTo(_minSize * r.variant.scale - 0.01),
      reason:
          'expected the line drawn at ${_minSize * r.variant.scale} px or '
          'more at text scale ${r.variant.scale}, got '
          '${drawn.toStringAsFixed(1)} (shrunk by x'
          '${shrink.toStringAsFixed(2)}). ${r.repro}',
    );
    final double lineHeight = paragraph.size.height;
    expect(
      lineHeight * shrink,
      greaterThanOrEqualTo(_minSize * r.variant.scale - 0.01),
      reason:
          'expected the text block to be at least ${_minSize * r.variant.scale} px '
          'tall on screen, got ${(lineHeight * shrink).toStringAsFixed(1)}. '
          '${r.repro}',
    );
    final Rect frame = r.tester.getRect(find.byKey(_taglineKey));
    final Rect textBox = r.tester.getRect(_line(r));
    expect(
      textBox.left >= frame.left - 0.5 && textBox.right <= frame.right + 0.5,
      isTrue,
      reason:
          'expected the line inside its frame $frame, got $textBox. '
          '${r.repro}',
    );
    expect(
      textBox.top >= frame.top - 0.5 && textBox.bottom <= frame.bottom + 0.5,
      isTrue,
      reason:
          'expected the frame to grow around the wrapped line: frame $frame, '
          'line $textBox. ${r.repro}',
    );
    r.expectNoOverflow(
      'the fairness line at scale ${r.variant.scale}',
      keys: const <Key>[_taglineKey],
    );
    expect(find.byType(HomeScreen), findsOneWidget);
  });
}
