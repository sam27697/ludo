// docs/FAIRNESS.md section 2.5: everything the server adds to a game besides
// its chain follows from `chain_commit`. The expected values are literals,
// worked out with Python's hashlib:
//   sha256(b'game-id|' + b'a' * 64).hexdigest()[:16]
//   sha256(b'seat-seed|' + b'a' * 64 + b'|0').hexdigest()[:32]

import 'package:fair_dice/fair_dice.dart';
import 'package:test/test.dart';

void main() {
  final String commit = 'a' * 64;

  test('gameIdForChain matches the vector', () {
    expect(gameIdForChain(commit), '55e74e08e99d2b37');
  });

  const Map<int, String> seeds = <int, String>{
    0: 'b30aa1937a9ff007c513d08fb971e57f',
    1: '7a2e827cd78a2292375868217528d038',
    2: '093828de5c3426024c7699a1d91b7b3e',
  };
  seeds.forEach((int seat, String seed) {
    test('seatSeedForChain of seat $seat matches the vector', () {
      expect(seatSeedForChain(commit, seat), seed);
    });
  });

  test('another commitment gives another id and other seeds', () {
    final String other = 'b' * 64;
    expect(gameIdForChain(other), isNot(gameIdForChain(commit)));
    expect(seatSeedForChain(other, 0), isNot(seatSeedForChain(commit, 0)));
  });
}
