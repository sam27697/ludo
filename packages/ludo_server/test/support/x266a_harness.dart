// Test support for the section 47 admin panel suite (order 778, X266 phase A).
//
// One `AdminRig` is a real WireServer on a real HttpServer on an ephemeral
// loopback port, a FakeClock moved by hand, a real temporary admin directory
// and a captured print zone. Everything speaks real HTTP (redirects off) or the
// real game socket. Nothing sleeps: the only clock is the fake one.
//
// Determinism: the server's `random:` is `Random(rigSeed)`, the key pair and
// the clock are fixed, and every failure message built by `AdminRig.why`
// carries the scenario, the seed and the command that reruns the one case.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:ludo_server/ludo_server.dart';
import 'package:ludo_server/src/admin.dart';
import 'package:test/test.dart';

import 'c720_jwt.dart';

/// The seed of the server's `Random` in every rig.
const int rigSeed = 266;

/// The account salt of every rig.
const String rigSalt = 'x266a-salt-0123456789-abcdefghijklmnop';

/// The sub of the admin every case signs in as unless it says otherwise.
const String adminSub = 'x266a-admin-sub-0001';

/// A sub that is a real Google account to the server but not on the list.
const String strangerSub = 'x266a-stranger-sub-0002';

/// The build number the voice cases send.
const int voiceBuild = 999999;

/// The write token pattern of the pages (frozen interface).
final RegExp writeTokenPattern = RegExp(r'name="t" value="([A-Za-z0-9_-]+)"');

/// `HMAC-SHA256(salt, "google:" + sub)` in hex, the account hash of 44.
String accountHashOf(String sub) => Hmac(
      sha256,
      utf8.encode(rigSalt),
    ).convert(utf8.encode('google:$sub')).toString();

/// One answer, kept whole.
class Res {
  Res(this.status, this.headers, this.bodyBytes)
      : body = utf8.decode(bodyBytes, allowMalformed: true);

  final int status;
  final HttpHeaders headers;
  final List<int> bodyBytes;
  final String body;

  String? header(String name) => headers.value(name);

  String get contentType => headers.value('content-type') ?? '';

  List<String> get setCookies => headers['set-cookie'] ?? const <String>[];

  /// Every `Set-Cookie` header that names `ludo_admin`.
  List<String> get adminCookies =>
      setCookies.where((String c) => c.startsWith('ludo_admin=')).toList();

  /// The `Location` path, whether the server wrote it absolute or relative.
  String? get locationPath {
    final String? raw = headers.value('location');
    return raw == null ? null : Uri.parse(raw).path;
  }

  String get shown {
    final String text =
        body.length > 300 ? '${body.substring(0, 300)}...' : body;
    return 'status $status, content-type "$contentType", body "$text"';
  }
}

/// A signed-in admin session as the client holds it.
class AdminSession {
  AdminSession(this.id, this.signedInAt);

  final String id;
  final DateTime signedInAt;

  String get cookie => 'ludo_admin=$id';
}

/// One game socket, speaking the envelope of section 1.
class AdminWire {
  AdminWire._(this._ws) {
    _ws.listen(
      (Object? raw) {
        final Map<String, Object?> f =
            jsonDecode(raw! as String) as Map<String, Object?>;
        if (_waiters.isNotEmpty) {
          _waiters.removeAt(0).complete(f);
        } else {
          _buf.add(f);
        }
      },
      onDone: () {
        for (final Completer<Map<String, Object?>> w in _waiters) {
          w.completeError(StateError('socket closed before a frame arrived'));
        }
        _waiters.clear();
      },
      onError: (Object e) {},
    );
  }

  final WebSocket _ws;
  final List<Map<String, Object?>> _buf = <Map<String, Object?>>[];
  final List<Completer<Map<String, Object?>>> _waiters =
      <Completer<Map<String, Object?>>>[];
  int _n = 0;

  static Future<AdminWire> connect(Uri uri, String ip, {int? build}) async {
    final WebSocket ws = await WebSocket.connect(
      uri.toString(),
      headers: <String, String>{
        'X-Forwarded-For': ip,
        if (build != null) clientBuildHeader: '$build',
      },
    );
    return AdminWire._(ws);
  }

  String send(String type, Map<String, Object?> data) {
    final String id = 'x266a-msg-${++_n}-0123';
    _ws.add(jsonEncode(<String, Object?>{
      'v': 1,
      't': type,
      'id': id,
      'd': data,
    }));
    return id;
  }

  Future<Map<String, Object?>> next() {
    if (_buf.isNotEmpty) {
      return Future<Map<String, Object?>>.value(_buf.removeAt(0));
    }
    final Completer<Map<String, Object?>> c = Completer<Map<String, Object?>>();
    _waiters.add(c);
    return c.future.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _waiters.remove(c);
        throw TestFailure('expected another frame within 5 s and none came');
      },
    );
  }

  /// The first frame of [type], skipping every other.
  Future<Map<String, Object?>> untilType(String type, {int max = 60}) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < max; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == type) {
        return f;
      }
      seen.add('${f['t']}');
    }
    throw TestFailure('expected a "$type" frame within $max; saw $seen');
  }

  /// The first frame whose `re` is [id], skipping pushes.
  Future<Map<String, Object?>> answerTo(String id, {int max = 60}) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < max; i++) {
      final Map<String, Object?> f = await next();
      if (f['re'] == id) {
        return f;
      }
      seen.add('${f['t']}');
    }
    throw TestFailure('expected a frame with re=$id within $max; saw $seen');
  }

  /// Ping barrier: every frame queued before the pong.
  Future<List<Map<String, Object?>>> sync() async {
    send('ping', <String, Object?>{});
    final List<Map<String, Object?>> frames = <Map<String, Object?>>[];
    for (int i = 0; i < 120; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == 'pong') {
        return frames;
      }
      frames.add(f);
    }
    throw TestFailure('no pong within 120 frames');
  }

  Future<void> close() async {
    if (_ws.readyState == WebSocket.open) {
      await _ws.close();
    }
  }
}

/// A room with two human seats, both on voice-capable builds with installs.
class AdminRoom {
  AdminRoom(this.host, this.guest, this.code);

  final AdminWire host;
  final AdminWire guest;
  final String code;
}

/// What is on disk in the admin directory.
class DirState {
  DirState(this.settingsText, this.auditText);

  /// `null` when `settings.json` does not exist.
  final String? settingsText;

  /// Empty when `audit.jsonl` does not exist.
  final String auditText;

  List<String> get auditLines => const LineSplitter()
      .convert(auditText)
      .where((String l) => l.trim().isNotEmpty)
      .toList();

  Map<String, Object?> auditLine(int index) =>
      jsonDecode(auditLines[index]) as Map<String, Object?>;

  @override
  bool operator ==(Object other) =>
      other is DirState &&
      other.settingsText == settingsText &&
      other.auditText == auditText;

  @override
  int get hashCode => Object.hash(settingsText, auditText);

  @override
  String toString() =>
      'settings.json=${settingsText == null ? '(absent)' : jsonEncode(settingsText)} '
      'audit.jsonl=${jsonEncode(auditText)}';
}

/// One server, one clock, one admin directory.
class AdminRig {
  AdminRig._({
    required this.scenario,
    required this.clock,
    required this.server,
    required this.registry,
    required this.adminDir,
    required this.accountDir,
    required this.ownsAdminDir,
    required this.printed,
    required this.jwks,
  });

  final String scenario;
  final FakeClock clock;
  final WireServer server;
  final RoomRegistry registry;
  final Directory adminDir;
  final Directory accountDir;
  final bool ownsAdminDir;
  final List<String> printed;
  final FakeJwks jwks;
  final HttpClient client = HttpClient();
  final List<AdminWire> wires = <AdminWire>[];
  int _ipN = 0;
  int _nameN = 0;

  /// Starts a server.
  ///
  /// [admin] false leaves out the `admin:` argument; [signIn] false leaves out
  /// the verifier and the store. [adminDir] reuses a directory (a restart);
  /// [settingsJson] writes `settings.json` before the start. [turnSecret]
  /// builds the voice relay minter the way `bin/server.dart` does.
  static Future<AdminRig> start(
    String scenario, {
    bool admin = true,
    bool signIn = true,
    Set<String>? adminSubs,
    int minClientBuild = 0,
    bool voiceEnabled = false,
    String? turnSecret,
    Directory? adminDir,
    String? settingsJson,
    FakeClock? clock,
    bool photos = false,
  }) async {
    final FakeClock fake = clock ?? FakeClock(testNow);
    final Directory root = Directory.systemTemp.createTempSync('x266a-');
    final Directory accounts = Directory('${root.path}/accounts')..createSync();
    final bool owns = adminDir == null;
    final Directory dir = adminDir ?? Directory('${root.path}/admin')
      ..createSync();
    if (settingsJson != null) {
      File('${dir.path}/settings.json').writeAsStringSync(settingsJson);
    }
    final FakeJwks jwks = FakeJwks(jwkSetJson(<TestKey>[keyA, keyB]));
    final List<String> printed = <String>[];
    final AccountStore? store = signIn
        ? AccountStore(
            dir: accounts,
            salt: rigSalt,
            clock: fake,
            // X308: section 51.1, photos beside the accounts.
            photoDir: photos ? Directory('${root.path}/photos') : null,
          )
        : null;
    final GoogleTokenVerifier? verifier = signIn
        ? GoogleTokenVerifier(
            clientId: testClientId,
            fetch: jwks.fetch,
            clock: fake,
          )
        : null;
    final ({VoiceIceMinter? minter, String? problem}) ice = configureVoiceIce(
      voiceEnabled: voiceEnabled,
      secret: turnSecret,
      random: Random(rigSeed),
    );
    final RoomRegistry registry = RoomRegistry(
      clock: fake,
      secure: Random.secure(),
      voiceEnabled: voiceEnabled,
      voiceIce: ice.minter,
    );
    final Set<String> subs = adminSubs ?? <String>{adminSub};
    late WireServer server;
    await runZoned(
      () async {
        server = WireServer(
          registry: registry,
          rateLimiter: RateLimiter(clock: fake),
          clock: fake,
          random: Random(rigSeed),
          automaticTurnExpiry: false,
          trustedProxies: const <String>{'127.0.0.1'},
          minClientBuild: minClientBuild,
          googleVerifier: verifier,
          accountStore: store,
          googleClientId: signIn ? testClientId : null,
          admin: admin
              ? AdminConfig(
                  subHashes: subs.map(accountHashOf).toSet(),
                  dir: dir,
                )
              : null,
        );
        await server.start(address: InternetAddress.loopbackIPv4, port: 0);
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
          printed.add(line);
        },
      ),
    );
    return AdminRig._(
      scenario: scenario,
      clock: fake,
      server: server,
      registry: registry,
      adminDir: dir,
      accountDir: accounts,
      ownsAdminDir: owns,
      printed: printed,
      jwks: jwks,
    );
  }

  /// A failure message that names what was expected, what happened, the
  /// scenario, the seed and the command that reruns the case.
  String why(String what) =>
      '[$scenario] seed=$rigSeed (server Random($rigSeed), fixed key pair, '
      'FakeClock from ${testNow.toIso8601String()}): $what. Reproduce: cd '
      'packages/ludo_server && flock /tmp/ludo-suite.lock dart test '
      'test/x266a_admin_test.dart -n "$scenario"';

  Uri httpUri(String path) => Uri.parse('http://127.0.0.1:${server.port}$path');

  Uri get wsUri =>
      Uri(scheme: 'ws', host: '127.0.0.1', port: server.port, path: '/');

  Future<void> close() async {
    client.close(force: true);
    for (final AdminWire w in wires) {
      await w.close();
    }
    await server.close();
    if (ownsAdminDir) {
      final Directory parent = adminDir.parent;
      await Process.run('chmod', <String>['-R', 'u+rwx', parent.path]);
      parent.deleteSync(recursive: true);
    } else {
      accountDir.parent.deleteSync(recursive: true);
    }
  }

  /// Plain HTTP, redirects off. A POST first moves the fake clock seven
  /// seconds unless [space] is false, so no case trips a per-minute limit on
  /// POSTs by accident.
  Future<Res> request(
    String method,
    String path, {
    String? body,
    Map<String, String> headers = const <String, String>{},
    AdminSession? session,
    String? rawCookie,
    bool space = true,
  }) async {
    if (space && method == 'POST') {
      clock.advance(const Duration(seconds: 7));
    }
    final HttpClientRequest req = await client.openUrl(
      method,
      httpUri(path),
    );
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    final String? cookie = rawCookie ?? session?.cookie;
    if (cookie != null) {
      req.headers.set('cookie', cookie);
    }
    if (body != null) {
      final List<int> bytes = utf8.encode(body);
      req.contentLength = bytes.length;
      req.add(bytes);
    }
    final HttpClientResponse res = await req.close();
    final List<int> bytes = await res.fold<List<int>>(
      <int>[],
      (List<int> all, List<int> chunk) => all..addAll(chunk),
    );
    return Res(res.statusCode, res.headers, bytes);
  }

  Future<Res> get(String path, {AdminSession? session, String? rawCookie}) =>
      request('GET', path, session: session, rawCookie: rawCookie);

  /// A form POST.
  Future<Res> post(
    String path,
    Map<String, String> fields, {
    AdminSession? session,
    String? rawCookie,
    bool space = true,
  }) =>
      request(
        'POST',
        path,
        body: formBody(fields),
        headers: const <String, String>{
          'content-type': 'application/x-www-form-urlencoded',
        },
        session: session,
        rawCookie: rawCookie,
        space: space,
      );

  static String formBody(Map<String, String> fields) => fields.entries
      .map((MapEntry<String, String> e) =>
          '${Uri.encodeQueryComponent(e.key)}=${Uri.encodeQueryComponent(e.value)}')
      .join('&');

  /// A token Google would issue for [sub] right now.
  String tokenFor(String sub, {String name = 'Admin Person'}) => mintToken(
        claims: goodClaims(
          sub: sub,
          name: name,
          email: 'person-$sub@example.invalid',
          nowSeconds: clock.now.millisecondsSinceEpoch ~/ 1000,
        ),
      );

  /// POST `/admin/login` the way Google's redirect mode does.
  Future<Res> loginPost(
    String credential, {
    String fieldCsrf = 'csrf-x266a',
    String? cookieCsrf = 'csrf-x266a',
  }) {
    clock.advance(const Duration(seconds: 7));
    return post(
      '/admin/login',
      <String, String>{'credential': credential, 'g_csrf_token': fieldCsrf},
      rawCookie: cookieCsrf == null ? null : 'g_csrf_token=$cookieCsrf',
      space: false,
    );
  }

  /// Signs [sub] in and returns the session, failing with the scenario when
  /// the answer carries no session cookie.
  Future<AdminSession> login({String sub = adminSub}) async {
    final Res res = await loginPost(tokenFor(sub));
    expect(
      res.status,
      200,
      reason: why('sign-in of the listed admin must answer 200; got '
          '${res.shown}'),
    );
    final String? id = sessionIdOf(res);
    if (id == null) {
      fail(why('sign-in answered 200 without a ludo_admin cookie; '
          'set-cookie: ${res.setCookies}'));
    }
    return AdminSession(id, clock.now);
  }

  /// The id in a `Set-Cookie: ludo_admin=<id>` header, or null.
  String? sessionIdOf(Res res) {
    for (final String c in res.setCookies) {
      final Match? m = RegExp(r'^ludo_admin=([^;]*)').firstMatch(c);
      if (m != null && m.group(1)!.isNotEmpty) {
        return m.group(1);
      }
    }
    return null;
  }

  /// The write token of [session], read from the settings page.
  Future<String> writeToken(AdminSession session) async {
    final Res page = await get('/admin/settings', session: session);
    final Match? m = writeTokenPattern.firstMatch(page.body);
    if (m == null) {
      fail(why('the settings page must carry '
          '<input type="hidden" name="t" value="...">; got ${page.shown}'));
    }
    return m.group(1)!;
  }

  /// The number after [label] on the live page, `-` as null.
  int? liveNumber(Res page, String label) {
    final Match? m = RegExp(
      '<dt>${RegExp.escape(label)}</dt>\\s*<dd>(-|[0-9]+)</dd>',
    ).firstMatch(page.body);
    if (m == null) {
      fail(why('the live page must hold <dt>$label</dt><dd>NUMBER</dd>; '
          'got ${page.shown}'));
    }
    return m.group(1) == '-' ? null : int.parse(m.group(1)!);
  }

  /// What is on disk now.
  DirState dirState() {
    final File settings = File('${adminDir.path}/settings.json');
    final File audit = File('${adminDir.path}/audit.jsonl');
    return DirState(
      settings.existsSync() ? settings.readAsStringSync() : null,
      audit.existsSync() ? audit.readAsStringSync() : '',
    );
  }

  /// The floor `GET /app-floor` reports.
  Future<int> appFloor() async {
    final Res res = await get('/app-floor');
    final Object? doc = jsonDecode(res.body);
    return (doc! as Map<String, Object?>)['min_build']! as int;
  }

  /// Opens a game socket on a fresh client address.
  Future<AdminWire> openWire({int? build = voiceBuild}) async {
    final int n = ++_ipN;
    final AdminWire w =
        await AdminWire.connect(wsUri, '10.26.6.$n', build: build);
    wires.add(w);
    return w;
  }

  /// A room with two humans seated, installs on both, everything drained.
  Future<AdminRoom> twoSeatRoom() async {
    final AdminWire host = await openWire();
    host.send('create_room', <String, Object?>{
      'name': 'Host${++_nameN}',
      'players': 2,
      'install': 'inst-host-$_nameN-0123456789',
    });
    await host.untilType('seat_assigned');
    final Map<String, Object?> room = await host.untilType('room');
    final String code = (room['d']! as Map<String, Object?>)['code']! as String;
    await host.sync();
    final AdminWire guest = await openWire();
    guest.send('join_room', <String, Object?>{
      'code': code,
      'name': 'Guest${++_nameN}',
      'install': 'inst-guest-$_nameN-0123456789',
    });
    await guest.untilType('seat_assigned');
    await guest.untilType('room');
    await guest.sync();
    await host.sync();
    return AdminRoom(host, guest, code);
  }

  /// A lobby room with one human, for the live page counters.
  Future<AdminWire> lobbyRoom() async {
    final AdminWire host = await openWire();
    host.send('create_room', <String, Object?>{
      'name': 'Lobby${++_nameN}',
      'players': 2,
    });
    await host.untilType('seat_assigned');
    await host.untilType('room');
    await host.sync();
    return host;
  }
}
