// Order 768: `voice_ice` relay credentials, docs/PROTOCOL.md section 46.6
// (X250, DESIGN-X250-voice.md sections 3 and 5). Wire scenarios run against a
// real WireServer on real loopback sockets with a FakeClock and ping barriers
// (no sleeps), as c765_voice_consent_wire_test.dart does. The start-up line
// is checked against the real `bin/server.dart` in a subprocess.
//
// Every secret in this file is a test value made up for it; none is used on
// any host.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:crypto/crypto.dart' show Hmac, sha1;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

const String _file = 'test/c768_voice_ice_test.dart';

/// Test-only shared secret, 40 characters.
const String _secret = 'c768-test-secret-not-used-anywhere-0001';

/// Build sent by voice-capable test clients (>= kVoiceMinBuild).
const int _voiceBuild = 999999;

/// Build sent by an old client (< kVoiceMinBuild).
const int _oldBuild = 1;

const Duration _s1 = Duration(seconds: 1);

final RegExp _usernamePattern =
    RegExp(r'^([0-9]{1,12}):([A-Za-z0-9_-]{8,64})$');

String _repro(String name) =>
    'scenario: "$name". Deterministic: fake clock, seeded id source. '
    'Reproduce with: cd packages/ludo_server && flock '
    '/tmp/ludo-laptop-dart.lock dart test $_file -n "$name"';

Map<String, Object?> _d(Map<String, Object?> frame) =>
    (frame['d'] ?? <String, Object?>{}) as Map<String, Object?>;

/// The TURN REST credential computed here, apart from the server's minter.
String _expectedCredential(String secret, String username) => base64.encode(
    Hmac(sha1, utf8.encode(secret)).convert(utf8.encode(username)).bytes);

// ---------------------------------------------------------------------
// Client and rig
// ---------------------------------------------------------------------

class _C {
  _C._(this._ws) {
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

  static Future<_C> connect(Uri uri, String ip, {int? build}) async {
    final WebSocket ws = await WebSocket.connect(
      uri.toString(),
      headers: <String, String>{
        'X-Forwarded-For': ip,
        if (build != null) clientBuildHeader: '$build',
      },
    );
    return _C._(ws);
  }

  String send(String type, Map<String, Object?> data) {
    final String id = 'c768-msg-${++_n}';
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
    return c.future.timeout(const Duration(seconds: 4), onTimeout: () {
      _waiters.remove(c);
      throw TestFailure('expected another frame within 4 s; none arrived');
    });
  }

  Future<Map<String, Object?>> untilType(String type) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < 60; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == type) {
        return f;
      }
      seen.add('${f['t']}');
    }
    throw TestFailure('expected a "$type" frame; saw $seen');
  }

  Future<Map<String, Object?>> answerTo(String id) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < 60; i++) {
      final Map<String, Object?> f = await next();
      if (f['re'] == id) {
        return f;
      }
      seen.add('${f['t']}');
    }
    throw TestFailure('expected a frame with re=$id; saw $seen');
  }

  Future<void> sync() async {
    send('ping', <String, Object?>{});
    for (int i = 0; i < 120; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == 'pong') {
        return;
      }
    }
    throw TestFailure('no pong within 120 frames');
  }

  Future<void> close() async {
    if (_ws.readyState == WebSocket.open) {
      await _ws.close();
    }
  }
}

class _Seat {
  _Seat(this.c, this.seat, this.token, this.code, this.linkId, this.install);

  final _C c;
  final int seat;
  final String token;
  final String code;
  final String linkId;
  final String? install;
}

class _Rig {
  _Rig({
    required this.voiceEnabled,
    required this.secret,
    this.host,
  });

  final bool voiceEnabled;
  final String? secret;
  final String? host;
  final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 13, 12));
  final List<String> logs = <String>[];
  final List<_C> clients = <_C>[];
  late final WireServer server;
  late final Uri uri;
  int _ipN = 0;
  int _instN = 0;

  Future<void> boot() async {
    final ({VoiceIceMinter? minter, String? problem}) ice = configureVoiceIce(
      voiceEnabled: voiceEnabled,
      secret: secret,
      host: host,
      random: Random(768),
    );
    final RoomRegistry registry = RoomRegistry(
      clock: clock,
      secure: Random.secure(),
      voiceEnabled: voiceEnabled,
      voiceIce: ice.minter,
    );
    server = WireServer(
      registry: registry,
      rateLimiter: RateLimiter(clock: clock),
      clock: clock,
      automaticTurnExpiry: false,
      trustedProxies: const <String>{'127.0.0.1'},
    );
    await server.start(address: InternetAddress.loopbackIPv4, port: 0);
    uri = Uri(scheme: 'ws', host: '127.0.0.1', port: server.port, path: '/');
  }

  Future<_C> open({int? build = _voiceBuild}) async {
    final int n = ++_ipN;
    final _C c = await _C.connect(uri, '10.76.8.$n', build: build);
    clients.add(c);
    return c;
  }

  String freshInstall(String tag) => 'inst-$tag-${++_instN}-0123456789';

  Future<_Seat> create({
    int players = 2,
    int? build = _voiceBuild,
    bool omitInstall = false,
  }) async {
    final _C c = await open(build: build);
    final String? inst = omitInstall ? null : freshInstall('host');
    c.send('create_room', <String, Object?>{
      'name': 'Host$_ipN',
      'players': players,
      if (inst != null) 'install': inst,
    });
    final Map<String, Object?> sa = await c.next();
    expect(sa['t'], 'seat_assigned', reason: 'create_room: $sa');
    final Map<String, Object?> room = await c.untilType('room');
    await c.sync();
    return _Seat(c, _d(sa)['seat']! as int, _d(sa)['seat_token']! as String,
        _d(room)['code']! as String, _d(room)['link_id']! as String, inst);
  }

  Future<_Seat> join(_Seat host, {int? build = _voiceBuild}) async {
    final _C c = await open(build: build);
    final String inst = freshInstall('guest');
    c.send('join_room', <String, Object?>{
      'code': host.code,
      'name': 'Guest$_ipN',
      'install': inst,
    });
    final Map<String, Object?> sa = await c.next();
    expect(sa['t'], 'seat_assigned', reason: 'join_room: $sa');
    await c.untilType('room');
    await c.sync();
    await host.c.sync();
    return _Seat(c, _d(sa)['seat']! as int, _d(sa)['seat_token']! as String,
        host.code, host.linkId, inst);
  }

  Future<(_Seat, _Seat)> room2({
    int? hostBuild = _voiceBuild,
    int? guestBuild = _voiceBuild,
  }) async {
    final _Seat h = await create(build: hostBuild);
    final _Seat g = await join(h, build: guestBuild);
    return (h, g);
  }

  Future<_Seat> playComputer() async {
    final _C c = await open();
    c.send('play_computer', <String, Object?>{
      'name': 'Solo$_ipN',
      'players': 2,
      'install': freshInstall('solo'),
    });
    final Map<String, Object?> sa = await c.next();
    expect(sa['t'], 'seat_assigned', reason: 'play_computer: $sa');
    final Map<String, Object?> room = await c.untilType('room');
    await c.untilType('turn');
    await c.sync();
    return _Seat(c, _d(sa)['seat']! as int, _d(sa)['seat_token']! as String,
        _d(room)['code']! as String, _d(room)['link_id']! as String, null);
  }

  Future<void> dispose() async {
    for (final _C c in clients) {
      try {
        await c.close();
      } catch (_) {
        // Already closed.
      }
    }
    await server.close();
  }
}

void _scenario(
  String name,
  Future<void> Function(_Rig r) body, {
  bool voiceEnabled = true,
  String? secret = _secret,
  String? host,
}) {
  test(name, () async {
    final _Rig r = _Rig(voiceEnabled: voiceEnabled, secret: secret, host: host);
    try {
      await runZoned(
        () async {
          await r.boot();
          await body(r);
        },
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) {
            r.logs.add(line);
          },
        ),
      );
    } on TestFailure catch (e) {
      throw TestFailure('${e.message}\n${_repro(name)}');
    } finally {
      await r.dispose();
    }
  });
}

void _expectErr(Map<String, Object?> frame, String code,
    {required String because}) {
  expect(frame['t'], 'error', reason: '$because: expected $code, got $frame');
  expect(_d(frame)['code'], code, reason: '$because: got ${_d(frame)}');
}

Future<Map<String, Object?>> _askIce(_Seat s) async {
  final String id = s.c.send('voice_ice', <String, Object?>{});
  final Map<String, Object?> reply = await s.c.answerTo(id);
  return reply;
}

/// Asserts [reply] is a good `voice_ice` for [s] at [nowSeconds] and returns
/// its `d`.
Map<String, Object?> _expectGoodIce(
  Map<String, Object?> reply,
  _Seat s, {
  required int nowSeconds,
  String host = defaultVoiceTurnHost,
  required String because,
}) {
  expect(reply['t'], 'voice_ice', reason: '$because: got $reply');
  final Map<String, Object?> d = _d(reply);
  expect(d.keys.toSet(), <String>{'urls', 'username', 'credential', 'ttl'},
      reason: '$because: exact keys');
  expect(d['urls'], <String>[
    'turn:$host:3478?transport=udp',
    'turn:$host:3478?transport=tcp',
    'stun:$host:3478',
  ]);
  expect(d['ttl'], 600, reason: '$because: ttl in seconds');
  final String username = d['username']! as String;
  final RegExpMatch? m = _usernamePattern.firstMatch(username);
  expect(m, isNotNull, reason: '$because: username "<expiry>:<id>"');
  final int expiry = int.parse(m!.group(1)!);
  expect(expiry, greaterThan(nowSeconds),
      reason: '$because: expiry in the future');
  expect(expiry, lessThanOrEqualTo(nowSeconds + 600),
      reason: '$because: expiry within ttl');
  expect(expiry, nowSeconds + 600, reason: '$because: expiry is now + ttl');
  final String opaque = m.group(2)!;
  expect(opaque, isNot(s.token), reason: '$because: id is not the token');
  expect(s.token.contains(opaque), isFalse);
  expect(username.contains(s.token), isFalse,
      reason: '$because: the seat token never appears in the username');
  if (s.install != null) {
    expect(username.contains(s.install!), isFalse,
        reason: '$because: the install never appears in the username');
  }
  expect(d['credential'], _expectedCredential(_secret, username),
      reason: '$because: credential is base64(HMAC-SHA1(secret, username))');
  return d;
}

int _nowSeconds(_Rig r) => r.clock.now.millisecondsSinceEpoch ~/ 1000;

/// Waits for /health on a spawned `bin/server.dart`.
Future<void> _waitHealth(int port, Process p) async {
  bool exited = false;
  unawaited(p.exitCode.then((_) => exited = true));
  for (int i = 0; i < 1500; i++) {
    if (exited) {
      throw TestFailure('the server exited before /health answered');
    }
    try {
      final HttpClient c = HttpClient();
      final HttpClientRequest rq =
          await c.getUrl(Uri.parse('http://127.0.0.1:$port/health'));
      final HttpClientResponse rs = await rq.close();
      await rs.drain<void>();
      c.close(force: true);
      if (rs.statusCode == 200) {
        return;
      }
    } catch (_) {
      // Not listening yet.
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw TestFailure('the server never answered /health');
}

Future<String> _packageRoot() async {
  final Uri? libUri = await Isolate.resolvePackageUri(
    Uri.parse('package:ludo_server/ludo_server.dart'),
  );
  if (libUri == null) {
    fail('could not locate package:ludo_server');
  }
  return File.fromUri(libUri).parent.parent.path;
}

Future<int> _freePort() async {
  final ServerSocket s =
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final int p = s.port;
  await s.close();
  return p;
}

/// Runs `bin/server.dart` with [extra] until /health answers, stops it and
/// returns everything it wrote, stdout and stderr together.
Future<String> _runServerOutput(Map<String, String> extra) async {
  final int port = await _freePort();
  final Map<String, String> env = <String, String>{};
  Platform.environment.forEach((String k, String v) {
    if (!k.startsWith('LUDO_') && !k.startsWith('VOICE_')) {
      env[k] = v;
    }
  });
  env['PORT'] = '$port';
  env.addAll(extra);
  final Process p = await Process.start(
    Platform.resolvedExecutable,
    <String>['run', 'bin/server.dart'],
    environment: env,
    includeParentEnvironment: false,
    workingDirectory: await _packageRoot(),
  );
  final StringBuffer out = StringBuffer();
  final Future<void> a = p.stdout.transform(utf8.decoder).forEach(out.write);
  final Future<void> b = p.stderr.transform(utf8.decoder).forEach(out.write);
  try {
    await _waitHealth(port, p);
  } on TestFailure catch (e) {
    p.kill(ProcessSignal.sigkill);
    await a;
    await b;
    throw TestFailure('${e.message}; output so far: $out');
  }
  p.kill(ProcessSignal.sigterm);
  try {
    await p.exitCode.timeout(const Duration(seconds: 90));
  } on TimeoutException {
    p.kill(ProcessSignal.sigkill);
  }
  await a;
  await b;
  return out.toString();
}

void main() {
  // -------------------------------------------------------------------
  // Configuration (pure)
  // -------------------------------------------------------------------

  group('configureVoiceIce', () {
    test('voice off: no minter and no line, whatever the secret', () {
      for (final String? s in <String?>[null, '', 'short', _secret]) {
        final ({VoiceIceMinter? minter, String? problem}) c =
            configureVoiceIce(voiceEnabled: false, secret: s);
        expect(c.minter, isNull);
        expect(c.problem, isNull);
      }
    });

    test('voice on, secret missing: one line naming VOICE_TURN_SECRET', () {
      for (final String? s in <String?>[null, '']) {
        final ({VoiceIceMinter? minter, String? problem}) c =
            configureVoiceIce(voiceEnabled: true, secret: s);
        expect(c.minter, isNull);
        expect(c.problem, contains('VOICE_TURN_SECRET'));
        expect(c.problem!.contains('\n'), isFalse, reason: 'one line');
      }
    });

    test(
        'voice on, secret of 31 characters or with whitespace: refused, '
        'value never in the line', () {
      final List<String> bad = <String>[
        'x' * 31,
        'zq7' * 10 + 'w',
        '${'k' * 20} ${'k' * 20}',
        '${'t' * 40}\n',
      ];
      for (final String s in bad) {
        final ({VoiceIceMinter? minter, String? problem}) c =
            configureVoiceIce(voiceEnabled: true, secret: s);
        expect(c.minter, isNull, reason: 'secret of length ${s.length}');
        expect(c.problem, contains('VOICE_TURN_SECRET'));
        expect(c.problem!.contains(s.trim()), isFalse,
            reason: 'the line never carries the value');
      }
    });

    test('voice on, 32 characters: a minter on the default host', () {
      final ({VoiceIceMinter? minter, String? problem}) c =
          configureVoiceIce(voiceEnabled: true, secret: 'y' * 32);
      expect(c.problem, isNull);
      expect(c.minter, isNotNull);
      expect(c.minter!.host, defaultVoiceTurnHost);
      expect(defaultVoiceTurnHost, 'turn.ludo.provefair.app');
    });

    test('VOICE_TURN_HOST sets the host; a bad one names the variable', () {
      final ({VoiceIceMinter? minter, String? problem}) ok = configureVoiceIce(
          voiceEnabled: true, secret: _secret, host: 'relay.example.test');
      expect(ok.minter!.host, 'relay.example.test');
      for (final String h in <String>[
        'turn:relay.example.test',
        'relay.example.test:3478',
        'relay example',
        'a/b',
        '-bad.example',
      ]) {
        final ({VoiceIceMinter? minter, String? problem}) c =
            configureVoiceIce(voiceEnabled: true, secret: _secret, host: h);
        expect(c.minter, isNull, reason: 'host "$h"');
        expect(c.problem, contains('VOICE_TURN_HOST'));
      }
    });

    test('mint matches a fixed vector computed outside Dart', () {
      // Python: base64(hmac.new(secret, b"1797163800:seat-abc", sha1)).
      const String vectorSecret = 'vector-secret-for-tests-only-0123456789';
      final VoiceIceMinter m =
          configureVoiceIce(voiceEnabled: true, secret: vectorSecret).minter!;
      final Map<String, Object?> d = m.mint(
        opaqueId: 'seat-abc',
        now:
            DateTime.fromMillisecondsSinceEpoch(1797163200 * 1000, isUtc: true),
      );
      expect(d['username'], '1797163800:seat-abc');
      expect(d['credential'], 'AlMocfb3wtZhudTcEGxWZdQP6n4=');
      expect(d['ttl'], 600);
    });
  });

  // -------------------------------------------------------------------
  // Wire
  // -------------------------------------------------------------------

  _scenario('credentials verify with an independent HMAC', (_Rig r) async {
    final (_Seat a, _Seat b) = await r.room2();
    final Map<String, Object?> da = _expectGoodIce(await _askIce(a), a,
        nowSeconds: _nowSeconds(r), because: 'host seat');
    final Map<String, Object?> db = _expectGoodIce(await _askIce(b), b,
        nowSeconds: _nowSeconds(r), because: 'guest seat');
    final String idA = (da['username']! as String).split(':')[1];
    final String idB = (db['username']! as String).split(':')[1];
    expect(idA, isNot(idB), reason: 'each seat has its own opaque id');

    r.clock.advance(const Duration(seconds: 30));
    final Map<String, Object?> da2 = _expectGoodIce(await _askIce(a), a,
        nowSeconds: _nowSeconds(r), because: 'host seat, 30 s later');
    expect((da2['username']! as String).split(':')[1], idA,
        reason: 'the opaque id of a seat is stable inside the room');
    expect(da2['credential'], isNot(da['credential']),
        reason: 'a later expiry gives a new credential');
  });

  _scenario('VOICE_TURN_HOST names the relay in every url', (_Rig r) async {
    final (_Seat a, _) = await r.room2();
    _expectGoodIce(await _askIce(a), a,
        nowSeconds: _nowSeconds(r),
        host: 'relay.example.test',
        because: 'custom host');
  }, host: 'relay.example.test');

  _scenario('no credential, username or secret in any log line',
      (_Rig r) async {
    final (_Seat a, _Seat b) = await r.room2();
    final List<Map<String, Object?>> got = <Map<String, Object?>>[];
    for (final _Seat s in <_Seat>[a, b, a]) {
      got.add(_d(await _askIce(s)));
    }
    final List<String> needles = <String>[
      _secret,
      for (final Map<String, Object?> d in got) ...<String>[
        d['credential']! as String,
        d['username']! as String,
        (d['username']! as String).split(':')[1],
      ],
    ];
    for (final String line in r.logs) {
      for (final String n in needles) {
        expect(line.contains(n), isFalse,
            reason: 'log line "$line" must not carry minted or secret text');
      }
    }
    final Iterable<String> okLines = r.logs.where(
        (String l) => l.contains('type=voice_ice') && l.contains('outcome=ok'));
    expect(okLines, hasLength(3),
        reason: 'one plain ok line per request; logs: ${r.logs}');
  });

  _scenario('BAD_FIELD for any key in d', (_Rig r) async {
    final (_Seat a, _) = await r.room2();
    for (final Map<String, Object?> d in <Map<String, Object?>>[
      <String, Object?>{'x': 1},
      <String, Object?>{'ttl': 3600},
    ]) {
      final String id = a.c.send('voice_ice', d);
      _expectErr(await a.c.answerTo(id), 'BAD_FIELD', because: 'd=$d');
    }
  });

  _scenario('flag off: VOICE_UNAVAILABLE even with a good secret',
      (_Rig r) async {
    final (_Seat a, _) = await r.room2();
    _expectErr(await _askIce(a), 'VOICE_UNAVAILABLE', because: 'flag off');
  }, voiceEnabled: false);

  _scenario('secret missing: VOICE_UNAVAILABLE', (_Rig r) async {
    final (_Seat a, _) = await r.room2();
    _expectErr(await _askIce(a), 'VOICE_UNAVAILABLE',
        because: 'no VOICE_TURN_SECRET');
  }, secret: null);

  _scenario('secret too short: VOICE_UNAVAILABLE', (_Rig r) async {
    final (_Seat a, _) = await r.room2();
    _expectErr(await _askIce(a), 'VOICE_UNAVAILABLE',
        because: '31 character secret');
  }, secret: 'x' * 31);

  _scenario('solo room: VOICE_UNAVAILABLE', (_Rig r) async {
    final _Seat solo = await r.playComputer();
    _expectErr(await _askIce(solo), 'VOICE_UNAVAILABLE',
        because: 'one human and a computer seat');
  });

  _scenario('lobby with one human so far: VOICE_UNAVAILABLE', (_Rig r) async {
    final _Seat host = await r.create();
    _expectErr(await _askIce(host), 'VOICE_UNAVAILABLE',
        because: 'only one human seated');
  });

  _scenario('old build: VOICE_UNAVAILABLE', (_Rig r) async {
    final (_Seat a, _Seat b) =
        await r.room2(hostBuild: _oldBuild, guestBuild: _voiceBuild);
    _expectErr(await _askIce(a), 'VOICE_UNAVAILABLE',
        because: 'build below kVoiceMinBuild');
    final (_Seat c, _) = await r.room2(hostBuild: null);
    _expectErr(await _askIce(c), 'VOICE_UNAVAILABLE',
        because: 'no build header');
    _expectGoodIce(await _askIce(b), b,
        nowSeconds: _nowSeconds(r), because: 'the capable seat still gets one');
  });

  _scenario('seat without install: VOICE_UNAVAILABLE', (_Rig r) async {
    final _Seat host = await r.create(omitInstall: true);
    await r.join(host);
    _expectErr(await _askIce(host), 'VOICE_UNAVAILABLE', because: 'no install');
  });

  _scenario('socket with no seat: BAD_SEAT_TOKEN', (_Rig r) async {
    final _C c = await r.open();
    final String id = c.send('voice_ice', <String, Object?>{});
    final Map<String, Object?> reply = await c.answerTo(id);
    expect(_d(reply)['code'], 'BAD_SEAT_TOKEN', reason: '$reply');
  });

  _scenario('rate limit: 6 per seat per 60 s, the 7th is RATE_LIMITED',
      (_Rig r) async {
    final (_Seat a, _Seat b) = await r.room2();
    expect(voiceIceWindowLimit, 6);
    expect(voiceIceWindow, const Duration(seconds: 60));
    for (int i = 0; i < 6; i++) {
      r.clock.advance(_s1);
      _expectGoodIce(await _askIce(a), a,
          nowSeconds: _nowSeconds(r), because: 'request ${i + 1}');
    }
    // First admit at t=1 s, sixth at t=6 s.
    _expectErr(await _askIce(a), 'RATE_LIMITED', because: '7th inside 60 s');
    r.clock.advance(const Duration(seconds: 50));
    _expectErr(await _askIce(a), 'RATE_LIMITED',
        because: 'still inside 60 s of the first admit; refusals not counted');
    // The other seat has its own window.
    _expectGoodIce(await _askIce(b), b,
        nowSeconds: _nowSeconds(r), because: 'other seat unaffected');
    // t=61 s: the admit at t=1 s has left the window.
    r.clock.advance(const Duration(seconds: 5));
    _expectGoodIce(await _askIce(a), a,
        nowSeconds: _nowSeconds(r), because: 'one slot freed');
    _expectErr(await _askIce(a), 'RATE_LIMITED', because: 'window full again');
    // Connection stays open.
    await a.c.sync();
  });

  // -------------------------------------------------------------------
  // Start-up line from the real binary
  // -------------------------------------------------------------------

  group('bin/server.dart', () {
    test(
        'voice on with a short secret: starts, one line names '
        'VOICE_TURN_SECRET, never the value', () async {
      const String shortSecret = 'c768-short-probe-value';
      final String text = await _runServerOutput(<String, String>{
        'VOICE_ENABLED': '1',
        'VOICE_TURN_SECRET': shortSecret,
      });
      final List<String> lines = const LineSplitter()
          .convert(text)
          .where((String l) => l.contains('VOICE_TURN_SECRET'))
          .toList();
      expect(lines, hasLength(1), reason: 'output: $text');
      expect(text.contains(shortSecret), isFalse,
          reason: 'the value never reaches the output');
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('voice on with a good secret: no line about it, value never printed',
        () async {
      final String text = await _runServerOutput(<String, String>{
        'VOICE_ENABLED': '1',
        'VOICE_TURN_SECRET': _secret,
      });
      expect(text.contains('VOICE_TURN_SECRET'), isFalse,
          reason: 'output: $text');
      expect(text.contains(_secret), isFalse);
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
