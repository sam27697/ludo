// docs/PROTOCOL.md section 51.3: the weekly league. Pure functions for the
// week and the league of a level, the ranking, and a small cache of the
// tables built from the account store. Nothing here awards points: the week's
// points are the section 44.5 points an account was already given, summed by
// `AccountStore.recordGame` under the week they were won in.

import 'account_store.dart';
import 'clock.dart';
import 'points.dart';

/// Section 51.3 item 4: the most rows a table answer carries.
const int leagueTableRows = 30;

/// Section 51.3 item 6: how long a built table is reused.
const Duration leagueCacheLife = Duration(seconds: 60);

/// Section 51.3 item 1: Monday 00:00 UTC of the ISO week [at] falls in.
DateTime weekStartOf(DateTime at) {
  final DateTime utc = at.toUtc();
  final DateTime day = DateTime.utc(utc.year, utc.month, utc.day);
  return day.subtract(Duration(days: day.weekday - DateTime.monday));
}

/// Section 51.3 item 1: the ISO week key of [at], `YYYY-Www`, for example
/// `2026-W52`. The year is the ISO week-numbering year, the year of the
/// week's Thursday.
String weekKeyOf(DateTime at) {
  final DateTime monday = weekStartOf(at);
  final DateTime thursday = monday.add(const Duration(days: 3));
  final DateTime jan1 = DateTime.utc(thursday.year);
  final int dayOfYear = thursday.difference(jan1).inDays;
  final int week = dayOfYear ~/ 7 + 1;
  return '${thursday.year.toString().padLeft(4, '0')}-W'
      '${week.toString().padLeft(2, '0')}';
}

/// The key of the week before the one [at] falls in.
String previousWeekKeyOf(DateTime at) =>
    weekKeyOf(weekStartOf(at).subtract(const Duration(days: 7)));

/// Section 51.3 item 2: the league of a level. 1: levels 1 and 2; 2: 3 and
/// 4; 3: 5 and 6; 4: 7 to 9; 5: 10 and up.
int leagueForLevel(int level) {
  if (level <= 2) {
    return 1;
  }
  if (level <= 4) {
    return 2;
  }
  if (level <= 6) {
    return 3;
  }
  if (level <= 9) {
    return 4;
  }
  return 5;
}

/// One account's standing in one week's league.
class LeagueEntry {
  const LeagueEntry({
    required this.hash,
    required this.league,
    required this.points,
    required this.reachedMs,
  });

  final String hash;
  final int league;
  final int points;

  /// When [points] was reached: the time of the last game that added points
  /// this week, or of the first game of the week while it has none.
  final int reachedMs;
}

/// Section 51.3 item 3: most weekly points first; equal points, whoever
/// reached them first; still equal, the account hash in byte order. No two
/// entries share a rank.
int compareLeagueEntries(LeagueEntry a, LeagueEntry b) {
  if (a.points != b.points) {
    return b.points.compareTo(a.points);
  }
  if (a.reachedMs != b.reachedMs) {
    return a.reachedMs.compareTo(b.reachedMs);
  }
  return a.hash.compareTo(b.hash);
}

/// The ranked tables of one week, one list per league, best first.
class LeagueWeek {
  LeagueWeek(this.key, Iterable<LeagueEntry> entries) {
    for (final LeagueEntry e in entries) {
      tables.putIfAbsent(e.league, () => <LeagueEntry>[]).add(e);
    }
    for (final List<LeagueEntry> table in tables.values) {
      table.sort(compareLeagueEntries);
      for (int i = 0; i < table.length; i++) {
        _rank[table[i].hash] = i + 1;
        _entry[table[i].hash] = table[i];
      }
    }
  }

  final String key;
  final Map<int, List<LeagueEntry>> tables = <int, List<LeagueEntry>>{};
  final Map<String, int> _rank = <String, int>{};
  final Map<String, LeagueEntry> _entry = <String, LeagueEntry>{};

  /// The 1-based rank of [hash] in its league, or null when it did not play
  /// this week.
  int? rankOf(String hash) => _rank[hash];

  LeagueEntry? entryOf(String hash) => _entry[hash];

  List<LeagueEntry> table(int league) =>
      tables[league] ?? const <LeagueEntry>[];
}

/// Builds and caches the current and the previous week from the account
/// store, at most once per [leagueCacheLife], and again at once when the
/// week turns.
class LeagueBoard {
  LeagueBoard({required this.store, required this.clock, this.nameOf});

  final AccountStore store;
  final Clock clock;

  /// Section 58 rule 6: how a stored name reads in a row. Null leaves it.
  final String Function(String name)? nameOf;

  DateTime? _builtAt;
  String? _builtFor;
  LeagueWeek? _current;
  LeagueWeek? _previous;

  /// Drops the cache, so the next read walks the store again.
  void invalidate() {
    _builtAt = null;
  }

  ({LeagueWeek current, LeagueWeek previous}) weeks() {
    final DateTime now = clock.now;
    final String key = weekKeyOf(now);
    final DateTime? builtAt = _builtAt;
    if (builtAt == null ||
        _builtFor != key ||
        now.difference(builtAt) >= leagueCacheLife ||
        now.isBefore(builtAt)) {
      final String previousKey = previousWeekKeyOf(now);
      final List<LeagueEntry> current = <LeagueEntry>[];
      final List<LeagueEntry> previous = <LeagueEntry>[];
      store.forEachWeek((AccountWeeks w) {
        final AccountWeek? thisWeek = w.weekOf(key);
        if (thisWeek != null) {
          current.add(LeagueEntry(
            hash: w.hash,
            league: thisWeek.league,
            points: thisWeek.points,
            reachedMs: thisWeek.reachedMs,
          ));
        }
        final AccountWeek? lastWeek = w.weekOf(previousKey);
        if (lastWeek != null) {
          previous.add(LeagueEntry(
            hash: w.hash,
            league: lastWeek.league,
            points: lastWeek.points,
            reachedMs: lastWeek.reachedMs,
          ));
        }
      });
      _current = LeagueWeek(key, current);
      _previous = LeagueWeek(previousKey, previous);
      _builtAt = now;
      _builtFor = key;
    }
    return (current: _current!, previous: _previous!);
  }

  /// Section 51.3 item 4: the answer of `GET /account/league` for [hash].
  Map<String, Object?> answerFor(String hash) {
    final DateTime now = clock.now;
    final ({LeagueWeek current, LeagueWeek previous}) w = weeks();
    final Map<String, Object?>? me = store.read(hash);
    final int myLevel = levelFor((me?['points'] as int?) ?? 0);
    final LeagueEntry? mine = w.current.entryOf(hash);
    final int league = mine?.league ?? leagueForLevel(myLevel);
    final List<LeagueEntry> table = w.current.table(league);
    final DateTime ends = weekStartOf(now).add(const Duration(days: 7));
    final List<Map<String, Object?>> rows = <Map<String, Object?>>[];
    for (int i = 0; i < table.length && i < leagueTableRows; i++) {
      final Map<String, Object?>? row = _row(table[i], i + 1, hash);
      if (row != null) {
        rows.add(row);
      }
    }
    final int? myRank = w.current.rankOf(hash);
    final LeagueEntry? last = w.previous.entryOf(hash);
    return <String, Object?>{
      'week': w.current.key,
      'ends_ms': ends.millisecondsSinceEpoch,
      'seconds_left': ends.difference(now).inSeconds,
      'league': league,
      'players': table.length,
      'rows': rows,
      'me': myRank == null || mine == null
          ? null
          : <String, Object?>{'rank': myRank, 'points': mine.points},
      'last_week': last == null
          ? null
          : <String, Object?>{
              'week': w.previous.key,
              'league': last.league,
              'rank': w.previous.rankOf(hash),
              'players': w.previous.table(last.league).length,
              'points': last.points,
            },
    };
  }

  Map<String, Object?>? _row(LeagueEntry e, int rank, String viewer) {
    final Map<String, Object?>? doc = store.read(e.hash);
    if (doc == null) {
      return null;
    }
    final String photo = (doc['photo'] as String?) ?? '';
    final String name = doc['name']! as String;
    return <String, Object?>{
      'rank': rank,
      'name': nameOf?.call(name) ?? name,
      'level': levelFor((doc['points'] as int?) ?? 0),
      'points': e.points,
      if (photo.isNotEmpty) 'photo': photo,
      if (e.hash == viewer) 'me': true,
    };
  }
}
