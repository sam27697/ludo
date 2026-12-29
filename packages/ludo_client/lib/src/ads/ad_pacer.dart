// Section 55.2 on the phone (X330d): when an ad after a finished game is
// allowed. The server sets the limits; this file keeps the counts they are
// measured against, on the device only, in SharedPreferences.

import 'package:shared_preferences/shared_preferences.dart';

import '../app_notice.dart' show AdLimits;

/// The counts behind [AdPacer.due], as stored.
class AdCounts {
  const AdCounts({
    this.finishedGames = 0,
    this.gamesSinceAd = 0,
    this.lastAdAtMs,
    this.day,
    this.adsToday = 0,
  });

  /// Games played to the end on this install.
  final int finishedGames;

  /// Games played to the end since the last ad, or since install.
  final int gamesSinceAd;

  /// When the last ad was shown, epoch milliseconds.
  final int? lastAdAtMs;

  /// The local day [adsToday] counts, `YYYY-MM-DD`.
  final String? day;
  final int adsToday;

  @override
  bool operator ==(Object other) =>
      other is AdCounts &&
      other.finishedGames == finishedGames &&
      other.gamesSinceAd == gamesSinceAd &&
      other.lastAdAtMs == lastAdAtMs &&
      other.day == day &&
      other.adsToday == adsToday;

  @override
  int get hashCode =>
      Object.hash(finishedGames, gamesSinceAd, lastAdAtMs, day, adsToday);
}

/// The local calendar day of [at], `YYYY-MM-DD`.
String adDayOf(DateTime at) {
  final DateTime local = at.toLocal();
  String two(int n) => n.toString().padLeft(2, '0');
  return <String>['${local.year}', two(local.month), two(local.day)].join('-');
}

/// True when [limits] allow an ad now, given [counts]: past the grace games,
/// at least `every_games` finished games since the last ad, at least
/// `gap_seconds` since it, and fewer than `daily` ads today.
bool adDue(AdLimits limits, AdCounts counts, DateTime now) {
  if (counts.finishedGames <= limits.graceGames) {
    return false;
  }
  if (counts.gamesSinceAd < limits.everyGames) {
    return false;
  }
  final int? last = counts.lastAdAtMs;
  if (last != null &&
      now.millisecondsSinceEpoch - last < limits.gapSeconds * 1000) {
    return false;
  }
  final int today = counts.day == adDayOf(now) ? counts.adsToday : 0;
  return today < limits.daily;
}

/// [counts] after one more game played to the end.
AdCounts afterFinishedGame(AdCounts counts) => AdCounts(
  finishedGames: counts.finishedGames + 1,
  gamesSinceAd: counts.gamesSinceAd + 1,
  lastAdAtMs: counts.lastAdAtMs,
  day: counts.day,
  adsToday: counts.adsToday,
);

/// [counts] after an ad was shown at [now].
AdCounts afterAdShown(AdCounts counts, DateTime now) {
  final String day = adDayOf(now);
  return AdCounts(
    finishedGames: counts.finishedGames,
    gamesSinceAd: 0,
    lastAdAtMs: now.millisecondsSinceEpoch,
    day: day,
    adsToday: (counts.day == day ? counts.adsToday : 0) + 1,
  );
}

/// The stored counts. A read or write that fails changes nothing and is
/// never fatal: the worst case is one ad more or less.
class AdPacer {
  static const String _finished = 'ads_finished_games';
  static const String _since = 'ads_games_since_ad';
  static const String _last = 'ads_last_at_ms';
  static const String _day = 'ads_day';
  static const String _today = 'ads_today';

  static Future<AdCounts> load() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      return AdCounts(
        finishedGames: prefs.getInt(_finished) ?? 0,
        gamesSinceAd: prefs.getInt(_since) ?? 0,
        lastAdAtMs: prefs.getInt(_last),
        day: prefs.getString(_day),
        adsToday: prefs.getInt(_today) ?? 0,
      );
    } catch (_) {
      return const AdCounts();
    }
  }

  static Future<void> store(AdCounts counts) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_finished, counts.finishedGames);
      await prefs.setInt(_since, counts.gamesSinceAd);
      final int? last = counts.lastAdAtMs;
      if (last == null) {
        await prefs.remove(_last);
      } else {
        await prefs.setInt(_last, last);
      }
      final String? day = counts.day;
      if (day == null) {
        await prefs.remove(_day);
      } else {
        await prefs.setString(_day, day);
      }
      await prefs.setInt(_today, counts.adsToday);
    } catch (_) {
      // Storage refused: the counts stay as they were.
    }
  }
}
