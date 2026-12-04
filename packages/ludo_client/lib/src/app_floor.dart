// The update floor the home screen asks for (docs/PROTOCOL.md section 40).
// The server publishes the lowest app build it still plays with at
// `GET /app-floor`. Home reads it when it first shows and again on every
// return to the foreground, and below it the player is told to update before
// creating or joining anything. Section 27's refusal at the socket stays the
// authority: a floor that could not be read blocks nothing.

import 'dart:convert';
import 'dart:io';

import 'server_config.dart' as server_config;

/// Rule 2: how long one request for the floor may take.
const Duration kAppFloorTimeout = Duration(seconds: 5);

/// Asks the server for its floor. Null means no floor was learned.
typedef AppFloorFetcher = Future<int?> Function();

/// Reads this app's own build (section 27 rule 1). Null when it cannot be read.
typedef AppBuildReader = int? Function();

/// Rule 3: the floor in [body], or null unless it is a JSON object whose
/// `min_build` is an integer of 0 or more.
int? parseAppFloorBody(String body) {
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
  if (floor is int && floor >= 0) {
    return floor;
  }
  return null;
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

Future<int?> _get(HttpClient client, Uri url) async {
  final HttpClientRequest request = await client.getUrl(url);
  final HttpClientResponse response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    await response.drain<void>();
    return null;
  }
  return parseAppFloorBody(await response.transform(utf8.decoder).join());
}

/// Set by test entry points so no test reaches the production `/app-floor`.
/// Null in production.
AppFloorFetcher? appFloorFetcherOverride;

/// The fetcher the home screen uses unless a test hands it another. When
/// [appFloorFetcherOverride] is set it answers instead of the network.
Future<int?> defaultAppFloorFetcher() {
  final AppFloorFetcher? override = appFloorFetcherOverride;
  if (override != null) {
    return override();
  }
  return fetchAppFloor();
}

/// The reader the home screen uses unless a test hands it another.
int? defaultAppBuildReader() => server_config.clientBuild;
