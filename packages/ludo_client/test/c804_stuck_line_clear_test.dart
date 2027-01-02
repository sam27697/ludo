// Order 804 (X333): while the stuck sticker is up its line covers no yard
// token and no count, on any seat, and stays readable and inside the yard.
//
// A real GameScreen on FakeTransport with the app's fonts. One mount runs one
// stuck seat through counts 3, 4, 5, 10, 11 and 12 (all three phrases, one
// and two digits), gathers every broken rule and fails once with the list.
//
// Everything is measured on screen, after the transforms: the pill is the
// DecoratedBox under `stuck-sticker-line-<seat>`, a token disc is the circle
// inscribed in the drawn `token-<seat>-<i>` box.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/capture_sticker.dart';

import 'support/c468_harness.dart';
import 'support/end_card_chat_harness.dart' show loadAppFonts;
import 'support/roll_tray_harness.dart';

const List<int> _counts = <int>[3, 4, 5, 10, 11, 12];

/// Past the pop and the wobble, well short of the exit.
const Duration _settle = Duration(milliseconds: 1000);

const Duration _step = Duration(milliseconds: 100);

const double _eps = 0.5;

typedef _Surface = ({Size size, double textScale, double minType});

const List<_Surface> _surfaces = <_Surface>[
  (size: Size(360, 800), textScale: 1, minType: 8.5),
  (size: Size(412, 915), textScale: 1, minType: 9.5),
  (size: Size(360, 800), textScale: 2, minType: 8.5),
];

String _box(Rect r) =>
    'LTRB(${r.left.toStringAsFixed(1)}, ${r.top.toStringAsFixed(1)}, '
    '${r.right.toStringAsFixed(1)}, ${r.bottom.toStringAsFixed(1)})';

String _n(double v) => v.toStringAsFixed(2);

/// How far [disc] reaches into the rounded rect [pill]; zero or less is clear.
double _bite(RRect pill, Rect disc) {
  final double corner = math.min(
    pill.tlRadiusX,
    pill.outerRect.shortestSide / 2,
  );
  final Rect core = pill.outerRect.deflate(corner);
  final Offset c = disc.center;
  final Offset near = Offset(
    c.dx.clamp(core.left, core.right),
    c.dy.clamp(core.top, core.bottom),
  );
  return corner + disc.width / 2 - (c - near).distance;
}

bool _overlaps(Rect a, Rect b) {
  final Rect i = a.intersect(b);
  return i.width > _eps && i.height > _eps;
}

bool _within(Rect inner, Rect outer) =>
    inner.left >= outer.left - _eps &&
    inner.top >= outer.top - _eps &&
    inner.right <= outer.right + _eps &&
    inner.bottom <= outer.bottom + _eps;

/// Broken rules, by rule, with the counts that broke them and the first case.
class _Faults {
  final Map<String, Set<int>> counts = <String, Set<int>>{};
  final Map<String, String> first = <String, String>{};

  void add(String rule, int count, String got) {
    counts.putIfAbsent(rule, () => <int>{}).add(count);
    first.putIfAbsent(rule, () => 'count $count: $got');
  }

  String report() => <String>[
    for (final String rule in counts.keys)
      '  BROKEN $rule\n    at counts ${counts[rule]!.toList()}; '
          'first, ${first[rule]}',
  ].join('\n');
}

void _check(
  WidgetTester tester, {
  required int seat,
  required int? mySeat,
  required int count,
  required Locale locale,
  required _Surface surface,
  required _Faults faults,
}) {
  final Rect board = boardSquare(tester);
  final double cell = board.width / 15;
  final Rect yard = yardQuadrantViewRect(board, seat, mySeat);

  final Finder line = find.byKey(Key('stuck-sticker-line-$seat'));
  expect(line, findsOneWidget);
  final Finder pillBox = find.descendant(
    of: line,
    matching: find.byType(DecoratedBox),
  );
  expect(pillBox, findsOneWidget, reason: 'one pill inside the line');
  final Rect pill = tester.getRect(pillBox);
  final Decoration deco = tester.widget<DecoratedBox>(pillBox).decoration;
  double radius = 0;
  if (deco is BoxDecoration && deco.borderRadius != null) {
    final RenderBox box = tester.renderObject<RenderBox>(pillBox);
    final double fit = pill.width / box.size.width;
    radius = deco.borderRadius!.resolve(TextDirection.ltr).topLeft.x * fit;
  }
  final RRect shape = RRect.fromRectAndRadius(pill, Radius.circular(radius));

  // 1. No token disc of the seat.
  for (int i = 0; i < 4; i++) {
    final Rect disc = tester.getRect(find.byKey(Key('token-$seat-$i')));
    final double bite = _bite(shape, disc);
    if (bite > _eps) {
      faults.add(
        '1 (pill clear of token discs), token $i',
        count,
        'expected pill ${_box(pill)} clear of the disc at ${disc.center} '
            'radius ${_n(disc.width / 2)}, got ${_n(bite)} px of overlap',
      );
    }
  }

  // 2. Not the count, nor another seat's die.
  final Rect badge = tester.getRect(
    find.byKey(const Key('stuck-sticker-count')),
  );
  if (_overlaps(pill, badge)) {
    faults.add(
      '2 (pill clear of the count)',
      count,
      'expected pill ${_box(pill)} clear of the count ${_box(badge)}, got '
          'an overlap of ${_box(pill.intersect(badge))}',
    );
  }
  // A viewer with no seat is drawn no seat dice.
  if (mySeat != null && seat != mySeat) {
    expect(
      find.byKey(seatDieKey(seat)),
      findsOneWidget,
      reason: 'seat $seat keeps its die in its yard',
    );
    final Rect die = tester.getRect(find.byKey(seatDieKey(seat)));
    if (_overlaps(pill, die)) {
      faults.add(
        '2 (pill clear of the seat die)',
        count,
        'expected pill ${_box(pill)} clear of the die ${_box(die)}, got an '
            'overlap of ${_box(pill.intersect(die))}',
      );
    }
  }

  // 3. Inside the yard.
  if (!_within(pill, yard)) {
    faults.add(
      '3 (pill inside the yard)',
      count,
      'expected pill inside ${_box(yard)}, got ${_box(pill)}',
    );
  }

  // 4. Every word, every glyph.
  final Finder words = find.descendant(
    of: pillBox,
    matching: find.byType(RichText),
  );
  expect(words, findsOneWidget, reason: 'one paragraph inside the pill');
  final RenderParagraph paragraph = tester.renderObject<RenderParagraph>(words);
  final String text = paragraph.text.toPlainText();
  final String wanted = stuckHomeLine(lookupAppLocalizations(locale), count);
  if (text != wanted) {
    faults.add('4 (same words)', count, 'expected "$wanted", got "$text"');
  }
  if (paragraph.didExceedMaxLines ||
      paragraph.overflow == TextOverflow.ellipsis) {
    faults.add(
      '4 (no cut, no ellipsis)',
      count,
      'expected the whole line, got maxLines ${paragraph.maxLines}, '
          'overflow ${paragraph.overflow}, exceeded '
          '${paragraph.didExceedMaxLines}',
    );
  }
  // Arabic line boxes carry the font's full ascent and descent, far past the
  // ink, so height is judged on the paragraph's own box and width per glyph.
  final Matrix4 toScreen = paragraph.getTransformTo(null);
  final Rect laid = MatrixUtils.transformRect(
    toScreen,
    Offset.zero & paragraph.size,
  );
  if (!_within(laid, pill)) {
    faults.add(
      '4 (paragraph inside the pill)',
      count,
      'expected the paragraph inside ${_box(pill)}, got ${_box(laid)}',
    );
  }
  final double needed = paragraph.getMaxIntrinsicHeight(paragraph.size.width);
  if (paragraph.size.height < needed - _eps) {
    faults.add(
      '4 (no line clipped)',
      count,
      'expected a paragraph ${_n(needed)} high, got '
          '${_n(paragraph.size.height)}',
    );
  }
  int at = 0;
  for (final String glyph in text.characters) {
    final int from = at;
    at += glyph.length;
    if (glyph.trim().isEmpty) {
      continue;
    }
    final List<TextBox> boxes = paragraph.getBoxesForSelection(
      TextSelection(baseOffset: from, extentOffset: at),
    );
    if (boxes.isEmpty) {
      faults.add(
        '4 (every glyph laid out)',
        count,
        'expected a box for "$glyph" at $from, got none',
      );
    }
    for (final TextBox box in boxes) {
      final Rect got = MatrixUtils.transformRect(toScreen, box.toRect());
      if (got.left < pill.left - _eps || got.right > pill.right + _eps) {
        faults.add(
          '4 (every glyph inside the pill)',
          count,
          'expected "$glyph" at $from between x ${_n(pill.left)} and '
              '${_n(pill.right)}, got ${_n(got.left)} to ${_n(got.right)}',
        );
      }
    }
  }

  // 5. Drawn type size, and never above the scaled type size.
  final double fit = math.sqrt(
    toScreen.storage[0] * toScreen.storage[0] +
        toScreen.storage[1] * toScreen.storage[1],
  );
  final double drawn =
      paragraph.textScaler.scale(paragraph.text.style!.fontSize!) * fit;
  if (drawn < surface.minType - 0.01) {
    faults.add(
      '5 (drawn type size floor)',
      count,
      'expected at least ${surface.minType}, got ${_n(drawn)} '
          '(fit ${_n(fit)}, pill ${_box(pill)}, cell ${_n(cell)})',
    );
  }
  final double most = kStuckLineFontSize * surface.textScale;
  if (drawn > most + 0.01) {
    faults.add(
      'ruling (never above the scaled type size)',
      count,
      'expected at most ${_n(most)}, got ${_n(drawn)}',
    );
  }

  // Ruling: where the pill sits.
  final Finder faceFinder = find.descendant(
    of: find.byKey(Key('stuck-sticker-$seat')),
    matching: find.byWidgetPredicate(
      (Widget w) => w is CustomPaint && w.painter is StickerPainter,
    ),
  );
  expect(faceFinder, findsOneWidget, reason: 'the sad face');
  final Rect face = tester.getRect(faceFinder);
  if (seat == mySeat) {
    // My yard is bottom left: the face is on the inner side of the line.
    if (pill.right > face.left + _eps) {
      faults.add(
        'ruling (my seat: beside the face, on its outer side)',
        count,
        'expected pill right edge <= face left ${_n(face.left)}, got '
            '${_box(pill)}',
      );
    }
    if ((pill.center.dy - face.center.dy).abs() > 1) {
      faults.add(
        'ruling (my seat: vertically centred on the face)',
        count,
        'expected pill centre y ${_n(face.center.dy)}, got '
            '${_n(pill.center.dy)}',
      );
    }
  } else {
    // The die spot is the middle two by two of the yard, die drawn or not.
    final Rect spot = Rect.fromCircle(center: yard.center, radius: cell);
    final bool yardOnTop = yard.center.dy < board.center.dy;
    final bool inStrip = yardOnTop
        ? pill.top >= spot.bottom - _eps
        : pill.bottom <= spot.top + _eps;
    if (!inStrip) {
      faults.add(
        'ruling (other seat: strip on the middle side of the yard)',
        count,
        'expected pill ${yardOnTop ? 'below' : 'above'} the die spot '
            '${_box(spot)} in yard ${_box(yard)}, got ${_box(pill)}',
      );
    }
  }
}

/// One stuck turn of [seat]: its turn, a roll with no move, the pass.
Future<void> _stuckTurn(Scn s, int seat, int k) async {
  await s.push('turn', turnFrame(seat));
  await s.push('rolled', rolledFrame(seat, 3, k, legal: const <int>[]));
  await s.push('turn_passed', <String, Object?>{
    'seat': seat,
    'reason': 'no_legal_move',
  });
  await s.push('turn', turnFrame((seat + 1) % 4));
}

String? _shownCount(WidgetTester tester, int seat) {
  final Finder text = find.descendant(
    of: find.descendant(
      of: find.byKey(Key('stuck-sticker-$seat')),
      matching: find.byKey(const Key('stuck-sticker-count')),
    ),
    matching: find.byType(Text),
  );
  return tester.any(text) ? tester.widget<Text>(text).data : null;
}

/// Waits for an opponent's throw to leave the board, so throws never queue
/// behind one another and the die is back in its yard for the next check.
Future<void> _throwGone(Scn s, int seat) async {
  final Finder thrown = find.byKey(opponentThrowKey(seat));
  for (int i = 0; i < 100 && s.tester.any(thrown); i++) {
    await s.pump(_step, step: _step);
  }
  expect(thrown, findsNothing, reason: s.why('the throw of seat $seat over'));
}

/// Runs [seat] up to each count of [_counts] and checks every rule there.
/// [mySeat] null is a viewer with no seat.
Future<void> _run(
  WidgetTester tester, {
  required String name,
  required List<int> seats,
  required int? mySeat,
  required Locale locale,
  required _Surface surface,
}) async {
  tester.view.physicalSize = surface.size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  final RollTrayDrive drive = await connectPlaying(
    tester,
    turn: awaitRollTurn(seats.first),
    seats: quadSeats(mySeat: mySeat ?? -1),
    mySeat: mySeat ?? 0,
    players: 4,
    sendSeatAssigned: mySeat != null,
  );
  await mountGame(tester, drive, locale: locale, textScale: surface.textScale);
  final Scn s = Scn(name, tester, drive);
  final List<String> broken = <String>[];
  int k = 0;
  try {
    for (final int seat in seats) {
      final _Faults faults = _Faults();
      for (int count = 1; count <= _counts.last; count++) {
        await _stuckTurn(s, seat, ++k);
        if (!_counts.contains(count)) {
          await s.pump(kC468Frame);
          await _throwGone(s, seat);
          continue;
        }
        for (int i = 0; i < 100; i++) {
          if (_shownCount(tester, seat) == '$count') {
            break;
          }
          await s.pump(const Duration(milliseconds: 50));
        }
        expect(
          _shownCount(tester, seat),
          '$count',
          reason: s.why('the stuck sticker of seat $seat with count $count'),
        );
        await s.pump(_settle, step: _step);
        _check(
          tester,
          seat: seat,
          mySeat: mySeat,
          count: count,
          locale: locale,
          surface: surface,
          faults: faults,
        );
        await _throwGone(s, seat);
      }
      if (faults.counts.isNotEmpty) {
        broken.add('stuck seat $seat\n${faults.report()}');
      }
    }
  } finally {
    await releaseGame(tester, drive);
  }
  if (broken.isNotEmpty) {
    fail(
      '$name\n${broken.join('\n')}\n'
      '  replay: flutter test test/c804_stuck_line_clear_test.dart '
      '--plain-name "$name"; viewer seat ${mySeat ?? 'none'}, four seats, '
      'all tokens at home, then per stuck turn: turn(seat), rolled 3 with no '
      'legal token, turn_passed no_legal_move, turn(next)',
    );
  }
}

void main() {
  setUpAll(loadAppFonts);

  for (final String language in <String>['en', 'ar']) {
    for (final _Surface surface in _surfaces) {
      final String where =
          '$language ${surface.size.width.toInt()}x'
          '${surface.size.height.toInt()} text ${surface.textScale}';
      group('C804 $where', () {
        for (int seat = 0; seat < 4; seat++) {
          final String who = seat == 0 ? 'my seat' : 'other seat $seat';
          final String name = 'C804 $where $who';
          testWidgets(
            '$who: the line covers no token and no count and reads whole',
            (tester) => _run(
              tester,
              name: name,
              seats: <int>[seat],
              mySeat: 0,
              locale: Locale(language),
              surface: surface,
            ),
          );
        }
        // Outside the order's matrix: one surface is enough.
        if (surface != _surfaces.first) {
          return;
        }
        final String name = 'C804 $where no seat';
        testWidgets(
          'no seat: every seat takes the strip',
          (tester) => _run(
            tester,
            name: name,
            seats: const <int>[0, 1, 2, 3],
            mySeat: null,
            locale: Locale(language),
            surface: surface,
          ),
        );
      });
    }
  }
}
