// Acceptance for order 794 (X315): the Verify pill on home is readable.
// Written from the order's Tests section.
//
// A real HomeScreen on the project's fake transport (support/c701_harness.dart)
// with the fake account service of support/c721_fakes.dart, signed in, with a
// stored last game one day old. Colours of glyphs are read from the RichText
// that paints them; the pill's fill is read from the pixels of the composited
// frame, so the sky behind a translucent fill is counted. Every wait is a
// bounded pump. Nothing here is random: a failure names the variant (locale and
// surface size), the row and the command that reruns it.

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/account.dart';
import 'package:ludo_client/src/home_style.dart' show HomeGoldFrame, HomeTone;
import 'package:ludo_client/src/session_memory.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/c701_harness.dart';
import 'support/c721_fakes.dart';

const String _file = 'x315_verify_pill_contrast_test.dart';

const Key _verifyKey = Key('home-verify-recent');

const String _verifyUrl = 'https://provefair.app/v/g-x315';

const Map<String, String> _verifyWord = <String, String>{
  'en': 'Verify',
  'ar': 'تحقق',
};

final DateTime _now = DateTime.utc(2026, 12, 23, 12);

const List<C701Variant> _surfaces = <C701Variant>[
  C701Variant(Locale('en'), Size(360, 640)),
  C701Variant(Locale('ar'), Size(360, 640)),
  C701Variant(Locale('en'), Size(412, 915)),
  C701Variant(Locale('ar'), Size(412, 915)),
];

// ---- colour arithmetic ----------------------------------------------------

/// WCAG 2.x relative luminance of an opaque colour.
double _luminance(Color c) {
  double channel(double v) =>
      v <= 0.04045 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
  return 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b);
}

/// WCAG contrast of [ink], composited over the opaque [fill] when translucent.
double _contrast(Color ink, Color fill) {
  final double a = _luminance(Color.alphaBlend(ink, fill));
  final double b = _luminance(fill);
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

String _hex(Color c) =>
    '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';

// ---- reading what is painted ----------------------------------------------

typedef _Run = ({String text, Color? color});

/// Every run of text in [span] with the colour it is painted in, styles
/// inherited down the span tree.
List<_Run> _runs(InlineSpan span) {
  final List<_Run> out = <_Run>[];
  void walk(InlineSpan s, TextStyle inherited) {
    if (s is! TextSpan) return;
    final TextStyle style = inherited.merge(s.style);
    final String? text = s.text;
    if (text != null && text.trim().isNotEmpty) {
      out.add((text: text, color: style.foreground?.color ?? style.color));
    }
    for (final InlineSpan child in s.children ?? const <InlineSpan>[]) {
      walk(child, style);
    }
  }

  walk(span, const TextStyle());
  return out;
}

Color _onlyColor(Finder richText, String what, String repro) {
  expect(
    richText,
    findsOneWidget,
    reason:
        'expected exactly one painted paragraph for $what, found '
        '${richText.evaluate().length}. $repro',
  );
  final List<_Run> runs = _runs(
    (richText.evaluate().single.widget as RichText).text,
  );
  expect(
    runs,
    hasLength(1),
    reason: 'expected one run of text for $what, got $runs. $repro',
  );
  expect(
    runs.single.color,
    isNotNull,
    reason: 'the paragraph of $what resolves no colour. $repro',
  );
  return runs.single.color!;
}

Finder _wordParagraph(String lang) => find.descendant(
  of: find.descendant(
    of: find.byKey(_verifyKey),
    matching: find.text(_verifyWord[lang]!),
  ),
  matching: find.byType(RichText),
);

Finder get _iconParagraph => find.descendant(
  of: find.descendant(of: find.byKey(_verifyKey), matching: find.byType(Icon)),
  matching: find.byType(RichText),
);

/// The nearest [HomeGoldFrame] above [element], or null.
HomeGoldFrame? _nearestFrame(Element element) {
  HomeGoldFrame? frame;
  element.visitAncestorElements((Element a) {
    final Widget w = a.widget;
    if (w is HomeGoldFrame) {
      frame = w;
      return false;
    }
    return true;
  });
  return frame;
}

/// The colours of the composited frame at [points] (device pixel ratio 1, so
/// logical and image coordinates are the same).
Future<List<Color>> _pixels(
  WidgetTester tester,
  List<Offset> points,
  String repro,
) async {
  final OffsetLayer layer =
      tester.binding.renderViews.single.debugLayer! as OffsetLayer;
  final Size size = tester.view.physicalSize;
  final List<Color>? colors = await tester.runAsync<List<Color>>(() async {
    final ui.Image image = await layer.toImage(Offset.zero & size);
    try {
      final ByteData bytes = (await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      ))!;
      return <Color>[
        for (final Offset p in points)
          () {
            final int i = (p.dy.floor() * image.width + p.dx.floor()) * 4;
            return Color.fromARGB(
              bytes.getUint8(i + 3),
              bytes.getUint8(i),
              bytes.getUint8(i + 1),
              bytes.getUint8(i + 2),
            );
          }(),
      ];
    } finally {
      image.dispose();
    }
  });
  expect(colors, isNotNull, reason: 'the frame could not be read. $repro');
  return colors!;
}

// ---- url_launcher spy -----------------------------------------------------

const List<String> _launcherChannels = <String>[
  'plugins.flutter.io/url_launcher',
  'plugins.flutter.io/url_launcher_macos',
  'plugins.flutter.io/url_launcher_linux',
  'plugins.flutter.io/url_launcher_windows',
  'plugins.flutter.io/url_launcher_web',
  'plugins.flutter.io/url_launcher_android',
  'plugins.flutter.io/url_launcher_ios',
];

/// Every url the plugin was asked to open, in call order.
List<String> _spyLauncher(WidgetTester tester) {
  final List<String> urls = <String>[];
  Future<Object?> handler(MethodCall call) async {
    final Object? args = call.arguments;
    if (args is Map && args['url'] is String) {
      urls.add(args['url'] as String);
    } else if (args is String) {
      urls.add(args);
    }
    return true;
  }

  for (final String name in _launcherChannels) {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      MethodChannel(name),
      handler,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MethodChannel(name),
        null,
      ),
    );
  }
  return urls;
}

// ---- the rig --------------------------------------------------------------

/// One test per surface: home signed in with a verifiable last game.
void _row(String name, Future<void> Function(C701Rig rig) body) {
  for (final C701Variant v in _surfaces) {
    final String full = '${v.id}: $name';
    testWidgets(full, (WidgetTester tester) async {
      final C701Rig rig = C701Rig(tester, v, file: _file, row: full);
      final C721Parts parts = C721Parts(clientId: kC721ClientId);
      debugAccountServiceOverride = parts.service;
      addTearDown(() {
        debugAccountServiceOverride = null;
        debugGoogleSignedInOverride = null;
      });
      SharedPreferences.setMockInitialValues(<String, Object>{
        'account.signed_in': true,
        'account.name': 'Layla Google',
      });
      await tester.runAsync(() async {
        await SessionMemory.recordLastGame(
          LastGame(
            gameId: 'g-x315',
            verifyUrl: _verifyUrl,
            finishedAt: _now.subtract(const Duration(days: 1)),
            won: true,
          ),
        );
      });
      await tester.runAsync(parts.service.load);
      try {
        await rig.mount(keepPrefs: true, clock: () => _now);
        expect(
          find.byKey(_verifyKey),
          findsOneWidget,
          reason:
              'fixture: signed in with a game one day old, expected '
              'home-verify-recent on home. ${rig.repro}',
        );
        await body(rig);
      } finally {
        await rig.finish();
      }
    });
  }
}

void main() {
  _row('the verify word is painted in the colour of its icon', (
    C701Rig rig,
  ) async {
    final Color word = _onlyColor(
      _wordParagraph(rig.variant.lang),
      'the verify word',
      rig.repro,
    );
    final Color icon = _onlyColor(_iconParagraph, 'the verify icon', rig.repro);
    expect(
      word.toARGB32(),
      icon.toARGB32(),
      reason:
          'expected the verify word and its icon in one colour; the word is '
          'painted ${_hex(word)} and the icon ${_hex(icon)}. ${rig.repro}',
    );
  });

  _row('the verify word and icon read at 4.5 to 1 on the pill fill', (
    C701Rig rig,
  ) async {
    final WidgetTester tester = rig.tester;
    final Color word = _onlyColor(
      _wordParagraph(rig.variant.lang),
      'the verify word',
      rig.repro,
    );
    final Color icon = _onlyColor(_iconParagraph, 'the verify icon', rig.repro);
    final Finder frame = find
        .ancestor(
          of: find.byKey(_verifyKey),
          matching: find.byType(HomeGoldFrame),
        )
        .first;
    final Rect pill = tester.getRect(frame);
    final Rect glyphWord = tester.getRect(_wordParagraph(rig.variant.lang));
    final Rect glyphIcon = tester.getRect(_iconParagraph);
    final Rect content = glyphWord.expandToInclude(glyphIcon);
    final Map<String, Offset> points = <String, Offset>{
      'top': Offset(pill.center.dx, pill.top + 5),
      'middle': Offset((pill.left + content.left) / 2, pill.center.dy),
      'bottom': Offset(pill.center.dx, pill.bottom - 5),
    };
    final Rect screen = Offset.zero & rig.variant.size;
    for (final MapEntry<String, Offset> p in points.entries) {
      expect(
        pill.deflate(3).contains(p.value) &&
            screen.contains(p.value) &&
            !glyphWord.inflate(1).contains(p.value) &&
            !glyphIcon.inflate(1).contains(p.value),
        isTrue,
        reason:
            'sample "${p.key}" at ${p.value} must be on screen, inside the '
            'pill $pill clear of the rim, the word $glyphWord and the icon '
            '$glyphIcon. ${rig.repro}',
      );
    }
    final List<Color> fills = await _pixels(
      tester,
      points.values.toList(),
      rig.repro,
    );
    final List<String> low = <String>[];
    int i = 0;
    for (final String where in points.keys) {
      final Color fill = fills[i++];
      for (final (String what, Color ink) in <(String, Color)>[
        ('word', word),
        ('icon', icon),
      ]) {
        final double ratio = _contrast(ink, fill);
        if (ratio < 4.5) {
          low.add(
            '$what ${_hex(ink)} on $where fill ${_hex(fill)} is '
            '${ratio.toStringAsFixed(2)} to 1',
          );
        }
      }
    }
    expect(
      low,
      isEmpty,
      reason:
          'expected at least 4.5 to 1 for the verify word and icon at the '
          'top, middle and bottom of the pill; measured: ${low.join('; ')}. '
          '${rig.repro}',
    );
  });

  _row('every text on a glass frame is light ink', (C701Rig rig) async {
    final List<String> checked = <String>[];
    final List<String> dark = <String>[];
    for (final Element el in find.byType(RichText).evaluate()) {
      if (_nearestFrame(el)?.tone != HomeTone.glass) continue;
      // Icon glyphs are drawn through RichText too; this row is about text.
      if (el.findAncestorWidgetOfExactType<Icon>() != null) continue;
      for (final _Run run in _runs((el.widget as RichText).text)) {
        checked.add(run.text);
        final Color? c = run.color;
        final double l = c == null ? 0 : _luminance(c);
        if (l <= 0.5) {
          dark.add(
            '"${run.text}" painted ${c == null ? 'with no colour' : _hex(c)} '
            '(luminance ${l.toStringAsFixed(3)})',
          );
        }
      }
    }
    expect(
      checked,
      contains(rig.loc.homeTagline),
      reason:
          'the scan must reach the tagline, which sits on glass; it reached '
          '$checked. ${rig.repro}',
    );
    expect(
      dark,
      isEmpty,
      reason:
          'expected every text on a HomeTone.glass frame to have relative '
          'luminance above 0.5; dark ink found: ${dark.join('; ')}. Texts '
          'scanned: $checked. ${rig.repro}',
    );
  });

  _row('the pill is 48 dp high and opens the verify link', (C701Rig rig) async {
    final WidgetTester tester = rig.tester;
    final double height = tester.getSize(find.byKey(_verifyKey)).height;
    expect(
      height,
      moreOrLessEquals(48, epsilon: 0.5),
      reason:
          'expected home-verify-recent to be 48 dp high, measured $height. '
          '${rig.repro}',
    );
    final List<String> launches = _spyLauncher(tester);
    await rig.tap(find.byKey(_verifyKey), what: 'home-verify-recent');
    await rig.waitUntil(
      () => launches.isNotEmpty,
      'a url_launcher call after tapping home-verify-recent',
    );
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final String want = '$_verifyUrl?lang=${rig.variant.lang}';
    expect(launches, <String>[
      want,
    ], reason: 'expected one launch of $want, got $launches. ${rig.repro}');
    expect(
      rig.transports,
      isEmpty,
      reason:
          'the pill must not open a room connection; '
          '${rig.transports.length} transport(s) opened. ${rig.repro}',
    );
  });
}
