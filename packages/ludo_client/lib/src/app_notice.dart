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

/// What the server says about its switches.
class AppNotice {
  const AppNotice({
    required this.maintenance,
    required this.chat,
    required this.matching,
    required this.computer,
    this.announcement,
  });

  final bool maintenance;
  final bool chat;
  final bool matching;
  final bool computer;
  final AppNoticeAnnouncement? announcement;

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
      other.announcement == announcement;

  @override
  int get hashCode =>
      Object.hash(maintenance, chat, matching, computer, announcement);
}

/// Null unless [body] is a JSON object whose `maintenance`, `chat`,
/// `matching` and `computer` are all booleans and whose `announcement` is null
/// or an object with string `en`, string `ar` and `until` an integer or null.
/// Unknown extra keys are ignored. A missing key makes the whole answer null,
/// and so does an announcement whose `en` or `ar` is empty once trimmed.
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
