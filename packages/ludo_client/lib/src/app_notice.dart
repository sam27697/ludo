// The notice the home screen asks for before any socket opens
// (docs/PROTOCOL.md section 48.3). The server publishes its switches at
// `GET /app-notice`: maintenance, chat, matching, computer play and the
// announcement. Home reads it when it first shows and again on every return to
// the foreground, and keeps the answer in [currentAppNotice] for the lobby and
// the waiting window. A notice that could not be read blocks nothing: the app
// behaves as with every switch at its default, and the server's own refusal at
// the socket stays the authority.

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'server_config.dart' as server_config;

/// How long one request for the notice may take.
const Duration kAppNoticeTimeout = Duration(seconds: 5);

/// The announcement the server is showing, in both languages.
class AppNoticeAnnouncement {
  const AppNoticeAnnouncement({required this.en, required this.ar, this.until});

  final String en;
  final String ar;

  /// Epoch milliseconds the announcement ends at, null for no end.
  final int? until;

  @override
  bool operator ==(Object other) =>
      other is AppNoticeAnnouncement &&
      other.en == en &&
      other.ar == ar &&
      other.until == until;

  @override
  int get hashCode => Object.hash(en, ar, until);
}

/// Section 55.2: the limits the server sets on ads while its ads switch is
/// on. Every value is a whole number of at least its floor; see
/// [parseAdLimits].
class AdLimits {
  const AdLimits({
    required this.graceGames,
    required this.everyGames,
    required this.gapSeconds,
    required this.daily,
  });

  /// Finished games after install that show no ad.
  final int graceGames;

  /// At most one ad per this many finished games.
  final int everyGames;

  /// The least time between two ads.
  final int gapSeconds;

  /// The most ads in one local day.
  final int daily;

  @override
  bool operator ==(Object other) =>
      other is AdLimits &&
      other.graceGames == graceGames &&
      other.everyGames == everyGames &&
      other.gapSeconds == gapSeconds &&
      other.daily == daily;

  @override
  int get hashCode => Object.hash(graceGames, everyGames, gapSeconds, daily);
}

/// Section 55.5: null (ads off) unless [raw] is an object whose four keys are
/// whole numbers: `grace_games` and `gap_seconds` at least 0, `every_games`
/// and `daily` at least 1. Anything else reads as ads off and never spoils
/// the rest of the notice.
AdLimits? parseAdLimits(Object? raw) {
  if (raw is! Map<String, Object?>) {
    return null;
  }
  final Object? grace = raw['grace_games'];
  final Object? every = raw['every_games'];
  final Object? gap = raw['gap_seconds'];
  final Object? daily = raw['daily'];
  if (grace is! int || every is! int || gap is! int || daily is! int) {
    return null;
  }
  if (grace < 0 || every < 1 || gap < 0 || daily < 1) {
    return null;
  }
  return AdLimits(
    graceGames: grace,
    everyGames: every,
    gapSeconds: gap,
    daily: daily,
  );
}

/// What the server says about its switches.
class AppNotice {
  const AppNotice({
    required this.maintenance,
    required this.chat,
    required this.matching,
    required this.computer,
    this.announcement,
    this.ads,
  });

  final bool maintenance;
  final bool chat;
  final bool matching;
  final bool computer;
  final AppNoticeAnnouncement? announcement;

  /// Section 55: the ad limits while the server's ads switch is on, null
  /// (no ads) otherwise.
  final AdLimits? ads;

  /// Every switch at its default: nothing is off and nothing is announced.
  static const AppNotice defaults = AppNotice(
    maintenance: false,
    chat: true,
    matching: true,
    computer: true,
  );

  @override
  bool operator ==(Object other) =>
      other is AppNotice &&
      other.maintenance == maintenance &&
      other.chat == chat &&
      other.matching == matching &&
      other.computer == computer &&
      other.announcement == announcement &&
      other.ads == ads;

  @override
  int get hashCode =>
      Object.hash(maintenance, chat, matching, computer, announcement, ads);
}

/// Null unless [body] is a JSON object whose `maintenance`, `chat`,
/// `matching` and `computer` are all booleans and whose `announcement` is null
/// or an object with string `en`, string `ar` and `until` an integer or null.
/// Unknown extra keys are ignored. A missing key makes the whole answer null,
/// and so does an announcement whose `en` or `ar` is empty once trimmed.
/// `ads` (section 55) is optional and read by [parseAdLimits]: absent or
/// malformed is ads off, never a null answer.
AppNotice? parseAppNoticeBody(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) {
    return null;
  }
  final Object? maintenance = decoded['maintenance'];
  final Object? chat = decoded['chat'];
  final Object? matching = decoded['matching'];
  final Object? computer = decoded['computer'];
  if (maintenance is! bool ||
      chat is! bool ||
      matching is! bool ||
      computer is! bool) {
    return null;
  }
  if (!decoded.containsKey('announcement')) {
    return null;
  }
  final Object? raw = decoded['announcement'];
  AppNoticeAnnouncement? announcement;
  if (raw != null) {
    if (raw is! Map<String, Object?>) {
      return null;
    }
    final Object? en = raw['en'];
    final Object? ar = raw['ar'];
    final Object? until = raw['until'];
    if (en is! String || ar is! String) {
      return null;
    }
    if (en.trim().isEmpty || ar.trim().isEmpty) {
      return null;
    }
    if (!raw.containsKey('until') || (until != null && until is! int)) {
      return null;
    }
    announcement = AppNoticeAnnouncement(en: en, ar: ar, until: until as int?);
  }
  return AppNotice(
    maintenance: maintenance,
    chat: chat,
    matching: matching,
    computer: computer,
    announcement: announcement,
    ads: parseAdLimits(decoded['ads']),
  );
}

/// Asks the server for its notice. Null means no notice was learned.
typedef AppNoticeFetcher = Future<AppNotice?> Function();

/// `GET /app-notice` on [origin] (the game server's HTTPS origin by default).
/// Null on any answer but a 200 with a body [parseAppNoticeBody] accepts, on a
/// timeout and on a socket error: the caller treats every one of those as "no
/// notice learned", so none of them is raised.
Future<AppNotice?> fetchAppNotice({
  Uri? origin,
  Duration timeout = kAppNoticeTimeout,
}) async {
  final HttpClient client = HttpClient();
  try {
    final Uri url = (origin ?? server_config.accountOrigin()).resolve(
      '/app-notice',
    );
    return await _get(client, url).timeout(timeout);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<AppNotice?> _get(HttpClient client, Uri url) async {
  final HttpClientRequest request = await client.getUrl(url);
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    await response.drain<void>();
    return null;
  }
  return parseAppNoticeBody(await response.transform(utf8.decoder).join());
}

/// Set by test entry points so no test reaches the production `/app-notice`.
/// Null in production.
AppNoticeFetcher? appNoticeFetcherOverride;

/// The fetcher the home screen uses unless a test hands it another. When
/// [appNoticeFetcherOverride] is set it answers instead of the network.
Future<AppNotice?> defaultAppNoticeFetcher() {
  final AppNoticeFetcher? override = appNoticeFetcherOverride;
  if (override != null) {
    return override();
  }
  return fetchAppNotice();
}

/// The notice in force for the whole app. Home writes it; the lobby and the
/// waiting window read it. It starts at [AppNotice.defaults] and an answer of
/// null never changes it.
final ValueNotifier<AppNotice> currentAppNotice = ValueNotifier<AppNotice>(
  AppNotice.defaults,
);
