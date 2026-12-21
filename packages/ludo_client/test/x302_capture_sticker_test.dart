// Order X302: capture stickers, an extension of the capture gloat. The
// capturer's phone shows a cheeky sticker on the capturer's yard, a
// captured player's phone shows a sad one on their own yard, and every
// other phone shows both, smaller. The design is read off the `moved`
// frame, so it is the same on every phone and in every run.
//
// Unit cases cover the per-viewer choice and the design pick; screen cases
// run a real GameScreen over a real RoomController on FakeTransport (the
// C-468 harness), every state a decoded wire frame.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/src/capture_gloat.dart';
import 'package:ludo_client/src/capture_sticker.dart';
import 'package:ludo_client/src/feedback.dart';

import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

const List<int> _moverTokens = <int>[3, -1, -1, -1];
const List<int> _victimTokens = <int>[-1, -1, 48, -1];

Key _mockKey(int seat) => Key('capture-sticker-mock-$seat');
Key _sadKey(int seat) => Key('capture-sticker-sad-$seat');

final Finder _anySticker = find.byWidgetPredicate((Widget w) {
  final Key? key = w.key;
  return key is ValueKey<String> && key.value.startsWith('capture-sticker-');
});

/// Mounts a four-seat table seen from [me] and pushes seat 0 capturing a
/// token of seat 2, then pumps until the gloat (and the stickers with it)
/// shows.
Future<Scn> _capture(
  WidgetTester tester, {
  required int me,
  Locale locale = const Locale('en'),
  bool reduced = false,
}) async {
  phoneSurface(tester);
  final RollTrayDrive drive = await mountScreen(
    tester,
    mySeat: me,
    players: 4,
    locale: locale,
    disableAnimations: reduced,
    turn: awaitRollTurn(0),
    seats: quadSeats(
      mySeat: me,
      tokens: <int, List<int>>{0: _moverTokens, 2: _victimTokens},
    ),
  );
  final Scn s = Scn('X302 me=$me ${locale.languageCode}', tester, drive);
  await s.push(
    'moved',
    movedFrame(
      0,
      0,
      3,
      9,
      captured: const <Map<String, int>>[
        <String, int>{'seat': 2, 'token': 2},
      ],
    ),
  );
  final int? t0 = await pumpUntilGloat(s);
  expect(t0, isNotNull, reason: s.why('the capture starts a gloat'));
  return s;
}

/// The sticker design the X302 capture above shows for [mood] on [seat].
int _expectedVariant(StickerMood mood, int seat) => captureStickerVariant(
  captureStickerSeed(
    seat: 0,
    token: 0,
    from: 3,
    to: 9,
    capturedSeats: const <int>[2],
  ),
  mood,
  seat,
);

StickerPainter _painterUnder(WidgetTester tester, Key key) {
  final CustomPaint paint = tester.widget<CustomPaint>(
    find.descendant(
      of: find.byKey(key),
      matching: find.byWidgetPredicate(
        (Widget w) => w is CustomPaint && w.painter is StickerPainter,
      ),
    ),
  );
  return paint.painter! as StickerPainter;
}

/// The scale of the sticker's innermost transform (its pop).
double _scaleOf(WidgetTester tester, Key key) {
  final Transform transform = tester
      .widgetList<Transform>(
        find.ancestor(
          of: find.descendant(
            of: find.byKey(key),
            matching: find.byType(CustomPaint),
          ),
          matching: find.byType(Transform),
        ),
      )
      .first;
  return transform.transform.entry(0, 0);
}

Rect _innerSpot(WidgetTester tester, int seat, int me, double cells) {
  final Rect board = boardSquare(tester);
  final double cell = board.width / 15;
  final Rect yard = yardQuadrantViewRect(board, seat, me);
  final bool atLeft = yard.left - board.left < cell / 2;
  return Rect.fromCenter(
    center: Offset(yard.left + (atLeft ? 5 : 1) * cell, yard.top + 3 * cell),
    width: cells * cell,
    height: cells * cell,
  );
}

void main() {
  group('X302 who sees which sticker', () {
    const BoardGloat gloat = BoardGloat(
      seat: 0,
      serial: 1,
      captured: <int>[2],
      stickerSeed: 12345,
    );

    test('the capturer sees only the cheeky sticker, full size, on their '
        'own yard', () {
      final List<SeatSticker> out = captureStickersFor(viewer: 0, gloat: gloat);
      expect(out, hasLength(1));
      expect(out.single.seat, 0);
      expect(out.single.mood, StickerMood.mock);
      expect(out.single.small, isFalse);
    });

    test('the captured player sees only their own sad sticker, full size', () {
      final List<SeatSticker> out = captureStickersFor(viewer: 2, gloat: gloat);
      expect(out, hasLength(1));
      expect(out.single.seat, 2);
      expect(out.single.mood, StickerMood.sad);
      expect(out.single.small, isFalse);
    });

    for (final int? viewer in <int?>[1, 3, null]) {
      test('viewer $viewer (neither party) sees both, small', () {
        final List<SeatSticker> out = captureStickersFor(
          viewer: viewer,
          gloat: gloat,
        );
        expect(
          out.map((SeatSticker s) => (s.seat, s.mood, s.small)).toList(),
          <(int, StickerMood, bool)>[
            (0, StickerMood.mock, true),
            (2, StickerMood.sad, true),
          ],
        );
      });
    }

    test('two captured seats: each gets a sad sticker; a seat listed twice '
        'gets one', () {
      const BoardGloat two = BoardGloat(
        seat: 1,
        serial: 4,
        captured: <int>[3, 0, 3],
        stickerSeed: 99,
      );
      expect(
        captureStickersFor(viewer: 2, gloat: two).map((s) => s.seat),
        <int>[1, 3, 0],
      );
      expect(captureStickersFor(viewer: 0, gloat: two).single.seat, 0);
    });

    test('a capturer outside 0..3 or listed as its own victim draws no '
        'sticker for it', () {
      expect(
        captureStickersFor(
          viewer: 0,
          gloat: const BoardGloat(seat: 7, serial: 1, captured: <int>[0]),
        ),
        isEmpty,
      );
      expect(
        captureStickersFor(
          viewer: null,
          gloat: const BoardGloat(seat: 1, serial: 1, captured: <int>[1, 9]),
        ).map((s) => s.mood),
        <StickerMood>[StickerMood.mock],
      );
    });
  });

  group('X302 the design is picked from the frame, never at random', () {
    test('the same capture always gives the same seed and design', () {
      int seed() => captureStickerSeed(
        seat: 2,
        token: 1,
        from: 17,
        to: 22,
        capturedSeats: const <int>[0],
      );
      expect(seed(), seed());
      for (final StickerMood mood in <StickerMood>[
        StickerMood.mock,
        StickerMood.sad,
      ]) {
        expect(
          captureStickerVariant(seed(), mood, 0),
          captureStickerVariant(seed(), mood, 0),
        );
      }
    });

    test('a different landing square gives a different seed', () {
      final int a = captureStickerSeed(
        seat: 0,
        token: 0,
        from: 3,
        to: 9,
        capturedSeats: const <int>[2],
      );
      final int b = captureStickerSeed(
        seat: 0,
        token: 0,
        from: 3,
        to: 10,
        capturedSeats: const <int>[2],
      );
      expect(a, isNot(b));
    });

    test('over many captures every design of each mood shows, and every '
        'pick is in range', () {
      final Set<int> mock = <int>{};
      final Set<int> sad = <int>{};
      for (int to = 0; to < 52; to++) {
        final int seed = captureStickerSeed(
          seat: to % 4,
          token: to % 3,
          from: to - 1,
          to: to,
          capturedSeats: <int>[(to + 1) % 4],
        );
        final int m = captureStickerVariant(seed, StickerMood.mock, to % 4);
        final int s = captureStickerVariant(
          seed,
          StickerMood.sad,
          (to + 1) % 4,
        );
        expect(m, inInclusiveRange(0, kMockStickerVariants - 1));
        expect(s, inInclusiveRange(0, kSadStickerVariants - 1));
        mock.add(m);
        sad.add(s);
      }
      expect(mock, hasLength(kMockStickerVariants));
      expect(sad, hasLength(kSadStickerVariants));
    });
  });

  group('X302 painters draw every design', () {
    for (final StickerMood mood in StickerMood.values) {
      final int count = switch (mood) {
        StickerMood.mock => kMockStickerVariants,
        StickerMood.sad => kSadStickerVariants,
        StickerMood.stuck => 1,
      };
      for (int v = 0; v < count; v++) {
        testWidgets('${mood.name} $v paints without error', (tester) async {
          await tester.pumpWidget(
            Center(
              child: SizedBox(
                width: 48,
                height: 48,
                child: CustomPaint(
                  painter: StickerPainter(
                    mood: mood,
                    variant: v,
                    color: const Color(0xFF388E3C),
                  ),
                ),
              ),
            ),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  group('X302 on the game screen', () {
    testWidgets('capturer\'s phone: the cheeky sticker on my yard, the one '
        'the frame picks, no sad sticker', (tester) async {
      final Scn s = await _capture(tester, me: 0);
      try {
        expect(find.byKey(_mockKey(0)), findsOneWidget, reason: s.why('mock'));
        expect(find.byKey(_sadKey(2)), findsNothing, reason: s.why('no sad'));
        expect(
          _painterUnder(tester, _mockKey(0)).variant,
          _expectedVariant(StickerMood.mock, 0),
        );
        final Rect spot = _innerSpot(tester, 0, 0, kStickerOwnCells);
        final Rect got = tester.getRect(find.byKey(_mockKey(0)));
        expect(got.center.dx, moreOrLessEquals(spot.center.dx, epsilon: 0.5));
        expect(got.center.dy, moreOrLessEquals(spot.center.dy, epsilon: 0.5));
        expect(got.width, moreOrLessEquals(spot.width, epsilon: 0.5));
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('captured player\'s phone: my own sad sticker, no cheeky '
        'sticker; the gloat face still shows on the capturer', (tester) async {
      final Scn s = await _capture(tester, me: 2);
      try {
        expect(find.byKey(_sadKey(2)), findsOneWidget, reason: s.why('sad'));
        expect(find.byKey(_mockKey(0)), findsNothing, reason: s.why('none'));
        expect(gloatSeats(tester), <int>[0]);
        expect(
          _painterUnder(tester, _sadKey(2)).variant,
          _expectedVariant(StickerMood.sad, 2),
        );
        expect(
          tester.getRect(find.byKey(_sadKey(2))).width,
          moreOrLessEquals(
            _innerSpot(tester, 2, 2, kStickerOwnCells).width,
            epsilon: 0.5,
          ),
        );
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('a third player sees both, small, beside the yards\' die '
        'spots and inside the yards', (tester) async {
      final Scn s = await _capture(tester, me: 1);
      try {
        for (final (Key key, int seat) in <(Key, int)>[
          (_mockKey(0), 0),
          (_sadKey(2), 2),
        ]) {
          expect(find.byKey(key), findsOneWidget, reason: s.why('$key'));
          final Rect got = tester.getRect(find.byKey(key));
          final Rect spot = _innerSpot(tester, seat, 1, kStickerSmallCells);
          expect(got.width, moreOrLessEquals(spot.width, epsilon: 0.5));
          expect(got.center.dx, moreOrLessEquals(spot.center.dx, epsilon: .5));
          expect(got.center.dy, moreOrLessEquals(spot.center.dy, epsilon: .5));
          final Rect board = boardSquare(tester);
          final Rect yard = yardQuadrantViewRect(board, seat, 1);
          expect(
            yard.inflate(0.5).contains(got.topLeft) &&
                yard.inflate(0.5).contains(got.bottomRight),
            isTrue,
            reason: s.why('$key stays inside its yard ($got in $yard)'),
          );
          final double cell = board.width / 15;
          final Rect dieSpot = Rect.fromCenter(
            center: yard.center,
            width: 2 * cell,
            height: 2 * cell,
          );
          expect(
            got.intersect(dieSpot).width <= 0.5 ||
                got.intersect(dieSpot).height <= 0.5,
            isTrue,
            reason: s.why('$key keeps off the yard\'s die spot'),
          );
        }
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('the stickers leave with the face, and add no sound of '
        'their own', (tester) async {
      final Scn s = await _capture(tester, me: 1);
      try {
        final int before = s.drive.feedback.recorded.length;
        await s.pump(kCaptureGloatLife + const Duration(milliseconds: 100));
        expect(_anySticker, findsNothing, reason: s.why('gone after life'));
        expect(gloatSeats(tester), isEmpty);
        expect(
          s.drive.feedback.recorded.length,
          before,
          reason: s.why('a third party hears nothing new'),
        );
        expect(s.count(FeedbackCue.gloat), 0);
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('motion: the sticker pops in from small', (tester) async {
      final Scn s = await _capture(tester, me: 0);
      try {
        expect(_scaleOf(tester, _mockKey(0)), lessThan(0.9));
        await s.pump(const Duration(milliseconds: 400));
        expect(
          _scaleOf(tester, _mockKey(0)),
          moreOrLessEquals(1, epsilon: .01),
        );
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('reduced motion: the sticker shows whole and still, and '
        'still leaves with the face', (tester) async {
      final Scn s = await _capture(tester, me: 0, reduced: true);
      try {
        for (int i = 0; i < 6; i++) {
          expect(_scaleOf(tester, _mockKey(0)), 1, reason: s.why('no pop'));
          final Opacity fade = tester.widget<Opacity>(
            find
                .ancestor(
                  of: find.descendant(
                    of: find.byKey(_mockKey(0)),
                    matching: find.byType(CustomPaint),
                  ),
                  matching: find.byType(Opacity),
                )
                .first,
          );
          expect(fade.opacity, 1, reason: s.why('no fade'));
          await s.pump(const Duration(milliseconds: 200));
        }
        await s.pump(kCaptureGloatLife);
        expect(_anySticker, findsNothing, reason: s.why('gone'));
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('semantics: each sticker is labelled with the seat\'s name, '
        'and none is a live region (the capture is already announced)', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final Scn s = await _capture(tester, me: 1);
      try {
        final SemanticsNode mock = tester.getSemantics(find.byKey(_mockKey(0)));
        final SemanticsNode sad = tester.getSemantics(find.byKey(_sadKey(2)));
        expect(mock.label, 'Ann laughs at the capture');
        expect(sad.label, 'Cara is sad about the capture');
        expect(mock.flagsCollection.isLiveRegion, isFalse);
        expect(sad.flagsCollection.isLiveRegion, isFalse);
      } finally {
        await releaseGame(tester, s.drive);
        handle.dispose();
      }
    });

    testWidgets('Arabic, right to left: same place on the board, Arabic '
        'label', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final Scn s = await _capture(tester, me: 2, locale: const Locale('ar'));
      try {
        expect(
          Directionality.of(tester.element(find.byKey(_sadKey(2)))),
          TextDirection.rtl,
        );
        final Rect got = tester.getRect(find.byKey(_sadKey(2)));
        final Rect spot = _innerSpot(tester, 2, 2, kStickerOwnCells);
        expect(got.center.dx, moreOrLessEquals(spot.center.dx, epsilon: 0.5));
        expect(got.center.dy, moreOrLessEquals(spot.center.dy, epsilon: 0.5));
        expect(
          tester.getSemantics(find.byKey(_sadKey(2))).label,
          contains('زعلة'),
        );
      } finally {
        await releaseGame(tester, s.drive);
        handle.dispose();
      }
    });
  });
}
