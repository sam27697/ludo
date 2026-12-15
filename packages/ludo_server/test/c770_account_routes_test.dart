// Proof for docs/PROTOCOL.md sections 36.4, 44.1 to 44.5 and 44.4.1 (order
// 770t): the account key in `POST /auth/google` and the four routes of 44.4,
// `GET /account/profile`, `GET /account/friends`, `POST /account/friends/add`
// and `POST /account/friends/remove`.
//
// Written from the protocol only. Every case runs a real WireServer on a real
// HttpServer on an ephemeral loopback port and speaks plain HTTP to it. Google
// keys come from an injected fetcher, time is a FakeClock moved by hand, and
// before every spaced POST the fixture advances it by seven seconds so that no
// case trips the limit of ten POSTs per 60 seconds by accident; the cases about
// that limit turn the spacing off. Nothing sleeps and nothing is random on the
// test side, so there is no seed: the scenario name carried in every failure
// message reproduces the case.
//
// Readings the protocol leaves open, taken conservatively and listed once:
// - A refused request's own count against the 60 second window is not
//   asserted, only that the 11th POST of ten is refused.
// - The body of a 405 is not asserted, only the status and the `allow` header.
// - A malformed `ref` (not a well-formed 22 character base64url string) is not
//   asserted: 44.4.1.4 fixes only "every well-formed ref".
// - When the friend list is full, adding a friend already in it is asserted to
//   answer 200 (44.4.1.6 states it without an exception).
// - What `/account/profile` answers for a key whose sign-in write failed is
//   not asserted.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/c720_jwt.dart';

const String _salt = 'c770-salt-0123456789-abcdefghijklmnop';
const String _jsonType = 'application/json; charset=utf-8';
const String _alphabet = '0123456789ABCDEFGHJKMNPQRSTUVWXYZ';
final RegExp _keyShape = RegExp(r'^[A-Za-z0-9_-]{43}$');
final RegExp _codeShape = RegExp(r'^[0-9A-HJKMNP-Z]{8}$');

class _Res {
  _Res(this.status, this.headers, this.bodyBytes)
      : body = utf8.decode(bodyBytes, allowMalformed: true);

  final int status;
  final HttpHeaders headers;
  final List<int> bodyBytes;
  final String body;

  Object? get json {
    try {
      return jsonDecode(body);
    } on FormatException {
      return null;
    }
  }

  String? header(String name) => headers.value(name);

  String get shown => 'status $status, body "$body"';
}

/// One signed-in account of a case.
class _Acct {
  _Acct(this.sub, this.name, this.key, this.hash);

  final String sub;
  final String name;
  final String key;
  final String hash;

  Map<String, String> get auth => <String, String>{
        'authorization': 'Bearer $key',
      };
}

class _Fixture {
  _Fixture._(
    this.scenario,
    this.clock,
    this.server,
    this.store,
    this.dir,
    this.jwks,
    this.printed,
  );

  final String scenario;
  final FakeClock clock;
  final WireServer server;
  final AccountStore? store;
  final Directory dir;
  final FakeJwks jwks;
  final List<String> printed;
  final HttpClient client = HttpClient();

  /// Everything the server must never log, with a label for the message.
  final Map<String, String> secrets = <String, String>{};

  static Future<_Fixture> start(String scenario, {bool signIn = true}) async {
    final FakeClock clock = FakeClock(testNow);
    final Directory root = Directory.systemTemp.createTempSync(
      'c770-accounts-',
    );
    final Directory dir = Directory('${root.path}/accounts')..createSync();
    final FakeJwks jwks = FakeJwks(jwkSetJson(<TestKey>[keyA, keyB]));
    final List<String> printed = <String>[];
    final AccountStore? store =
        signIn ? AccountStore(dir: dir, salt: _salt, clock: clock) : null;
    final GoogleTokenVerifier? verifier = signIn
        ? GoogleTokenVerifier(
            clientId: testClientId,
            fetch: jwks.fetch,
            clock: clock,
          )
        : null;
    late WireServer server;
    await runZoned(
      () async {
        server = WireServer(
          registry: RoomRegistry(clock: clock, secure: Random.secure()),
          rateLimiter: RateLimiter(clock: clock),
          clock: clock,
          trustedProxies: const <String>{},
          googleVerifier: verifier,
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
    return _Fixture._(scenario, clock, server, store, dir, jwks, printed);
  }

  Future<void> close() async {
    client.close(force: true);
    await server.close();
    final Directory parent = dir.parent;
    await Process.run('chmod', <String>['-R', 'u+rwx', parent.path]);
    parent.deleteSync(recursive: true);
  }

  int get _nowSeconds => clock.now.millisecondsSinceEpoch ~/ 1000;

  String hashOf(String sub) => Hmac(
        sha256,
        utf8.encode(_salt),
      ).convert(utf8.encode('google:$sub')).toString();

  String token(String sub, String name) => mintToken(
        claims: goodClaims(
          sub: sub,
          name: name,
          email: 'person-$sub@example.invalid',
          nowSeconds: _nowSeconds,
        ),
      );

  Uri uri(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Future<_Res> request(
    String method,
    String path, {
    List<int>? body,
    Map<String, String> headers = const <String, String>{},
    bool space = true,
  }) async {
    if (space && method == 'POST') {
      clock.advance(const Duration(seconds: 7));
    }
    final HttpClientRequest req = await client.openUrl(method, uri(path));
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
    return _Res(res.statusCode, res.headers, bytes);
  }

  Future<_Res> get(String path, {Map<String, String> headers = const {}}) =>
      request('GET', path, headers: headers);

  Future<_Res> postRaw(
    String path,
    List<int> bytes, {
    bool space = true,
    Map<String, String> headers = const <String, String>{},
  }) =>
      request(
        'POST',
        path,
        body: bytes,
        space: space,
        headers: <String, String>{
          'content-type': 'application/json',
          ...headers
        },
      );

  Future<_Res> post(
    String path,
    Object? body, {
    bool space = true,
    Map<String, String> headers = const <String, String>{},
  }) =>
      postRaw(
        path,
        utf8.encode(jsonEncode(body)),
        space: space,
        headers: headers,
      );

  Future<_Res> signInRaw(String token, {bool space = true}) =>
      post('/auth/google', <String, Object?>{'id_token': token}, space: space);

  /// Signs [sub] in and returns the account, failing with the scenario when
  /// the answer carries no usable key.
  Future<_Acct> signUp(String sub, {String? name}) async {
    final String shownName = name ?? 'Zq $sub Wx';
    final _Res res = await signInRaw(token(sub, shownName));
    expect(
      res.status,
      200,
      reason: '[$scenario] sign-in of $sub: ${res.shown}',
    );
    final Object? doc = res.json;
    final Object? key = doc is Map ? doc['account_key'] : null;
    if (key is! String || !_keyShape.hasMatch(key)) {
      fail(
        '[$scenario] sign-in of $sub must answer an account_key of 43 '
        'base64url characters (44.1); got ${res.shown}',
      );
    }
    final _Acct acct = _Acct(sub, shownName, key, hashOf(sub));
    track(acct);
    return acct;
  }

  void track(_Acct a) {
    secrets['key of ${a.sub}'] = a.key;
    secrets['key hash of ${a.sub}'] =
        sha256.convert(utf8.encode(a.key)).toString();
    secrets['account hash of ${a.sub}'] = a.hash;
    secrets['name of ${a.sub}'] = a.name;
  }

  Future<String> codeOf(_Acct a) async {
    final _Res res = await get('/account/profile', headers: a.auth);
    expect(
      res.status,
      200,
      reason: '[$scenario] profile of ${a.sub}: ${res.shown}',
    );
    final String code =
        (res.json! as Map<String, Object?>)['friend_code']! as String;
    secrets['friend code of ${a.sub}'] = code;
    return code;
  }

  Future<_Res> add(_Acct viewer, String code, {bool space = true}) => post(
        '/account/friends/add',
        <String, Object?>{'code': code},
        headers: viewer.auth,
        space: space,
      );

  Future<List<Map<String, Object?>>> friendsOf(_Acct a) async {
    final _Res res = await get('/account/friends', headers: a.auth);
    expect(
      res.status,
      200,
      reason: '[$scenario] friends of ${a.sub}: ${res.shown}',
    );
    final Object? doc = res.json;
    expect(
      doc,
      isA<Map<String, Object?>>(),
      reason: '[$scenario] friends answer is an object: ${res.shown}',
    );
    final Map<String, Object?> map = doc! as Map<String, Object?>;
    expect(
      map.keys.toSet(),
      <String>{'friends'},
      reason: '[$scenario] exact key set of the friends answer: '
          '${res.shown}',
    );
    return (map['friends']! as List<Object?>).cast<Map<String, Object?>>();
  }

  /// 44.4.1.5: the first 16 hex characters of HMAC-SHA256(salt, message).
  String friendId(String viewerHash, String friendHash) =>
      Hmac(sha256, utf8.encode(_salt))
          .convert(utf8.encode('friend:$viewerHash:$friendHash'))
          .toString()
          .substring(0, 16);

  int record(String hash, {required bool won, int humans = 1, int atMs = 1}) =>
      store!.recordGame(
        hash,
        atMs: atMs,
        seats: 4,
        won: won,
        humanOpponents: humans,
        verifyUrl: 'https://example.test/v/$atMs',
        opponents: const <({String name, bool friend})>[],
      );
}

/// A well-formed key that no account holds.
const String _unknownKey = 'AbCdEfGhIjKlMnOpQrStUvWxYz0123456789_-AbCde';

void _expectCode(_Res res, int status, String code, String scenario) {
  expect(
    res.status,
    status,
    reason: '[$scenario] expected $status {"code":"$code"}; got '
        '${res.shown}',
  );
  expect(
    res.header('content-type'),
    _jsonType,
    reason: '[$scenario] content type of the error',
  );
  expect(
    res.json,
    <String, Object?>{'code': code},
    reason: '[$scenario] expected exactly {"code":"$code"}; got '
        '${res.shown}',
  );
}

List<File> _allFiles(Directory dir) =>
    dir.listSync(recursive: true).whereType<File>().toList();

void main() {
  _Fixture? current;

  Future<_Fixture> start(String scenario, {bool signIn = true}) async {
    final _Fixture f = await _Fixture.start(scenario, signIn: signIn);
    current = f;
    return f;
  }

  tearDown(() async {
    final _Fixture? f = current;
    current = null;
    if (f == null) {
      return;
    }
    String? leak;
    for (final String line in f.printed) {
      for (final MapEntry<String, String> s in f.secrets.entries) {
        if (s.value.isNotEmpty && line.contains(s.value)) {
          leak = '[${f.scenario}] a log line carries the ${s.key} '
              '("${s.value}"): $line';
        }
      }
    }
    await f.close();
    if (leak != null) {
      fail(leak);
    }
  });

  group('sign-in answer and keys (44.1, 44.4.1.7)', () {
    test('the answer is exactly {name, account_key}', () async {
      final _Fixture f = await start('sign-in answer shape');
      final _Res res = await f.signInRaw(f.token('s1', 'Zq Name Wx'));
      expect(res.status, 200, reason: '${res.shown}');
      expect(res.header('content-type'), _jsonType);
      final Object? doc = res.json;
      expect(doc, isA<Map<String, Object?>>(), reason: res.shown);
      final Map<String, Object?> map = doc! as Map<String, Object?>;
      expect(
          map.keys.toSet(),
          <String>{
            'name',
            'account_key',
          },
          reason: '44.4.1.7: exactly name and account_key; got ${res.shown}');
      expect(map['name'], 'Zq Name Wx');
      expect(
        map['account_key'],
        matches(_keyShape),
        reason: '44.1: 43 base64url characters; got ${res.shown}',
      );
    });

    test('the key works on /account/profile', () async {
      final _Fixture f = await start('key opens profile');
      final _Acct a = await f.signUp('s1');
      final _Res res = await f.get('/account/profile', headers: a.auth);
      expect(
        res.status,
        200,
        reason: 'profile with the issued key: '
            '${res.shown}',
      );
      expect((res.json! as Map<String, Object?>)['name'], a.name);
    });

    test('a second sign-in gives a different key and both work', () async {
      final _Fixture f = await start('two sign-ins two keys');
      final _Acct first = await f.signUp('s1');
      final _Acct second = await f.signUp('s1');
      expect(
        second.key,
        isNot(first.key),
        reason: '44.1: a new key on every successful call',
      );
      for (final _Acct a in <_Acct>[first, second]) {
        final _Res res = await f.get('/account/profile', headers: a.auth);
        expect(
          res.status,
          200,
          reason: 'both keys of one account must work: ${res.shown}',
        );
      }
    });

    test('the sixth sign-in kills the first key and keeps 2 to 6', () async {
      final _Fixture f = await start('sixth sign-in');
      final List<_Acct> keys = <_Acct>[
        for (int i = 0; i < 6; i++) await f.signUp('s1'),
      ];
      expect(
        keys.map((_Acct a) => a.key).toSet(),
        hasLength(6),
        reason: 'six distinct keys',
      );
      _expectCode(
        await f.get('/account/profile', headers: keys[0].auth),
        401,
        'NO_ACCOUNT',
        'sixth sign-in: the first key is dead',
      );
      for (int i = 1; i < 6; i++) {
        final _Res res = await f.get('/account/profile', headers: keys[i].auth);
        expect(
          res.status,
          200,
          reason: '[sixth sign-in] key ${i + 1} of 6 must still work: '
              '${res.shown}',
        );
      }
    });

    test(
        'keys/ holds exactly 5 files named by key hash, holding the account '
        'hash, and no key is written anywhere', () async {
      final _Fixture f = await start('key files');
      final List<_Acct> keys = <_Acct>[
        for (int i = 0; i < 6; i++) await f.signUp('s1'),
      ];
      final Directory keysDir = Directory('${f.dir.path}/keys');
      expect(keysDir.existsSync(), isTrue, reason: 'keys/ must exist');
      final List<File> files = keysDir.listSync().whereType<File>().toList();
      final Set<String> names = files
          .map((File x) => x.uri.pathSegments.lastWhere((s) => s.isNotEmpty))
          .toSet();
      final Set<String> live = <String>{
        for (final _Acct a in keys.skip(1))
          sha256.convert(utf8.encode(a.key)).toString(),
      };
      expect(
        files,
        hasLength(5),
        reason: '44.1: at most 5 key files; found $names',
      );
      expect(
        names,
        live,
        reason: '44.1: the files are the sha256 hex of keys 2 to 6 only',
      );
      for (final File x in files) {
        expect(
          x.readAsStringSync(),
          keys.first.hash,
          reason: '44.1: the whole content is the account hash; file '
              '${x.path}',
        );
      }
      for (final File x in _allFiles(f.dir)) {
        final String text = latin1.decode(x.readAsBytesSync());
        for (final _Acct a in keys) {
          expect(
            text.contains(a.key),
            isFalse,
            reason: '44.1: the key itself is never stored; found in '
                '${x.path}',
          );
        }
      }
    });
  });

  group('bearer (44.4.1.2)', () {
    // Each variant is (label, header value built from the live key or null).
    final List<(String, String? Function(String key))> variants =
        <(String, String? Function(String))>[
      ('no header', (String k) => null),
      ('wrong scheme Basic', (String k) => 'Basic $k'),
      ('wrong scheme Token', (String k) => 'Token $k'),
      ('no scheme', (String k) => k),
      ('scheme alone', (String k) => 'Bearer'),
      ('zero spaces', (String k) => 'Bearer$k'),
      ('a tab instead of a space', (String k) => 'Bearer\t$k'),
      ('42 characters', (String k) => 'Bearer ${k.substring(0, 42)}'),
      ('44 characters', (String k) => 'Bearer ${k}A'),
      ('plus is not base64url', (String k) => 'Bearer +${k.substring(1)}'),
      ('slash is not base64url', (String k) => 'Bearer /${k.substring(1)}'),
      ('bang character', (String k) => 'Bearer !${k.substring(1)}'),
      ('unknown key', (String k) => 'Bearer $_unknownKey'),
    ];

    for (final (String label, String? Function(String) build) in variants) {
      test('401 NO_ACCOUNT: $label, on a GET and a POST route', () async {
        final _Fixture f = await start('bearer $label');
        final _Acct a = await f.signUp('s1');
        final String? value = build(a.key);
        final Map<String, String> headers = <String, String>{
          if (value != null) 'authorization': value,
        };
        _expectCode(
          await f.get('/account/profile', headers: headers),
          401,
          'NO_ACCOUNT',
          'bearer "$label" on GET /account/profile',
        );
        _expectCode(
          await f.get('/account/friends', headers: headers),
          401,
          'NO_ACCOUNT',
          'bearer "$label" on GET /account/friends',
        );
        _expectCode(
          await f.post(
              '/account/friends/add',
              <String, Object?>{
                'code': 'AAAAAAAA',
              },
              headers: headers),
          401,
          'NO_ACCOUNT',
          'bearer "$label" on POST /account/friends/add',
        );
        _expectCode(
          await f.post(
              '/account/friends/remove',
              <String, Object?>{
                'id': '0123456789abcdef',
              },
              headers: headers),
          401,
          'NO_ACCOUNT',
          'bearer "$label" on POST /account/friends/remove',
        );
        final _Res ok = await f.get('/account/profile', headers: a.auth);
        expect(
          ok.status,
          200,
          reason: '[bearer $label] control: the real key still works: '
              '${ok.shown}',
        );
      });
    }

    for (final String scheme in <String>['bearer', 'BEARER', 'bEaReR']) {
      test('the scheme "$scheme" is accepted without regard to case', () async {
        final _Fixture f = await start('bearer scheme $scheme');
        final _Acct a = await f.signUp('s1');
        final _Res res = await f.get(
          '/account/profile',
          headers: <String, String>{'authorization': '$scheme ${a.key}'},
        );
        expect(
          res.status,
          200,
          reason: '44.4.1.2: scheme matched without regard to case; '
              'sent "$scheme <key>": ${res.shown}',
        );
      });
    }

    for (final (String label, String sep) in <(String, String)>[
      ('two spaces', '  '),
      ('three spaces', '   '),
    ]) {
      test(
        '$label between scheme and key are accepted on all four routes',
        () async {
          final _Fixture f = await start('bearer sep $label');
          final _Acct a = await f.signUp('s1');
          final Map<String, String> headers = <String, String>{
            'authorization': 'Bearer$sep${a.key}',
          };
          final String why = '44.4.1.2: one or more spaces between scheme and '
              'key; sent "Bearer" + $label + key';
          final _Res profile = await f.get(
            '/account/profile',
            headers: headers,
          );
          expect(
            profile.status,
            200,
            reason: '$why, GET /account/profile: ${profile.shown}',
          );
          final _Res friends = await f.get(
            '/account/friends',
            headers: headers,
          );
          expect(
            friends.status,
            200,
            reason: '$why, GET /account/friends: ${friends.shown}',
          );
          final Map<String, _Res> posts = <String, _Res>{
            '/account/friends/add': await f.post(
              '/account/friends/add',
              <String, Object?>{'code': 'AAAAAAAA'},
              headers: headers,
            ),
            '/account/friends/remove': await f.post(
              '/account/friends/remove',
              <String, Object?>{'id': '0123456789abcdef'},
              headers: headers,
            ),
          };
          posts.forEach((String path, _Res res) {
            expect(
              res.status,
              isNot(401),
              reason: '$why, POST $path must not be 401: ${res.shown}',
            );
            final Object? j = res.json;
            if (j is Map<String, Object?>) {
              expect(
                j['code'],
                isNot('NO_ACCOUNT'),
                reason: '$why, POST $path body code must not be '
                    'NO_ACCOUNT: ${res.shown}',
              );
            }
          });
        },
      );
    }

    test(
      'a key after /account/delete of its account is 401 on both kinds',
      () async {
        final _Fixture f = await start('key after delete');
        final _Acct a = await f.signUp('s1');
        final _Res del = await f.post('/account/delete', <String, Object?>{
          'id_token': f.token('s1', 'x'),
        });
        expect(del.status, 200, reason: 'delete: ${del.shown}');
        _expectCode(
          await f.get('/account/profile', headers: a.auth),
          401,
          'NO_ACCOUNT',
          'deleted account, GET',
        );
        _expectCode(
          await f.get('/account/friends', headers: a.auth),
          401,
          'NO_ACCOUNT',
          'deleted account, GET friends',
        );
        _expectCode(
          await f.post(
              '/account/friends/add',
              <String, Object?>{
                'code': 'AAAAAAAA',
              },
              headers: a.auth),
          401,
          'NO_ACCOUNT',
          'deleted account, POST add',
        );
        _expectCode(
          await f.post(
              '/account/friends/remove',
              <String, Object?>{
                'id': '0123456789abcdef',
              },
              headers: a.auth),
          401,
          'NO_ACCOUNT',
          'deleted account, POST remove',
        );
      },
    );
  });

  group('order of checks (44.4.1.1)', () {
    test('405 with the allow header for the wrong method', () async {
      final _Fixture f = await start('405');
      final _Acct a = await f.signUp('s1');
      const List<(String, String)> getRoutes = <(String, String)>[
        ('/account/profile', 'POST'),
        ('/account/friends', 'POST'),
      ];
      for (final (String path, String _) in getRoutes) {
        for (final String method in <String>['POST', 'PUT', 'DELETE']) {
          final _Res res = await f.request(
            method,
            path,
            headers: a.auth,
            body: method == 'DELETE' ? null : <int>[],
          );
          expect(
            res.status,
            405,
            reason: '[405] $method $path must be 405; got ${res.shown}',
          );
          expect(
            res.header('allow')?.trim().toUpperCase(),
            'GET',
            reason: '[405] $method $path: allow must be GET',
          );
        }
      }
      for (final String path in <String>[
        '/account/friends/add',
        '/account/friends/remove',
      ]) {
        for (final String method in <String>['GET', 'PUT', 'DELETE']) {
          final _Res res = await f.request(method, path, headers: a.auth);
          expect(
            res.status,
            405,
            reason: '[405] $method $path must be 405; got ${res.shown}',
          );
          expect(
            res.header('allow')?.trim().toUpperCase(),
            'POST',
            reason: '[405] $method $path: allow must be POST',
          );
        }
      }
    });

    test('405 comes before the bearer check', () async {
      final _Fixture f = await start('405 before 401');
      for (final String path in <String>[
        '/account/friends/add',
        '/account/friends/remove',
      ]) {
        final _Res res = await f.get(path);
        expect(
          res.status,
          405,
          reason: '[405 before 401] GET $path with no bearer: '
              '${res.shown}',
        );
      }
    });

    test('sign-in off is 503 SIGN_IN_OFF on all four routes', () async {
      final _Fixture f = await start('sign-in off', signIn: false);
      for (final Map<String, String> headers in <Map<String, String>>[
        <String, String>{},
        <String, String>{'authorization': 'Bearer $_unknownKey'},
      ]) {
        final String h = headers.isEmpty ? 'no bearer' : 'a bearer';
        _expectCode(
          await f.get('/account/profile', headers: headers),
          503,
          'SIGN_IN_OFF',
          'sign-in off, GET profile, $h',
        );
        _expectCode(
          await f.get('/account/friends', headers: headers),
          503,
          'SIGN_IN_OFF',
          'sign-in off, GET friends, $h',
        );
        _expectCode(
          await f.post(
              '/account/friends/add',
              <String, Object?>{
                'code': 'AAAAAAAA',
              },
              headers: headers),
          503,
          'SIGN_IN_OFF',
          'sign-in off, POST add, $h',
        );
        _expectCode(
          await f.post(
              '/account/friends/remove',
              <String, Object?>{
                'id': '0123456789abcdef',
              },
              headers: headers),
          503,
          'SIGN_IN_OFF',
          'sign-in off, POST remove, $h',
        );
      }
    });

    test('429 comes before SIGN_IN_OFF', () async {
      final _Fixture f = await start('429 before sign-in off', signIn: false);
      for (int i = 1; i <= 10; i++) {
        final _Res res = await f.post(
            '/account/friends/add',
            <String, Object?>{
              'code': 'AAAAAAAA',
            },
            space: false);
        expect(
          res.status,
          503,
          reason: '[429 before sign-in off] request $i of 10: ${res.shown}',
        );
      }
      _expectCode(
        await f.post(
            '/account/friends/add',
            <String, Object?>{
              'code': 'AAAAAAAA',
            },
            space: false),
        429,
        'RATE_LIMITED',
        '11th POST with sign-in off',
      );
    });

    test('the 11th POST in 60 s across the four POST routes is 429', () async {
      final _Fixture f = await start('shared 429 counter');
      final _Acct a = await f.signUp('s1');
      final String code = await f.codeOf(a);
      f.clock.advance(const Duration(seconds: 61));
      for (int i = 0; i < 2; i++) {
        final _Res r = await f.signInRaw('a.b.c', space: false);
        expect(r.status, 401, reason: '[shared 429] sign-in $i: ${r.shown}');
      }
      for (int i = 0; i < 3; i++) {
        final _Res r = await f.add(a, code, space: false);
        _expectCode(r, 400, 'BAD_FRIEND', 'shared 429, add of self $i');
      }
      for (int i = 0; i < 3; i++) {
        final _Res r = await f.post(
          '/account/friends/remove',
          <String, Object?>{'id': 'f' * 16},
          headers: a.auth,
          space: false,
        );
        expect(r.status, 200, reason: '[shared 429] remove $i: ${r.shown}');
      }
      for (int i = 0; i < 2; i++) {
        final _Res r = await f.post(
            '/account/delete',
            <String, Object?>{
              'id_token': 'a.b.c',
            },
            space: false);
        expect(r.status, 401, reason: '[shared 429] delete $i: ${r.shown}');
      }
      // The method check comes first, so a wrong-method request is 405 even
      // with the window full.
      final _Res wrong = await f.request(
        'POST',
        '/account/profile',
        headers: a.auth,
        body: <int>[],
        space: false,
      );
      expect(
        wrong.status,
        405,
        reason: '[shared 429] POST on a GET route with the window full '
            'is 405, not 429: ${wrong.shown}',
      );
      _expectCode(
        await f.signInRaw('a.b.c', space: false),
        429,
        'RATE_LIMITED',
        '11th POST, /auth/google',
      );
      _expectCode(
        await f.add(a, code, space: false),
        429,
        'RATE_LIMITED',
        '11th POST, /account/friends/add with a bearer',
      );
      _expectCode(
        await f.post(
            '/account/friends/add',
            <String, Object?>{
              'code': 'AAAAAAAA',
            },
            space: false),
        429,
        'RATE_LIMITED',
        '11th POST, /account/friends/add with no bearer (429 before 401)',
      );
      _expectCode(
        await f.post(
          '/account/friends/remove',
          <String, Object?>{'id': 'f' * 16},
          headers: a.auth,
          space: false,
        ),
        429,
        'RATE_LIMITED',
        '11th POST, /account/friends/remove',
      );
      _expectCode(
        await f.post(
            '/account/delete',
            <String, Object?>{
              'id_token': 'a.b.c',
            },
            space: false),
        429,
        'RATE_LIMITED',
        '11th POST, /account/delete',
      );
    });

    test('GETs are not counted: 12 GETs then a POST is not 429', () async {
      final _Fixture f = await start('GET not counted');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String bCode = await f.codeOf(b);
      f.clock.advance(const Duration(seconds: 61));
      for (int i = 0; i < 12; i++) {
        final _Res r = await f.get(
          i.isEven ? '/account/profile' : '/account/friends',
          headers: a.auth,
        );
        expect(r.status, 200, reason: '[GET not counted] GET $i: ${r.shown}');
      }
      final _Res r = await f.add(a, bCode, space: false);
      expect(
        r.status,
        200,
        reason: '[GET not counted] the first POST after 12 GETs must not '
            'be 429: ${r.shown}',
      );
    });

    test('413 TOO_LARGE over 8192 bytes, before parsing', () async {
      final _Fixture f = await start('413');
      final _Acct a = await f.signUp('s1');
      final List<int> big = List<int>.filled(8193, 0x78);
      _expectCode(
        await f.postRaw('/account/friends/add', big, headers: a.auth),
        413,
        'TOO_LARGE',
        '8193 garbage bytes to add (413 before 400)',
      );
      _expectCode(
        await f.postRaw('/account/friends/remove', big, headers: a.auth),
        413,
        'TOO_LARGE',
        '8193 garbage bytes to remove',
      );
    });

    test('exactly 8192 bytes is read and judged as a body', () async {
      final _Fixture f = await start('8192 boundary');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String bCode = await f.codeOf(b);
      final String core = jsonEncode(<String, Object?>{'code': bCode});
      final List<int> body = utf8.encode(core.padRight(8192));
      expect(body, hasLength(8192));
      final _Res res = await f.postRaw(
        '/account/friends/add',
        body,
        headers: a.auth,
      );
      expect(
        res.status,
        200,
        reason: '[8192 boundary] a body of exactly 8192 bytes is within '
            'the cap: ${res.shown}',
      );
    });

    test(
      '413 comes after the bearer check: oversize with no bearer is 401',
      () async {
        final _Fixture f = await start('401 before 413');
        _expectCode(
          await f.postRaw('/account/friends/add', List<int>.filled(8193, 0x78)),
          401,
          'NO_ACCOUNT',
          'oversize body with no bearer',
        );
      },
    );

    test(
      '401 comes before 400: a garbage body with no bearer is 401',
      () async {
        final _Fixture f = await start('401 before 400');
        for (final String path in <String>[
          '/account/friends/add',
          '/account/friends/remove',
        ]) {
          _expectCode(
            await f.postRaw(path, utf8.encode('{not json')),
            401,
            'NO_ACCOUNT',
            'garbage body, no bearer, $path',
          );
        }
      },
    );
  });

  group('profile (44.4, 44.5)', () {
    test('a fresh account', () async {
      final _Fixture f = await start('fresh profile');
      final _Acct a = await f.signUp('s1');
      final _Res res = await f.get('/account/profile', headers: a.auth);
      expect(res.status, 200, reason: res.shown);
      expect(res.header('content-type'), _jsonType);
      final Map<String, Object?> doc = res.json! as Map<String, Object?>;
      expect(
          doc.keys.toSet(),
          <String>{
            'name',
            'friend_code',
            'level',
            'points',
            'next_level_points',
            'wins',
            'losses',
            'games',
            'history',
          },
          reason: '44.4: exact key set; got ${res.shown}');
      expect(doc['name'], a.name);
      expect(
        doc['friend_code'],
        matches(_codeShape),
        reason: '44.3.1: 8 characters of the room-code alphabet',
      );
      for (final String ch in (doc['friend_code']! as String).split('')) {
        expect(_alphabet.contains(ch), isTrue, reason: 'character $ch');
      }
      expect(doc['level'], 1);
      expect(doc['points'], 0);
      expect(doc['next_level_points'], 50);
      expect(doc['wins'], 0);
      expect(doc['losses'], 0);
      expect(doc['games'], 0);
      expect(doc['history'], <Object?>[]);
    });

    test('the friend code is stable across sign-ins', () async {
      final _Fixture f = await start('stable friend code');
      final _Acct a = await f.signUp('s1');
      final String first = await f.codeOf(a);
      final _Acct again = await f.signUp('s1');
      expect(
        await f.codeOf(again),
        first,
        reason: '44.3.1: assigned once, never changed',
      );
    });

    test(
      'counters, level, next_level_points and history after games',
      () async {
        final _Fixture f = await start('profile with games');
        final _Acct a = await f.signUp('s1');
        final AccountStore store = f.store!;
        final List<Map<String, Object?>> expected = <Map<String, Object?>>[];

        void game(
          int atMs, {
          required bool won,
          required int humans,
          required int points,
          List<({String name, bool friend})> opponents = const <({
            String name,
            bool friend
          })>[],
        }) {
          final int got = store.recordGame(
            a.hash,
            atMs: atMs,
            seats: 4,
            won: won,
            humanOpponents: humans,
            verifyUrl: 'https://example.test/v/$atMs',
            opponents: opponents,
          );
          expect(
            got,
            points,
            reason: '[profile with games] precondition: place_points of the '
                'game at $atMs (44.5)',
          );
          expected.insert(0, <String, Object?>{
            'at_ms': atMs,
            'seats': 4,
            'won': won,
            'place_points': points,
            'verify_url': 'https://example.test/v/$atMs',
            'opponents': <Object?>[
              for (final o in opponents)
                <String, Object?>{'name': o.name, 'friend': o.friend},
            ],
          });
        }

        // 0 points, level 1: 10 * 3 + 0 = 30.
        game(
          1000,
          won: true,
          humans: 3,
          points: 30,
          opponents: [
            (name: 'Ben', friend: true),
            (name: 'Computer 1', friend: false),
            (name: 'Cy', friend: false),
          ],
        );
        // 30 points, level 1: 10 * 2 = 20, total 50, level 2.
        game(2000, won: true, humans: 2, points: 20);
        game(3000, won: false, humans: 2, points: 0);
        // Level 2: 10 * 1 + 2 = 12, total 62.
        game(4000, won: true, humans: 1, points: 12);
        // Only computers: counted, 0 points.
        game(5000, won: true, humans: 0, points: 0);

        _Map p = await _profile(f, a);
        expect(p['points'], 62, reason: '[profile with games] points');
        expect(p['level'], levelFor(62));
        expect(p['level'], 2, reason: '44.5: 50-199 is level 2');
        expect(p['next_level_points'], 200, reason: '50 * 2 * 2');
        expect(p['wins'], 4);
        expect(p['losses'], 1);
        expect(p['games'], 5);
        expect(
          p['history'],
          expected,
          reason: '[profile with games] history newest first, exactly as '
              'stored',
        );
        expect(
          p['history'],
          store.read(a.hash)!['history'],
          reason: 'the answer equals the stored history',
        );

        // Five wins at level 2 are worth 32 each: 62 + 160 = 222, level 3.
        for (int i = 0; i < 5; i++) {
          game(6000 + i, won: true, humans: 3, points: 32);
        }
        p = await _profile(f, a);
        expect(p['points'], 222);
        expect(p['level'], levelFor(222));
        expect(p['level'], 3, reason: '44.5: 200-449 is level 3');
        expect(p['next_level_points'], 450, reason: '50 * 3 * 3');
        expect(p['history'], expected);
      },
    );

    test('history holds at most 100 entries, newest first', () async {
      final _Fixture f = await start('history cap');
      final _Acct a = await f.signUp('s1');
      for (int i = 1; i <= 105; i++) {
        f.record(a.hash, won: false, atMs: i);
      }
      final _Map p = await _profile(f, a);
      final List<Object?> history = p['history']! as List<Object?>;
      expect(history, hasLength(100), reason: '44.2: at most 100');
      expect((history.first! as Map<String, Object?>)['at_ms'], 105);
      expect((history.last! as Map<String, Object?>)['at_ms'], 6);
      expect(p['games'], 105, reason: 'counters are not capped');
      expect(p['losses'], 105);
    });
  });

  group('friends (44.3, 44.4, 44.4.1)', () {
    test('add by code, lower case accepted; the answer shape', () async {
      final _Fixture f = await start('add by code');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String code = await f.codeOf(b);
      final _Res res = await f.add(a, code.toLowerCase());
      expect(res.status, 200, reason: res.shown);
      expect(res.header('content-type'), _jsonType);
      final Map<String, Object?> doc = res.json! as Map<String, Object?>;
      expect(doc.keys.toSet(), <String>{'friend'}, reason: res.shown);
      final Map<String, Object?> friend =
          doc['friend']! as Map<String, Object?>;
      expect(
          friend.keys.toSet(),
          <String>{
            'id',
            'name',
            'level',
          },
          reason: res.shown);
      expect(friend['name'], b.name);
      expect(friend['level'], 1);
      expect(
        friend['id'],
        f.friendId(a.hash, b.hash),
        reason: '44.4.1.5: HMAC-SHA256(salt, "friend:" + viewer + ":" + '
            'friend), first 16 hex characters',
      );
      expect(friend['id'], matches(RegExp(r'^[0-9a-f]{16}$')));
    });

    test('the list is in the order added, with ids and levels', () async {
      final _Fixture f = await start('friend list order');
      final _Acct a = await f.signUp('s1');
      final List<_Acct> others = <_Acct>[
        await f.signUp('s2'),
        await f.signUp('s3'),
        await f.signUp('s4'),
      ];
      f.record(others[1].hash, won: true, humans: 3);
      f.record(others[1].hash, won: true, humans: 3);
      for (final _Acct o in <_Acct>[others[2], others[0], others[1]]) {
        final _Res r = await f.add(a, await f.codeOf(o));
        expect(r.status, 200, reason: '[friend list order] ${r.shown}');
      }
      final List<Map<String, Object?>> list = await f.friendsOf(a);
      final List<_Acct> order = <_Acct>[others[2], others[0], others[1]];
      expect(list, hasLength(3));
      for (int i = 0; i < 3; i++) {
        expect(list[i].keys.toSet(), <String>{'id', 'name', 'level'});
        expect(
          list[i]['name'],
          order[i].name,
          reason: '[friend list order] position $i must be the $i-th '
              'added',
        );
        expect(list[i]['id'], f.friendId(a.hash, order[i].hash));
      }
      expect(
        list[2]['level'],
        levelFor(60),
        reason: 'the friend with 60 points is level 2',
      );
      expect(list[2]['level'], 2);
      expect(list[0]['level'], 1);
    });

    test('the same friend has a different id for two viewers', () async {
      final _Fixture f = await start('ids per viewer');
      final _Acct a = await f.signUp('s1');
      final _Acct c = await f.signUp('s2');
      final _Acct b = await f.signUp('s3');
      final String code = await f.codeOf(b);
      await f.add(a, code);
      await f.add(c, code);
      final String idA = (await f.friendsOf(a)).single['id']! as String;
      final String idC = (await f.friendsOf(c)).single['id']! as String;
      expect(
        idA,
        isNot(idC),
        reason: '44.4: stable per viewer, useless to anyone else',
      );
      expect(idA, f.friendId(a.hash, b.hash));
      expect(idC, f.friendId(c.hash, b.hash));
      expect(
        await f.friendsOf(a),
        await f.friendsOf(a),
        reason: 'stable across reads',
      );
    });

    test('adding is one way', () async {
      final _Fixture f = await start('one way');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      await f.add(a, await f.codeOf(b));
      expect(await f.friendsOf(a), hasLength(1));
      expect(
        await f.friendsOf(b),
        isEmpty,
        reason: '44.3.2: B is not told and A is not added to B',
      );
    });

    test('adding oneself is 400 BAD_FRIEND', () async {
      final _Fixture f = await start('add self');
      final _Acct a = await f.signUp('s1');
      _expectCode(
        await f.add(a, await f.codeOf(a)),
        400,
        'BAD_FRIEND',
        'own code',
      );
      _expectCode(
        await f.add(a, (await f.codeOf(a)).toLowerCase()),
        400,
        'BAD_FRIEND',
        'own code, lower case',
      );
      expect(await f.friendsOf(a), isEmpty);
    });

    test(
      'adding twice is 200 with the same friend and one list entry',
      () async {
        final _Fixture f = await start('add twice');
        final _Acct a = await f.signUp('s1');
        final _Acct b = await f.signUp('s2');
        final String code = await f.codeOf(b);
        final _Res first = await f.add(a, code);
        final _Res second = await f.add(a, code);
        expect(first.status, 200, reason: first.shown);
        expect(
          second.status,
          200,
          reason: '44.4.1.6: adding a listed friend answers 200; '
              '${second.shown}',
        );
        expect(
          second.json,
          first.json,
          reason: '44.4.1.6: the answer is that friend',
        );
        expect(await f.friendsOf(a), hasLength(1));
      },
    );

    test('the 201st friend is 409 FRIENDS_FULL', () async {
      final _Fixture f = await start('201st friend');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String bCode = await f.codeOf(b);
      final AccountStore store = f.store!;
      String? firstSeed;
      for (int i = 0; i < 200; i++) {
        store.upsert('seed-$i', 'Seed $i');
        final String h = f.hashOf('seed-$i');
        firstSeed ??= store.read(h)!['friend_code'] as String;
        final FriendAdd r = store.addFriend(a.hash, h);
        expect(r, FriendAdd.added, reason: 'seeding friend $i');
      }
      _expectCode(
        await f.add(a, bCode),
        409,
        'FRIENDS_FULL',
        '201st friend by code',
      );
      expect(
        await f.friendsOf(a),
        hasLength(200),
        reason: 'the list stays at 200',
      );
      final _Res again = await f.add(a, firstSeed!);
      expect(
        again.status,
        200,
        reason: '[201st friend] a friend already listed is 200 even when '
            'the list is full (44.4.1.6): ${again.shown}',
      );
    });

    test('an unknown code is 404 NO_SUCH_FRIEND', () async {
      final _Fixture f = await start('unknown code');
      final _Acct a = await f.signUp('s1');
      _expectCode(
        await f.add(a, '23456789'),
        404,
        'NO_SUCH_FRIEND',
        'well-formed code naming no account',
      );
      _expectCode(
        await f.add(a, 'zzzzzzzz'),
        404,
        'NO_SUCH_FRIEND',
        'lower-case well-formed code naming no account',
      );
    });

    for (final (String label, String code) in <(String, String)>[
      ('7 characters', 'ABCDEFG'),
      ('9 characters', 'ABCDEFGHJ'),
      ('empty', ''),
      ('letter I outside the alphabet', 'ABCDEFGI'),
      ('letter O outside the alphabet', 'ABCDEFGO'),
      ('letter L outside the alphabet', 'abcdefgl'),
      ('punctuation', 'ABCDEF-H'),
      ('space', 'ABCDEF H'),
    ]) {
      test('a code of $label is 400 BAD_FRIEND', () async {
        final _Fixture f = await start('bad code $label');
        final _Acct a = await f.signUp('s1');
        _expectCode(
          await f.add(a, code),
          400,
          'BAD_FRIEND',
          'code "$code" ($label)',
        );
      });
    }

    test('both code and ref, and neither, are 400 BAD_FRIEND', () async {
      final _Fixture f = await start('code and ref');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String code = await f.codeOf(b);
      _expectCode(
        await f.post(
            '/account/friends/add',
            <String, Object?>{
              'code': code,
              'ref': 'AAAAAAAAAAAAAAAAAAAAAA',
            },
            headers: a.auth),
        400,
        'BAD_FRIEND',
        'both code and ref',
      );
      _expectCode(
        await f.post(
          '/account/friends/add',
          <String, Object?>{},
          headers: a.auth,
        ),
        400,
        'BAD_FRIEND',
        'neither code nor ref',
      );
      expect(await f.friendsOf(a), isEmpty);
    });

    test('a well-formed ref is 404 NO_SUCH_FRIEND in leg A', () async {
      final _Fixture f = await start('ref');
      final _Acct a = await f.signUp('s1');
      for (final String ref in <String>[
        'AAAAAAAAAAAAAAAAAAAAAA',
        'Zm9vYmFyYmF6cXV4MTIzNA',
        '_-_-_-_-_-_-_-_-_-_-_-',
      ]) {
        _expectCode(
          await f.post(
              '/account/friends/add',
              <String, Object?>{
                'ref': ref,
              },
              headers: a.auth),
          404,
          'NO_SUCH_FRIEND',
          'well-formed ref $ref',
        );
      }
    });

    for (final (String label, Object? body) in <(String, Object?)>[
      ('an unknown extra key', <String, Object?>{'code': 'AAAAAAAA', 'x': 1}),
      ('an unknown key alone', <String, Object?>{'friend': 'AAAAAAAA'}),
      ('a code as a number', <String, Object?>{'code': 12345678}),
      ('a code as null', <String, Object?>{'code': null}),
      (
        'a code as a list',
        <String, Object?>{
          'code': <Object?>['AAAAAAAA'],
        },
      ),
      ('a ref as a number', <String, Object?>{'ref': 7}),
      ('a JSON array', <Object?>['AAAAAAAA']),
      ('a JSON string', 'AAAAAAAA'),
      ('a JSON number', 42),
      ('JSON null', null),
    ]) {
      test('add with $label is 400 BAD_REQUEST', () async {
        final _Fixture f = await start('add body $label');
        final _Acct a = await f.signUp('s1');
        _expectCode(
          await f.post('/account/friends/add', body, headers: a.auth),
          400,
          'BAD_REQUEST',
          'add body $label',
        );
      });
    }

    test('add with a body that is not JSON is 400 BAD_REQUEST', () async {
      final _Fixture f = await start('add not json');
      final _Acct a = await f.signUp('s1');
      for (final String raw in <String>['', '{', 'code=AAAAAAAA', '\u0000']) {
        _expectCode(
          await f.postRaw(
            '/account/friends/add',
            utf8.encode(raw),
            headers: a.auth,
          ),
          400,
          'BAD_REQUEST',
          'raw body "$raw"',
        );
      }
    });
  });

  group('remove (44.4, 44.4.1.5)', () {
    test('remove by id, then again, then an id of another view', () async {
      final _Fixture f = await start('remove');
      final _Acct a = await f.signUp('s1');
      final _Acct c = await f.signUp('s2');
      final _Acct b = await f.signUp('s3');
      final _Acct d = await f.signUp('s4');
      final String bCode = await f.codeOf(b);
      final String dCode = await f.codeOf(d);
      await f.add(a, bCode);
      await f.add(a, dCode);
      await f.add(c, bCode);
      final String idA = f.friendId(a.hash, b.hash);
      final String idC = f.friendId(c.hash, b.hash);

      final _Res foreign = await f.post(
        '/account/friends/remove',
        <String, Object?>{'id': idC},
        headers: a.auth,
      );
      expect(foreign.status, 200, reason: foreign.shown);
      expect(
        foreign.json,
        <String, Object?>{'removed': false},
        reason: "44.4.1.5: another viewer's id for the same friend matches "
            'no friend of this viewer; got ${foreign.shown}',
      );
      expect(await f.friendsOf(a), hasLength(2));

      final _Res unknown = await f.post(
        '/account/friends/remove',
        <String, Object?>{'id': 'not-an-id'},
        headers: a.auth,
      );
      expect(unknown.status, 200, reason: unknown.shown);
      expect(
          unknown.json,
          <String, Object?>{
            'removed': false,
          },
          reason: '44.4.1.5: an id that matches nothing');

      final _Res gone = await f.post(
        '/account/friends/remove',
        <String, Object?>{'id': idA},
        headers: a.auth,
      );
      expect(gone.status, 200, reason: gone.shown);
      expect(gone.header('content-type'), _jsonType);
      expect(gone.json, <String, Object?>{'removed': true});
      final List<Map<String, Object?>> list = await f.friendsOf(a);
      expect(
          list.map((Map<String, Object?> e) => e['name']),
          <Object?>[
            d.name,
          ],
          reason: 'B is gone from the list of A, D stays');

      final _Res twice = await f.post(
        '/account/friends/remove',
        <String, Object?>{'id': idA},
        headers: a.auth,
      );
      expect(
          twice.json,
          <String, Object?>{
            'removed': false,
          },
          reason: 'removing again answers removed:false; got ${twice.shown}');
      expect(
        await f.friendsOf(c),
        hasLength(1),
        reason: "removing from A's list leaves C's list alone",
      );
      expect(
        f.store!.read(b.hash),
        isNotNull,
        reason: "removal never touches the friend's account",
      );
    });

    for (final (String label, Object? body) in <(String, Object?)>[
      ('a missing id', <String, Object?>{}),
      ('an id as a number', <String, Object?>{'id': 5}),
      ('an id as null', <String, Object?>{'id': null}),
      (
        'an id as a list',
        <String, Object?>{
          'id': <Object?>['x'],
        },
      ),
      ('an unknown extra key', <String, Object?>{'id': 'a' * 16, 'x': 1}),
      ('a code instead of an id', <String, Object?>{'code': 'AAAAAAAA'}),
      ('a JSON array', <Object?>[]),
      ('a JSON string', 'x'),
      ('JSON null', null),
    ]) {
      test('remove with $label is 400 BAD_REQUEST', () async {
        final _Fixture f = await start('remove body $label');
        final _Acct a = await f.signUp('s1');
        _expectCode(
          await f.post('/account/friends/remove', body, headers: a.auth),
          400,
          'BAD_REQUEST',
          'remove body $label',
        );
      });
    }

    test('remove with a body that is not JSON is 400 BAD_REQUEST', () async {
      final _Fixture f = await start('remove not json');
      final _Acct a = await f.signUp('s1');
      _expectCode(
        await f.postRaw(
          '/account/friends/remove',
          utf8.encode('{id:1'),
          headers: a.auth,
        ),
        400,
        'BAD_REQUEST',
        'broken JSON',
      );
    });
  });

  group('delete (44.1, 44.3.3, 44.4.1.6)', () {
    test(
        'after B deletes the account, A no longer lists B and the code is '
        '404', () async {
      final _Fixture f = await start('delete friend');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final _Acct c = await f.signUp('s3');
      final String bCode = await f.codeOf(b);
      final String cCode = await f.codeOf(c);
      await f.add(a, bCode);
      await f.add(a, cCode);
      expect(await f.friendsOf(a), hasLength(2));
      final _Res del = await f.post('/account/delete', <String, Object?>{
        'id_token': f.token('s2', b.name),
      });
      expect(
          del.json,
          <String, Object?>{
            'deleted': true,
          },
          reason: 'delete: ${del.shown}');
      final List<Map<String, Object?>> list = await f.friendsOf(a);
      expect(
          list.map((Map<String, Object?> e) => e['name']),
          <Object?>[
            c.name,
          ],
          reason: '44.3.3: the deleted friend is gone from every list');
      expect(
          (f.store!.read(a.hash)!['friends']! as List<Object?>),
          <Object?>[
            c.hash,
          ],
          reason: 'and from the stored list of A');
      _expectCode(
        await f.add(a, bCode),
        404,
        'NO_SUCH_FRIEND',
        'the code of a deleted account',
      );
      _expectCode(
        await f.get('/account/profile', headers: b.auth),
        401,
        'NO_ACCOUNT',
        'the key of a deleted account',
      );
    });
  });

  group('store failure (44.4.1.7)', () {
    test('an unwritable keys/ gives 500 STORE_FAILED and no key', () async {
      final _Fixture f = await start('keys dir unwritable');
      final _Acct a = await f.signUp('s1');
      final Directory keys = Directory('${f.dir.path}/keys');
      expect(
        keys.existsSync(),
        isTrue,
        reason: 'precondition: keys/ exists after a sign-in',
      );
      Process.runSync('chmod', <String>['500', keys.path]);
      try {
        bool writable = true;
        try {
          File('${keys.path}/probe').writeAsStringSync('x');
        } on FileSystemException {
          writable = false;
        }
        if (writable) {
          File('${keys.path}/probe').deleteSync();
        }
        expect(
          writable,
          isFalse,
          reason: 'precondition: chmod 500 must make keys/ unwritable for '
              'this user (running as root defeats it; run as another '
              'user, this case cannot be skipped)',
        );
        final _Res res = await f.signInRaw(f.token('s1', a.name));
        _expectCode(
          res,
          500,
          'STORE_FAILED',
          'sign-in with keys/ unwritable (no account_key may be answered)',
        );
        expect(
          res.body.contains('account_key'),
          isFalse,
          reason: '44.4.1.7: no key is answered when its file could not '
              'be written; got ${res.shown}',
        );
      } finally {
        Process.runSync('chmod', <String>['700', keys.path]);
      }
    });
  });

  group('logs (44.4, 44.4.1.8)', () {
    test('a busy session logs no key, hash, code or name', () async {
      final _Fixture f = await start('log content');
      final _Acct a = await f.signUp('s1');
      final _Acct b = await f.signUp('s2');
      final String bCode = await f.codeOf(b);
      await f.codeOf(a);
      await f.add(a, bCode);
      await f.friendsOf(a);
      await f.get('/account/profile', headers: a.auth);
      await f.post(
          '/account/friends/remove',
          <String, Object?>{
            'id': f.friendId(a.hash, b.hash),
          },
          headers: a.auth);
      await f.add(a, 'ZZZZZZZZ');
      await f.add(a, 'bad');
      await f.get(
        '/account/profile',
        headers: <String, String>{'authorization': 'Bearer ${b.key}x'},
      );
      await f.get(
        '/account/profile',
        headers: <String, String>{'authorization': 'Bearer $_unknownKey'},
      );
      await f.postRaw(
        '/account/friends/add',
        utf8.encode('{broken'),
        headers: a.auth,
      );
      f.secrets['unknown key'] = _unknownKey;
      // The teardown of this fixture scans every line printed so far against
      // every key, key hash, account hash, friend code and name recorded.
      expect(f.secrets, isNotEmpty);
    });
  });
}

typedef _Map = Map<String, Object?>;

Future<_Map> _profile(_Fixture f, _Acct a) async {
  final _Res res = await f.get('/account/profile', headers: a.auth);
  expect(res.status, 200, reason: '[${f.scenario}] profile: ${res.shown}');
  return res.json! as _Map;
}
