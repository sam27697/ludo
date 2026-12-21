// How many turns in a row each seat has spent stuck at home: every
// unfinished token in the yard and the turn passed with no legal move. Pure
// Dart, so it is tested on its own. It reads only what the server already
// sent (`turn_passed` and the seats' tokens) and decides nothing about the
// game: the count only picks when the stuck sticker shows and what it says.

/// Progress value of a token still in the yard.
const int _yard = -1;

/// Progress value of a finished token.
const int _finished = 57;

/// Stuck turns in a row before the sticker shows. Two in a row is ordinary
/// luck in Ludo (a six comes one roll in six); three is when it starts to
/// feel long, so the third such turn is the first one the table sees.
const int kStuckHomeThreshold = 3;

/// The `turn_passed` reason that counts. `three_sixes` cannot leave a seat
/// at home (its first six brings a token out), so it never counts.
const String kStuckHomeReason = 'no_legal_move';

/// How many phrases the sticker rotates through: `stuckHomeLine1` to
/// `stuckHomeLine3`.
const int kStuckHomePhraseCount = 3;

/// True when [tokens] has at least one unfinished token and every unfinished
/// token is in the yard: the seat can only move on a six. The same reading
/// the no-move line's "needs a six" reason makes (no_move_reason.dart).
bool allUnfinishedAtHome(List<int> tokens) {
  bool any = false;
  for (final int progress in tokens) {
    if (progress == _finished) {
      continue;
    }
    if (progress != _yard) {
      return false;
    }
    any = true;
  }
  return any;
}

/// Which phrase a sticker for [count] stuck turns shows, zero based. The
/// count picks it, so the same count always reads the same on every phone
/// and the phrase changes from one stuck turn to the next.
int stuckHomePhraseIndex(int count) =>
    count < 0 ? 0 : count % kStuckHomePhraseCount;

/// Consecutive stuck turns per seat.
class StuckHomeCounter {
  StuckHomeCounter({this.threshold = kStuckHomeThreshold})
    : assert(threshold >= 1, 'a threshold of at least one turn');

  /// The count at which [shows] turns true.
  final int threshold;

  final Map<int, int> _counts = <int, int>{};

  /// Stuck turns in a row for [seat], zero when none.
  int countOf(int seat) => _counts[seat] ?? 0;

  /// Whether [seat] has been stuck long enough for the sticker.
  bool shows(int seat) => countOf(seat) >= threshold;

  /// A `turn_passed` for [seat] with its [reason], [tokens] being that
  /// seat's tokens as the room now holds them. A `no_legal_move` pass with
  /// every unfinished token at home adds one. A `no_legal_move` pass with a
  /// token out ends the run. Any other reason leaves the count as it was.
  /// Returns the count after the pass.
  int turnPassed({
    required int seat,
    required String? reason,
    required List<int> tokens,
  }) {
    if (reason != kStuckHomeReason) {
      return countOf(seat);
    }
    if (!allUnfinishedAtHome(tokens)) {
      _counts.remove(seat);
      return 0;
    }
    final int next = countOf(seat) + 1;
    _counts[seat] = next;
    return next;
  }

  /// The room now shows [tokens] for [seat]. A token out of the yard (the
  /// player got one out) ends the run; every token finished ends it too.
  /// Returns true when this cleared a count.
  bool syncTokens(int seat, List<int> tokens) {
    if (allUnfinishedAtHome(tokens)) {
      return false;
    }
    return _counts.remove(seat) != null;
  }

  /// A new game, or the seat left: nothing carries over.
  void clear() => _counts.clear();

  /// Forgets [seat] only.
  void forget(int seat) => _counts.remove(seat);
}
