// docs/PROTOCOL.md section 44.5: the points formula, in one place so the
// socket, the routes and the client share a single definition.
//
// Points never go down. A loss gives nothing and is still counted by the
// store.

/// The level of a player holding [points] in total (0 or more):
/// `floor(sqrt(points / 50)) + 1`. Level 1 is 0-49, level 2 is 50-199,
/// level 3 is 200-449, level 4 is 450-799.
int levelFor(int points) {
  if (points < 0) {
    throw ArgumentError.value(points, 'points', 'must not be negative');
  }
  // Integer steps only, so a boundary never rounds wrong.
  int level = 1;
  while (nextLevelPoints(level) <= points) {
    level++;
  }
  return level;
}

/// The total at which the level after [level] starts: `50 * level * level`.
int nextLevelPoints(int level) => 50 * level * level;

/// What a win is worth. [humanOpponents] is the number of human opponents in
/// that game and [levelBefore] the winner's level before the win. A game with
/// no human opponent gives nothing.
int pointsForWin({required int humanOpponents, required int levelBefore}) {
  if (humanOpponents < 0) {
    throw ArgumentError.value(
      humanOpponents,
      'humanOpponents',
      'must not be negative',
    );
  }
  if (levelBefore < 1) {
    throw ArgumentError.value(levelBefore, 'levelBefore', 'must be 1 or more');
  }
  if (humanOpponents == 0) {
    return 0;
  }
  return 10 * humanOpponents + 2 * (levelBefore - 1);
}
