// Shared rig for the X91 suites (docs/PROTOCOL.md section 44): the account
// routes of 44.4 and the game record of 44.6. Used by
// x91_account_routes_test.dart and x91_game_record_test.dart.
//
// A real WireServer on a loopback port with sign-in on: a real AccountStore
// in a temporary directory, Google's keys from an injected fetcher with the
// fixed test key pairs of c720_jwt.dart, and one FakeClock for the store, the
// verifier, the registry and the server. Loopback is a trusted proxy, so each
// HTTP request and each socket can present its own address through
// X-Forwarded-For. A POST gets a fresh address unless the case names one, so
// no case trips the shared limit of ten POSTs per 60 seconds by accident and
// the clock never has to move for it. Every `print` of the server is captured
// in [X91Rig.printed].

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'c700_harness.dart';
import 'c720_jwt.dart';

export 'c700_harness.dart' show C700Client, fd, fdesc, fdescAll, ftypes;

const String x91Salt = 'x91-test-salt-0123456789-abcdefghijklmnop';

/// Section 44.1: 43 characters of base64url, no padding.
final RegExp accountKeyShape = RegExp(r'^[A-Za-z0-9_-]{43}$');

/// Section 44.3.4: base64url of 16 bytes, 22 characters.
final RegExp friendRefShape = RegExp(r'^[A-Za-z0-9_-]{22}$');

String x91Hash(String sub) => Hmac(sha256, utf8.encode(x91Salt))
    .convert(utf8.encode('google:$sub'))
    .toString();

String sha256OfUtf8(String text) =>
    sha256.convert(utf8.encode(text)).toString();

/// Section 44.4: the viewer-specific friend id.
String x91FriendId(String viewerHash, String friendHash) =>
    Hmac(sha256, utf8.encode(x91Salt))
        .convert(utf8.encode('friend:$viewerHash:$friendHash'))
        .toString()
        .substring(0, 16);

class X91Res {
  X91Res(this.status, this.headers, List<int> bytes)
      : body = utf8.decode(bytes, allowMalformed: true);

  final int status;
  final HttpHeaders headers;
  final String body;

  Object? get json => jsonDecode(body);

  Map<String, Object?> get map => json! as Map<String, Object?>;

  String? header(String name) => headers.value(name);

  @override
  String toString() => '$status $body';
}

class X91Rig {
  X91Rig({this.signIn = true, this.ruleset = '2026-10'});

  final bool signIn;
  final String ruleset;
  final FakeClock clock = FakeClock(testNow);
  final Directory root = Directory.systemTemp.createTempSync('x91-');
  late final Directory dir = Directory('${root.path}/accounts');
  final List<String> printed = <String>[];
  final List<C700Client> clients = <C700Client>[];
  final HttpClient http = HttpClient();
  late AccountStore? store;
  late RoomRegistry registry;
  late WireServer server;
  late Uri wsUri;
  int _ipN = 0;
  int _instN = 0;

  Future<void> boot() async {
    final FakeJwks jwks = FakeJwks(jwkSetJson(<TestKey>[keyA, keyB]));
    await runZoned(
      () async {
        store =
            signIn ? AccountStore(dir: dir, salt: x91Salt, clock: clock) : null;
        registry = RoomRegistry(
          clock: clock,
          secure: Random.secure(),
          ruleset: ruleset,
        );
        server = WireServer(
          registry: registry,
          rateLimiter: RateLimiter(clock: clock),
          clock: clock,
          automaticTurnExpiry: false,
          trustedProxies: const <String>{'127.0.0.1'},
          googleVerifier: signIn
              ? GoogleTokenVerifier(
                  clientId: testClientId,
                  fetch: jwks.fetch,
                  clock: clock,
                )
              : null,
          accountStore: store,
          googleClientId: signIn ? testClientId : null,
        );
        await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          printed.add(line);
        },
      ),
    );
    wsUri = Uri(scheme: 'ws', host: '127.0.0.1', port: server.port, path: '/');
  }

  Future<void> dispose() async {
    for (final C700Client c in clients) {
      try {
        await c.close();
      } catch (_) {
        // a socket the server already closed
      }
    }
    http.close(force: true);
    await server.close();
    await Process.run('chmod', <String>['-R', 'u+rwx', root.path]);
    try {
      root.deleteSync(recursive: true);
    } catch (_) {
      // best effort
    }
  }

  String freshIp() {
    final int n = ++_ipN;
    return '10.91.${(n >> 8) & 255}.${n & 255}';
  }

  String freshInstall(String tag) => 'inst-$tag-${++_instN}-0123456789';

  int get _nowSeconds => clock.now.millisecondsSinceEpoch ~/ 1000;

  /// A Google ID token valid now, with a unique email claim.
  String token({String sub = 'sub-x91-0001', String? name = 'Player'}) =>
      mintToken(
        claims: goodClaims(
          sub: sub,
          name: name,
          email: 'mail-$sub@example.invalid',
          nowSeconds: _nowSeconds,
        ),
      );

  // -------------------------------------------------------------------
  // HTTP
  // -------------------------------------------------------------------

  Future<X91Res> request(
    String method,
    String path, {
    List<int>? body,
    String? key,
    String? authorization,
    String? ip,
    Map<String, String> headers = const <String, String>{},
  }) async {
    final HttpClientRequest req = await http.openUrl(
        method, Uri.parse('http://127.0.0.1:${server.port}$path'));
    req.headers.set('x-forwarded-for', ip ?? freshIp());
    if (authorization != null) {
      req.headers.set('authorization', authorization);
    } else if (key != null) {
      req.headers.set('authorization', 'Bearer $key');
    }
    headers.forEach(req.headers.set);
    if (body != null) {
      req.contentLength = body.length;
      req.add(body);
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = await res.fold<List<int>>(
      <int>[],
      (List<int> all, List<int> chunk) => all..addAll(chunk),
    );
    return X91Res(res.statusCode, res.headers, bytes);
  }

  Future<X91Res> getPath(String path, {String? key, String? authorization}) =>
      request('GET', path, key: key, authorization: authorization);

  Future<X91Res> postJson(
    String path,
    Object? body, {
    String? key,
    String? ip,
    String? authorization,
  }) =>
      request(
        'POST',
        path,
        body: utf8.encode(jsonEncode(body)),
        key: key,
        ip: ip,
        authorization: authorization,
        headers: const <String, String>{'content-type': 'application/json'},
      );

  /// Signs in over `/auth/google` and returns the 200 answer.
  Future<X91Res> signInHttp(String sub,
          {String? name = 'Player', String? ip}) =>
      postJson('/auth/google',
          <String, Object?>{'id_token': token(sub: sub, name: name)},
          ip: ip);

  /// Signs in over `/auth/google` and returns the account key.
  Future<String> keyFor(String sub, {String name = 'Player'}) async {
    final X91Res res = await signInHttp(sub, name: name);
    if (res.status != 200) {
      throw TestFailure('fixture: sign-in of $sub should answer 200; got $res');
    }
    return res.map['account_key']! as String;
  }

  Future<X91Res> profile(String key) => getPath('/account/profile', key: key);

  Future<X91Res> friends(String key) => getPath('/account/friends', key: key);

  Future<X91Res> addFriend(String key, Object? body, {String? ip}) =>
      postJson('/account/friends/add', body, key: key, ip: ip);

  Future<X91Res> removeFriend(String key, Object? body, {String? ip}) =>
      postJson('/account/friends/remove', body, key: key, ip: ip);

  Future<X91Res> deleteAccount(String sub) => postJson(
      '/account/delete', <String, Object?>{'id_token': token(sub: sub)});

  /// The account file of [sub] as JSON.
  Map<String, Object?> accountJson(String sub) {
    final File file = File('${dir.path}/${x91Hash(sub)}');
    if (!file.existsSync()) {
      throw TestFailure('fixture: no account file for $sub');
    }
    return jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
  }

  /// Every file under the account directory, recursively, with its text.
  Map<String, String> allFiles() => <String, String>{
        for (final FileSystemEntity e in dir.listSync(recursive: true))
          if (e is File) e.path: e.readAsStringSync(),
      };

  // -------------------------------------------------------------------
  // Sockets
  // -------------------------------------------------------------------

  Future<C700Client> open(String label, {String? ip}) async {
    final C700Client c =
        await C700Client.connect(wsUri, ip ?? freshIp(), label);
    clients.add(c);
    return c;
  }
}

/// One test with its own rig; a failure carries the scenario name.
void x91Scenario(
  String file,
  String name,
  Future<void> Function(X91Rig r) body, {
  bool signIn = true,
  String ruleset = '2026-10',
  Timeout? timeout,
}) {
  // A full friends list is 200 account files; under a loaded full-suite run
  // the default 30 seconds is too tight for it.
  test(name, timeout: timeout ?? const Timeout(Duration(minutes: 3)), () async {
    final X91Rig r = X91Rig(signIn: signIn, ruleset: ruleset);
    final String repro = 'scenario: "$name". Fake clock, fixed keys, no '
        'seed. Reproduce with: cd packages/ludo_server && dart test $file '
        '-n "$name"';
    try {
      await r.boot();
      await body(r);
    } on TestFailure catch (e) {
      throw TestFailure('${e.message}\n$repro');
    } finally {
      await r.dispose();
    }
  });
}

/// A 36.4/44.4 error answer: exactly `{ "code": code }` at [status].
void expectCode(X91Res res, int status, String code, String because) {
  expect(res.status, status,
      reason: '$because: expected $status $code; got $res');
  expect(res.json, <String, Object?>{'code': code},
      reason: '$because: the error body is {"code": "$code"} and nothing '
          'else; got ${res.body}');
}
