// The update floor the home screen asks for (docs/PROTOCOL.md section 40).
// The server publishes the lowest app build it still plays with at
// `GET /app-floor`. Home reads it when it first shows and again on every
// return to the foreground, and below it the player is told to update before
// creating or joining anything. Section 27's refusal at the socket stays the
// authority: a floor that could not be read blocks nothing.

import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';

import 'server_config.dart' as server_config;

/// Rule 2: how long one request for the floor may take.
const Duration kAppFloorTimeout = Duration(seconds: 5);

/// Asks the server for its floor. Null means no floor was learned.
typedef AppFloorFetcher = Future<int?> Function();

/// Reads this app's own build (section 27 rule 1). Null when it cannot be read.
typedef AppBuildReader = int? Function();

/// Rule 3: the floor in [body], or null unless it is a JSON object whose
/// `min_build` is an integer of 0 or more.
int? parseAppFloorBody(String body) => parseAppFloorInfo(body)?.floor;

/// Rules 3 and 9: one answer of `GET /app-floor`. [latest] is the newest
/// live build, never below [floor].
class AppFloorInfo {
  AppFloorInfo({required this.floor, int? latest})
    : latest = latest == null || latest < floor ? floor : latest;

  final int floor;
  final int latest;

  @override
  bool operator ==(Object other) =>
      other is AppFloorInfo && other.floor == floor && other.latest == latest;

  @override
  int get hashCode => Object.hash(floor, latest);

  @override
  String toString() => 'AppFloorInfo(floor: $floor, latest: $latest)';
}

/// Asks the server for its floor and its newest live build. Null means no
/// floor was learned.
typedef AppFloorInfoFetcher = Future<AppFloorInfo?> Function();

/// Rules 3 and 9: the floor and the latest build in [body]. Null unless it is
/// a JSON object whose `min_build` is an integer of 0 or more. A
/// `latest_build` that is absent, not such an integer, or below the floor is
/// taken to be the floor.
AppFloorInfo? parseAppFloorInfo(String body) {
  final Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map<String, Object?>) {
    return null;
  }
  final Object? floor = decoded['min_build'];
  if (floor is! int || floor < 0) {
    return null;
  }
  final Object? latest = decoded['latest_build'];
  return AppFloorInfo(
    floor: floor,
    latest: latest is int && latest >= 0 ? latest : null,
  );
}

/// Rule 9: whether the soft notice is due. Never below the floor (the forced
/// banner shows then), never for an unknown build, only when the build is
/// lower than the latest and that latest was not dismissed already.
bool isSoftUpdateDue({
  required int? build,
  required AppFloorInfo? info,
  required int? dismissedLatest,
}) {
  if (info == null || build == null) {
    return false;
  }
  if (isBelowAppFloor(build: build, floor: info.floor)) {
    return false;
  }
  if (build >= info.latest) {
    return false;
  }
  return dismissedLatest == null || dismissedLatest < info.latest;
}

/// Rule 9: where the latest build the player closed the soft notice for is
/// kept, so it shows again only for a newer one.
abstract class SoftUpdateDismissals {
  const SoftUpdateDismissals();

  /// The latest build last dismissed, or null.
  Future<int?> read();

  Future<void> write(int latest);
}

/// The device's SharedPreferences. A failure reads as nothing dismissed and
/// writes nothing; it never reaches the screen.
class PrefsSoftUpdateDismissals extends SoftUpdateDismissals {
  const PrefsSoftUpdateDismissals();

  /// SharedPreferences key. The value is a build number.
  static const String key = 'soft_update_dismissed_build';

  @override
  Future<int?> read() async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      return prefs.getInt(key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> write(int latest) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setInt(key, latest);
    } catch (_) {
      // Nothing to do: the notice shows again on the next launch.
    }
  }
}

/// Rule 4: the same test the server applies at the socket. A floor of null or
/// 0 blocks nothing; above it, an unknown build or a lower one is below.
bool isBelowAppFloor({required int? build, required int? floor}) {
  if (floor == null || floor == 0) {
    return false;
  }
  return build == null || build < floor;
}

/// `GET /app-floor` on [origin] (the game server's HTTPS origin by default).
/// Null on any answer but a 200 with a readable body, on a timeout and on a
/// socket error: the caller treats every one of those as "no floor learned",
/// so none of them is raised.
Future<int?> fetchAppFloor({
  Uri? origin,
  Duration timeout = kAppFloorTimeout,
}) async => (await fetchAppFloorInfo(origin: origin, timeout: timeout))?.floor;

/// [fetchAppFloor] with the latest build too (rule 9).
Future<AppFloorInfo?> fetchAppFloorInfo({
  Uri? origin,
  Duration timeout = kAppFloorTimeout,
}) async {
  final HttpClient client = HttpClient();
  try {
    final Uri url = (origin ?? server_config.accountOrigin()).resolve(
      '/app-floor',
    );
    return await _get(client, url).timeout(timeout);
  } catch (_) {
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<AppFloorInfo?> _get(HttpClient client, Uri url) async {
  final HttpClientRequest request = await client.getUrl(url);
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    await response.drain<void>();
    return null;
  }
  return parseAppFloorInfo(await response.transform(utf8.decoder).join());
}

/// Set by test entry points so no test reaches the production `/app-floor`.
/// Null in production.
AppFloorFetcher? appFloorFetcherOverride;

/// Set by test entry points that also announce a latest build (rule 9).
/// Wins over [appFloorFetcherOverride]. Null in production.
AppFloorInfoFetcher? appFloorInfoFetcherOverride;

/// The fetcher the home screen uses unless a test hands it another. When
/// [appFloorFetcherOverride] is set it answers instead of the network.
Future<int?> defaultAppFloorFetcher() async =>
    (await defaultAppFloorInfoFetcher())?.floor;

/// [defaultAppFloorFetcher] with the latest build. A test override that
/// knows only the floor gives a latest equal to it, so no soft notice.
Future<AppFloorInfo?> defaultAppFloorInfoFetcher() async {
  final AppFloorInfoFetcher? info = appFloorInfoFetcherOverride;
  if (info != null) {
    return info();
  }
  final AppFloorFetcher? override = appFloorFetcherOverride;
  if (override != null) {
    final int? floor = await override();
    return floor == null ? null : AppFloorInfo(floor: floor);
  }
  return fetchAppFloorInfo();
}

/// The reader the home screen uses unless a test hands it another.
int? defaultAppBuildReader() => server_config.clientBuild;
