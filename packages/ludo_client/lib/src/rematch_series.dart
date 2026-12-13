// In-memory "Sahra" rematch series scoreboard for one sitting of friends.
// Tracks wins per seat across rematches in the same room and resets whenever
// the room changes, the player leaves, or the group breaks up. Pure Dart with
// no storage or server changes.

import 'dart:math' as math;

import 'package:meta/meta.dart';

import 'net/snapshot.dart' show RoomSnapshot, RoomState, SeatState;

/// One player's standing in the current rematch sitting.
@immutable
class SeriesStanding {
  const SeriesStanding({
    required this.seat,
    required this.name,
    required this.wins,
    required this.isLeader,
    this.isMine = false,
  });

  /// Seat index `0..3`.
  final int seat;

  /// Display label resolved by the caller for this seat.
  final String name;

  /// Games won by this player in the current sitting.
  final int wins;

  /// True only when this player holds the sole highest win count above zero.
  final bool isLeader;

  /// True when this standing is the local player's seat.
  final bool isMine;

  @override
  bool operator ==(Object other) {
    return other is SeriesStanding &&
        other.seat == seat &&
        other.name == name &&
        other.wins == wins &&
        other.isLeader == isLeader &&
        other.isMine == isMine;
  }

  @override
  int get hashCode => Object.hash(seat, name, wins, isLeader, isMine);
}

/// Client-only series tracker held in memory by `RoomController`.
///
/// Each finished game with a valid winning seat increments that seat's win
/// count once (deduplicated by game id or chain key so reconnects and resyncs
/// never double-count). The tracker resets when the room code changes, when a
/// fresh non-rematch lobby opens, when fewer than two players remain in a
/// lobby, or when fewer than two players carry over between games.
class RematchSeries {
  String? _roomCode;
  final Set<String> _recordedGames = <String>{};
  int _gamesPlayed = 0;

  /// One row per player of the sitting, keyed by the seat they sat in at the
  /// last counted game. A row follows its player when a rematch start moves
  /// them onto another seat (PROTOCOL 16.4), matched by name.
  List<_Tally> _tallies = <_Tally>[];
  Map<String, int> _lastRoster = <String, int>{};

  /// Number of finished games counted in this sitting.
  int get gamesPlayed => _gamesPlayed;

  /// True when no finished game has been counted in this sitting yet.
  bool get isEmpty => _gamesPlayed == 0;

  /// Room code this sitting belongs to, or null when empty.
  String? get roomCode => _roomCode;

  /// Clears all series counts.
  void reset() {
    _roomCode = null;
    _recordedGames.clear();
    _gamesPlayed = 0;
    _tallies = <_Tally>[];
    _lastRoster = <String, int>{};
  }

  /// Records a finished game snapshot once.
  void recordFinished(RoomSnapshot snapshot) {
    if (snapshot.state != RoomState.finished) {
      return;
    }
    final int? winner = snapshot.winner;
    if (winner == null) {
      return;
    }
    final bool winnerPresent = snapshot.seats.any(
      (SeatState s) => s.seat == winner,
    );
    if (!winnerPresent) {
      return;
    }
    if (_roomCode != null && _roomCode != snapshot.code) {
      reset();
    }
    final String gameKey = _gameKeyOf(snapshot);
    if (_recordedGames.contains(gameKey)) {
      return;
    }

    final Map<String, int> nextRoster = _rosterOf(snapshot.seats);
    if (_gamesPlayed > 0 && !_sameGroup(_lastRoster, nextRoster)) {
      reset();
    }

    _roomCode = snapshot.code;
    _recordedGames.add(gameKey);
    _gamesPlayed += 1;

    final List<_Tally> next = <_Tally>[
      for (final SeatState seat in snapshot.seats)
        _Tally(seat: seat.seat, name: seat.name.trim(), wins: _winsOf(seat)),
    ];
    for (final _Tally row in next) {
      if (row.seat == winner) {
        row.wins += 1;
      }
    }
    _tallies = next;
    _lastRoster = nextRoster;
  }

  /// Keeps the sitting honest across lobby updates and departures.
  void syncLobby(RoomSnapshot room) {
    if (_roomCode != null && _roomCode != room.code) {
      reset();
      return;
    }
    if (room.state != RoomState.lobby) {
      return;
    }
    if (room.rematch == null) {
      // A plain lobby with no rematch state is a fresh gathering, not a series.
      reset();
      return;
    }
    if (_gamesPlayed > 0 && room.seats.length < 2) {
      // Everyone else left the table, so the group broke up.
      reset();
      return;
    }
    if (_gamesPlayed > 0 && !_sameGroup(_lastRoster, _rosterOf(room.seats))) {
      reset();
    }
  }

  /// Builds standings for [seats] in ascending seat order, marking the sole
  /// leader (highest win count above zero, no tie).
  List<SeriesStanding> standingsFor({
    required List<SeatState> seats,
    required Map<int, String> displayNames,
    int? mySeat,
  }) {
    if (_gamesPlayed == 0 || seats.isEmpty) {
      return const <SeriesStanding>[];
    }
    final List<SeatState> ordered = List<SeatState>.of(seats)
      ..sort((SeatState a, SeatState b) => a.seat.compareTo(b.seat));

    int maxWins = 0;
    final Map<int, int> counts = <int, int>{};
    for (final SeatState seat in ordered) {
      final int wins = _winsOf(seat);
      counts[seat.seat] = wins;
      if (wins > maxWins) {
        maxWins = wins;
      }
    }

    int leaderCount = 0;
    if (maxWins > 0) {
      for (final int wins in counts.values) {
        if (wins == maxWins) {
          leaderCount += 1;
        }
      }
    }

    return <SeriesStanding>[
      for (final SeatState seat in ordered)
        SeriesStanding(
          seat: seat.seat,
          name: displayNames[seat.seat] ?? seat.name,
          wins: counts[seat.seat] ?? 0,
          isLeader:
              maxWins > 0 &&
              leaderCount == 1 &&
              (counts[seat.seat] ?? 0) == maxWins,
          isMine: mySeat != null && seat.seat == mySeat,
        ),
    ];
  }

  /// Wins so far for the player now in [seat]: the row for the same seat and
  /// name, else the one row with that name (a player the rematch start moved
  /// to another seat), else zero (a newcomer, or a name two rows share).
  int _winsOf(SeatState seat) {
    final String name = seat.name.trim();
    for (final _Tally row in _tallies) {
      if (row.seat == seat.seat && row.name == name) {
        return row.wins;
      }
    }
    final List<_Tally> byName = <_Tally>[
      for (final _Tally row in _tallies)
        if (row.name == name) row,
    ];
    return byName.length == 1 ? byName.single.wins : 0;
  }

  static String _gameKeyOf(RoomSnapshot snapshot) {
    final String? id = snapshot.gameId;
    if (id != null && id.isNotEmpty) {
      return id;
    }
    final String chainKey = '${snapshot.chainCommit}#${snapshot.chainIndex}';
    return chainKey;
  }

  /// The group by player name, counted so two players with the same name
  /// stay two, and so a seat move at a rematch start does not read as a
  /// different group.
  static Map<String, int> _rosterOf(List<SeatState> seats) {
    final Map<String, int> roster = <String, int>{};
    for (final SeatState seat in seats) {
      final String name = seat.name.trim();
      roster[name] = (roster[name] ?? 0) + 1;
    }
    return roster;
  }

  /// Same group when at least two players of the last counted game are
  /// still here.
  static bool _sameGroup(Map<String, int> previous, Map<String, int> current) {
    if (previous.isEmpty) {
      return true;
    }
    int shared = 0;
    previous.forEach((String name, int count) {
      shared += math.min(count, current[name] ?? 0);
    });
    return shared >= 2;
  }
}

class _Tally {
  _Tally({required this.seat, required this.name, required this.wins});

  final int seat;
  final String name;
  int wins;
}
