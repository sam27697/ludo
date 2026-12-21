// Order X303: the stuck-at-home sticker. A seat whose turn passes with no
// legal move while every unfinished token is in the yard counts one stuck
// turn; from the third in a row a sad sticker shows on that seat for every
// phone, with the count and a short line. Getting a token out ends the run.
//
// The counter is pure Dart and tested on its own; the screen cases run a
// real GameScreen over a real RoomController on FakeTransport (the C-468
// harness), every state a decoded wire frame.

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ludo_client/l10n/gen/app_localizations.dart';
import 'package:ludo_client/src/capture_sticker.dart';
import 'package:ludo_client/src/stuck_home_counter.dart';

import 'support/c468_harness.dart';
import 'support/roll_tray_harness.dart';

const List<int> _home = <int>[-1, -1, -1, -1];

Key _stuckKey(int seat) => Key('stuck-sticker-$seat');

void main() {
  group('X303 allUnfinishedAtHome', () {
    test('every token in the yard', () {
      expect(allUnfinishedAtHome(_home), isTrue);
    });
    test('finished tokens do not count against it', () {
      expect(allUnfinishedAtHome(const <int>[57, -1, 57, -1]), isTrue);
    });
    test('a token on the track or in the home column', () {
      expect(allUnfinishedAtHome(const <int>[-1, 0, -1, -1]), isFalse);
      expect(allUnfinishedAtHome(const <int>[-1, 53, -1, -1]), isFalse);
    });
    test('every token finished is not stuck', () {
      expect(allUnfinishedAtHome(const <int>[57, 57, 57, 57]), isFalse);
      expect(allUnfinishedAtHome(const <int>[]), isFalse);
    });
  });

  group('X303 StuckHomeCounter', () {
    test('counts no-legal-move passes at home and shows from three', () {
      final StuckHomeCounter c = StuckHomeCounter();
      expect(c.threshold, kStuckHomeThreshold);
      expect(kStuckHomeThreshold, 3);
      for (int i = 1; i <= 7; i++) {
        expect(
          c.turnPassed(seat: 1, reason: 'no_legal_move', tokens: _home),
          i,
        );
        expect(c.countOf(1), i);
        expect(c.shows(1), i >= 3, reason: 'after $i stuck turns');
      }
    });

    test('seats count apart', () {
      final StuckHomeCounter c = StuckHomeCounter();
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      c.turnPassed(seat: 2, reason: 'no_legal_move', tokens: _home);
      c.turnPassed(seat: 2, reason: 'no_legal_move', tokens: _home);
      expect(c.countOf(0), 1);
      expect(c.countOf(2), 2);
      expect(c.countOf(1), 0);
    });

    test('a token out of the yard resets the run', () {
      final StuckHomeCounter c = StuckHomeCounter();
      for (int i = 0; i < 4; i++) {
        c.turnPassed(seat: 3, reason: 'no_legal_move', tokens: _home);
      }
      expect(c.syncTokens(3, _home), isFalse);
      expect(c.countOf(3), 4);
      expect(c.syncTokens(3, const <int>[0, -1, -1, -1]), isTrue);
      expect(c.countOf(3), 0);
      expect(c.shows(3), isFalse);
      expect(
        c.turnPassed(seat: 3, reason: 'no_legal_move', tokens: _home),
        1,
        reason: 'back home, the count starts over',
      );
    });

    test('a no-legal-move pass with a token out ends the run', () {
      final StuckHomeCounter c = StuckHomeCounter();
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      expect(
        c.turnPassed(
          seat: 0,
          reason: 'no_legal_move',
          tokens: const <int>[55, -1, -1, -1],
        ),
        0,
      );
    });

    test('a three-sixes pass or an unknown reason leaves the count', () {
      final StuckHomeCounter c = StuckHomeCounter();
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      expect(c.turnPassed(seat: 0, reason: 'three_sixes', tokens: _home), 1);
      expect(c.turnPassed(seat: 0, reason: null, tokens: _home), 1);
    });

    test('clear and forget', () {
      final StuckHomeCounter c = StuckHomeCounter(threshold: 2);
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      c.turnPassed(seat: 0, reason: 'no_legal_move', tokens: _home);
      c.turnPassed(seat: 1, reason: 'no_legal_move', tokens: _home);
      expect(c.shows(0), isTrue);
      c.forget(0);
      expect(c.countOf(0), 0);
      expect(c.countOf(1), 1);
      c.clear();
      expect(c.countOf(1), 0);
    });

    test('the phrase turns with the count', () {
      expect(
        <int>[for (int n = 3; n <= 8; n++) stuckHomePhraseIndex(n)],
        <int>[0, 1, 2, 0, 1, 2],
      );
      expect(stuckHomePhraseIndex(-4), 0);
    });
  });

  group('X303 phrases and labels, plural forms', () {
    final AppLocalizations en = lookupAppLocalizations(const Locale('en'));
    final AppLocalizations ar = lookupAppLocalizations(const Locale('ar'));

    test('English', () {
      expect(
        en.stuckHomeLine1(1),
        'Once stuck inside, bored of you playing '
        'alone',
      );
      expect(
        en.stuckHomeLine1(7),
        '7 times stuck inside, bored of you '
        'playing alone',
      );
      expect(en.stuckHomeLine2(1), 'One turn waiting for a six. Where is it?');
      expect(en.stuckHomeLine2(4), '4 turns waiting for a six. Where is it?');
      expect(
        en.stuckHomeLine3(1),
        'Once without a six. Someone open the '
        'door!',
      );
      expect(
        en.stuckHomeLine3(5),
        '5 times without a six. Someone open the '
        'door!',
      );
      expect(en.stuckHomeLabel('Sam', 1), 'Sam is stuck at home, 1 turn');
      expect(en.stuckHomeLabel('Sam', 7), 'Sam is stuck at home, 7 turns');
    });

    test('Arabic: one, two, few (3 to 10), many and other (11 and up)', () {
      const String tail1 = 'وأنا جوّا، مليت لحالكم عم تلعبوا';
      expect(ar.stuckHomeLine1(1), 'مرة وحدة $tail1');
      expect(ar.stuckHomeLine1(2), 'مرتين $tail1');
      expect(ar.stuckHomeLine1(7), '7 مرات $tail1');
      expect(ar.stuckHomeLine1(10), '10 مرات $tail1');
      expect(ar.stuckHomeLine1(11), '11 مرة $tail1');
      expect(ar.stuckHomeLine1(100), '100 مرة $tail1');
      expect(ar.stuckHomeLine2(2), 'صرلي دورين عم استنّى الستة، وينها؟');
      expect(ar.stuckHomeLine2(3), 'صرلي 3 أدوار عم استنّى الستة، وينها؟');
      expect(ar.stuckHomeLine2(12), 'صرلي 12 دور عم استنّى الستة، وينها؟');
      expect(ar.stuckHomeLine3(1), 'مرة بلا ستة، حدا يفتحلي الباب!');
      expect(ar.stuckHomeLine3(4), '4 مرات بلا ستة، حدا يفتحلي الباب!');
      expect(ar.stuckHomeLabel('سام', 1), 'سام لسّا جوّا البيت، دور واحد');
      expect(ar.stuckHomeLabel('سام', 2), 'سام لسّا جوّا البيت، دورين');
      expect(ar.stuckHomeLabel('سام', 7), 'سام لسّا جوّا البيت، 7 أدوار');
      expect(ar.stuckHomeLabel('سام', 20), 'سام لسّا جوّا البيت، 20 دور');
    });

    test('stuckHomeLine picks by count in both languages', () {
      expect(stuckHomeLine(en, 3), en.stuckHomeLine1(3));
      expect(stuckHomeLine(en, 4), en.stuckHomeLine2(4));
      expect(stuckHomeLine(ar, 5), ar.stuckHomeLine3(5));
    });
  });

  group('X303 on the game screen', () {
    /// A four-seat table seen from seat 0. Seat 1 (Bob) has every token at
    /// home; seat 0 has one out.
    Future<Scn> mount(
      WidgetTester tester, {
      Locale locale = const Locale('en'),
      bool reduced = false,
    }) async {
      phoneSurface(tester);
      final RollTrayDrive drive = await mountScreen(
        tester,
        mySeat: 0,
        players: 4,
        locale: locale,
        disableAnimations: reduced,
        turn: awaitRollTurn(1),
        seats: quadSeats(
          mySeat: 0,
          tokens: const <int, List<int>>{
            0: <int>[3, -1, -1, -1],
          },
        ),
      );
      return Scn('X303 ${locale.languageCode}', tester, drive);
    }

    int k = 0;

    /// Seat 1 rolls a 3 with every token at home: the turn passes.
    Future<void> stuckTurn(Scn s) async {
      k++;
      await s.push('rolled', rolledFrame(1, 3, k, legal: const <int>[]));
      await s.push('turn_passed', <String, Object?>{
        'seat': 1,
        'reason': 'no_legal_move',
      });
      await s.push('turn', turnFrame(1));
      await s.pump(const Duration(milliseconds: 50));
    }

    setUp(() => k = 0);

    testWidgets('nothing for two stuck turns; the third shows the sticker on '
        'Bob\'s seat with the count, one live region', (tester) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final Scn s = await mount(tester);
      try {
        await stuckTurn(s);
        await stuckTurn(s);
        expect(find.byKey(_stuckKey(1)), findsNothing, reason: s.why('<3'));
        await stuckTurn(s);
        expect(find.byKey(_stuckKey(1)), findsOneWidget, reason: s.why('3'));
        final SemanticsNode node = tester.getSemantics(
          find.byKey(_stuckKey(1)),
        );
        expect(node.label, 'Bob is stuck at home, 3 turns');
        expect(node.flagsCollection.isLiveRegion, isTrue);
        final Text count = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('stuck-sticker-count')),
            matching: find.byType(Text),
          ),
        );
        expect(count.data, '3');
        final Text line = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('stuck-sticker-line-1')),
            matching: find.byType(Text),
          ),
        );
        expect(line.data, '3 times stuck inside, bored of you playing alone');
        // Inside Bob's yard.
        final Rect board = boardSquare(tester);
        final Rect yard = yardQuadrantViewRect(board, 1, 0);
        final Rect got = tester.getRect(find.byKey(_stuckKey(1)));
        expect(got.left, moreOrLessEquals(yard.left, epsilon: 0.5));
        expect(got.top, moreOrLessEquals(yard.top, epsilon: 0.5));
        expect(got.width, moreOrLessEquals(yard.width, epsilon: 0.5));
        // Exactly one live region for the sticker, however long it is up.
        int liveCount() {
          int n = 0;
          void walk(SemanticsNode at) {
            if (at.flagsCollection.isLiveRegion &&
                at.label.contains('stuck at home')) {
              n++;
            }
            at.visitChildren((SemanticsNode child) {
              walk(child);
              return true;
            });
          }

          walk(
            tester
                .binding
                .renderViews
                .first
                .owner!
                .semanticsOwner!
                .rootSemanticsNode!,
          );
          return n;
        }

        expect(liveCount(), 1);
        await s.pump(const Duration(milliseconds: 1000));
        expect(liveCount(), 1);
      } finally {
        await releaseGame(tester, s.drive);
        handle.dispose();
      }
    });

    testWidgets('each further stuck turn shows the new count; the sticker '
        'leaves on its own', (tester) async {
      final Scn s = await mount(tester);
      try {
        for (int i = 0; i < 4; i++) {
          await stuckTurn(s);
        }
        final Text count = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const Key('stuck-sticker-count')),
            matching: find.byType(Text),
          ),
        );
        expect(count.data, '4');
        await s.pump(kStuckStickerLife);
        expect(find.byKey(_stuckKey(1)), findsNothing, reason: s.why('gone'));
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('getting a token out takes the sticker down and starts the '
        'count over', (tester) async {
      final Scn s = await mount(tester);
      try {
        for (int i = 0; i < 3; i++) {
          await stuckTurn(s);
        }
        expect(find.byKey(_stuckKey(1)), findsOneWidget);
        k++;
        await s.push('rolled', rolledFrame(1, 6, k, legal: const <int>[0]));
        await s.push('moved', movedFrame(1, 0, -1, 0));
        await s.pump(const Duration(milliseconds: 50));
        expect(
          find.byKey(_stuckKey(1)),
          findsNothing,
          reason: s.why('a token is out'),
        );
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('a seat with a token out never gets the sticker', (
      tester,
    ) async {
      final Scn s = await mount(tester);
      try {
        for (int i = 0; i < 4; i++) {
          k++;
          await s.push('turn', turnFrame(0));
          await s.push('rolled', rolledFrame(0, 3, k, legal: const <int>[]));
          await s.push('turn_passed', <String, Object?>{
            'seat': 0,
            'reason': 'no_legal_move',
          });
          await s.pump(const Duration(milliseconds: 50));
        }
        expect(find.byKey(_stuckKey(0)), findsNothing, reason: s.why('out'));
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('reduced motion: whole and still', (tester) async {
      final Scn s = await mount(tester, reduced: true);
      try {
        for (int i = 0; i < 3; i++) {
          await stuckTurn(s);
        }
        final Iterable<Transform> transforms = tester.widgetList<Transform>(
          find.descendant(
            of: find.byKey(_stuckKey(1)),
            matching: find.byType(Transform),
          ),
        );
        expect(transforms, isNotEmpty);
        for (final Transform t in transforms) {
          expect(t.transform.isIdentity(), isTrue, reason: s.why('still'));
        }
        for (final Opacity o in tester.widgetList<Opacity>(
          find.descendant(
            of: find.byKey(_stuckKey(1)),
            matching: find.byType(Opacity),
          ),
        )) {
          expect(o.opacity, 1);
        }
      } finally {
        await releaseGame(tester, s.drive);
      }
    });

    testWidgets('Arabic, right to left: the Arabic line and label', (
      tester,
    ) async {
      final SemanticsHandle handle = tester.ensureSemantics();
      final Scn s = await mount(tester, locale: const Locale('ar'));
      try {
        for (int i = 0; i < 6; i++) {
          await stuckTurn(s);
        }
        final Finder line = find.descendant(
          of: find.byKey(const Key('stuck-sticker-line-1')),
          matching: find.byType(Text),
        );
        expect(
          tester.widget<Text>(line).data,
          '6 مرات وأنا جوّا، مليت لحالكم عم تلعبوا',
        );
        expect(Directionality.of(tester.element(line)), TextDirection.rtl);
        expect(
          tester.getSemantics(find.byKey(_stuckKey(1))).label,
          endsWith('لسّا جوّا البيت، 6 أدوار'),
        );
      } finally {
        await releaseGame(tester, s.drive);
        handle.dispose();
      }
    });
  });
}
