// Proof for docs/PROTOCOL.md section 44.5 (order 755): the points formula.
//
// Written from the spec and the interface block of the order. The formula is
// pure, so there is no seed: every value is fixed and every failure names the
// input it was given.

import 'package:ludo_server/src/points.dart';
import 'package:test/test.dart';

void main() {
  group('levelFor', () {
    const Map<int, int> table = <int, int>{
      0: 1,
      1: 1,
      49: 1,
      50: 2,
      51: 2,
      199: 2,
      200: 3,
      449: 3,
      450: 4,
      799: 4,
      800: 5,
      1250: 6,
    };
    table.forEach((int points, int level) {
      test('points $points is level $level', () {
        expect(
          levelFor(points),
          level,
          reason: 'levelFor($points) must be floor(sqrt($points / 50)) + 1 '
              '= $level (section 44.5)',
        );
      });
    });

    test('is monotone from 0 to 5000 and steps exactly at 50*(n-1)^2', () {
      int previous = levelFor(0);
      for (int p = 1; p <= 5000; p++) {
        final int level = levelFor(p);
        expect(
          level >= previous,
          isTrue,
          reason: 'level fell from $previous to $level at points=$p',
        );
        if (level != previous) {
          expect(
            p,
            nextLevelPoints(previous),
            reason: 'level rose from $previous to $level at points=$p, '
                'expected the step at ${nextLevelPoints(previous)}',
          );
        }
        previous = level;
      }
    });
  });

  group('nextLevelPoints', () {
    const Map<int, int> table = <int, int>{
      1: 50,
      2: 200,
      3: 450,
      4: 800,
      10: 5000,
    };
    table.forEach((int level, int points) {
      test('level $level ends at $points', () {
        expect(
          nextLevelPoints(level),
          points,
          reason: 'nextLevelPoints($level) must be 50 * $level * $level',
        );
      });
    });

    test('is the first point total of the next level, and one less is not', () {
      for (int level = 1; level <= 30; level++) {
        final int next = nextLevelPoints(level);
        expect(
          levelFor(next),
          level + 1,
          reason: 'levelFor(nextLevelPoints($level) = $next) must be '
              '${level + 1}',
        );
        expect(
          levelFor(next - 1),
          level,
          reason: 'levelFor(${next - 1}) must still be $level',
        );
      }
    });
  });

  group('pointsForWin', () {
    test('no human opponent gives 0 at any level', () {
      for (final int level in <int>[1, 2, 4, 10, 50]) {
        expect(
          pointsForWin(humanOpponents: 0, levelBefore: level),
          0,
          reason: 'H=0 level=$level must give 0 (computer-only game)',
        );
      }
    });

    const List<(int, int, int)> cases = <(int, int, int)>[
      // humanOpponents, levelBefore, expected
      (1, 1, 10),
      (2, 1, 20),
      (3, 1, 30),
      (1, 4, 16),
      (3, 4, 36),
      (3, 2, 32),
      (1, 10, 28),
    ];
    for (final (int h, int level, int expected) in cases) {
      test('H=$h at level $level gives $expected', () {
        expect(
          pointsForWin(humanOpponents: h, levelBefore: level),
          expected,
          reason: 'pointsForWin(H=$h, level=$level) must be '
              '10*$h + 2*(${level - 1}) = $expected',
        );
      });
    }

    test(
      'a higher level never pays less, a human opponent always pays more',
      () {
        for (int h = 1; h <= 3; h++) {
          int previous = -1;
          for (int level = 1; level <= 20; level++) {
            final int p = pointsForWin(humanOpponents: h, levelBefore: level);
            expect(
              p > previous,
              isTrue,
              reason: 'H=$h level=$level gave $p, not above $previous',
            );
            previous = p;
          }
        }
        expect(
          pointsForWin(humanOpponents: 2, levelBefore: 3) >
              pointsForWin(humanOpponents: 1, levelBefore: 3),
          isTrue,
          reason: 'two humans must pay more than one at the same level',
        );
      },
    );
  });
}
