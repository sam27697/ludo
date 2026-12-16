// Order 765t: wire tests for in-room voice consent, mute and signalling relay,
// docs/PROTOCOL.md section 46 (X250). Written from section 46 and
// DESIGN-X250-voice.md section 3 against a real WireServer on real sockets,
// with a FakeClock and ping barriers (no sleeps). Nothing here touches server
// implementation internals.
//
// Seams assumed (the implementation lands in order 765):
//
//   V1  `RoomRegistry(..., bool voiceEnabled = false)`: a named boolean
//       argument, matching `chatStore`, `strikeStore` and `ruleset`. All
//       server construction in this file goes through the single helper
//       `_buildServer` below so the implementer only adds
//       `voiceEnabled: voiceEnabled` on that one `RoomRegistry(...)` call.
//       Until then, `_buildServer` omits the argument so this file compiles
//       cleanly against current main and every voice scenario fails at run
//       time.
//   V2  `packages/ludo_server/lib/src/client_build.dart` defines
//       `const int kVoiceMinBuild` (exported from `ludo_server.dart`), with a
//       value >= 2 and <= 999999. Voice-capable test clients send header
//       `Ludo-Client-Build: 999999`; old-build test clients omit the header
//       (build 0) or send `Ludo-Client-Build: 1`.
//   V3  `voice_sig` disconnect-grace clearing rides `server.runTurnExpiryOnce`
//       (the existing 1-second sweep driven on the injected FakeClock).
//   V4  Log lines are captured through a zone print override, as in
//       `c684_short_codes_strikes_test.dart` and `c748_say_wire_test.dart`.
//
// Scope: `voice_ice` belongs to order 768 and is not tested here.
//
// Determinism: every scenario uses its own FakeClock and fresh loopback port,
// with fresh IPs and installs. There are no sleeps: "nothing arrived" is
// proven by a ping barrier (`sync()`), and disconnect processing is synced on
// the server's `presence` frame.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:ludo_engine/ludo_engine.dart' as engine;
import 'package:ludo_server/ludo_server.dart';
import 'package:test/test.dart';

import 'support/queue_injection.dart';

const String _file = 'test/c765_voice_consent_wire_test.dart';

/// Build number sent by voice-capable test clients (>= kVoiceMinBuild).
const int _voiceBuild = 999999;

/// Build number sent by old-build test clients (< kVoiceMinBuild).
const int _oldBuild = 1;

const Duration _s1 = Duration(seconds: 1);
const Duration _s10 = Duration(seconds: 10);
const Duration _s15 = Duration(seconds: 15);
const Duration _s60 = Duration(seconds: 60);

String _repro(String name) =>
    'scenario: "$name". Deterministic: fake clock, no seed. Reproduce with: '
    'cd packages/ludo_server && flock /tmp/ludo-suite.lock dart test $_file '
    '-n "$name"';

Map<String, Object?> _d(Map<String, Object?> frame) =>
    (frame['d'] ?? <String, Object?>{}) as Map<String, Object?>;

// ---------------------------------------------------------------------
// Seam V1: single server construction helper
// ---------------------------------------------------------------------

/// Constructs the [RoomRegistry] and [WireServer] for one scenario.
///
/// Implementer seam: once `RoomRegistry` accepts `bool voiceEnabled = false`,
/// pass `voiceEnabled: voiceEnabled` inside the `RoomRegistry(...)` call here.
({RoomRegistry registry, WireServer server}) _buildServer({
  required FakeClock clock,
  required bool voiceEnabled,
}) {
  final RoomRegistry registry = RoomRegistry(
    clock: clock,
    secure: Random.secure(),
    voiceEnabled: voiceEnabled,
  );
  final WireServer server = WireServer(
    registry: registry,
    rateLimiter: RateLimiter(clock: clock),
    clock: clock,
    automaticTurnExpiry: false,
    trustedProxies: const <String>{'127.0.0.1'},
  );
  return (registry: registry, server: server);
}

// ---------------------------------------------------------------------
// Client
// ---------------------------------------------------------------------

class _C {
  _C._(this._ws, this.ip) {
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
        closed = true;
        for (final Completer<Map<String, Object?>> w in _waiters) {
          w.completeError(StateError('socket closed before a frame arrived'));
        }
        _waiters.clear();
      },
      onError: (Object e) {},
    );
  }

  final WebSocket _ws;
  final String ip;
  final List<Map<String, Object?>> _buf = <Map<String, Object?>>[];
  final List<Completer<Map<String, Object?>>> _waiters =
      <Completer<Map<String, Object?>>>[];
  int _n = 0;
  bool closed = false;

  static Future<_C> connect(Uri uri, String ip, {int? build}) async {
    final Map<String, String> headers = <String, String>{
      'X-Forwarded-For': ip,
      if (build != null) clientBuildHeader: '$build',
    };
    final WebSocket ws =
        await WebSocket.connect(uri.toString(), headers: headers);
    return _C._(ws, ip);
  }

  String send(String type, Map<String, Object?> data, {String? id}) {
    final String messageId = id ?? 'c765-msg-${++_n}';
    _ws.add(jsonEncode(<String, Object?>{
      'v': 1,
      't': type,
      'id': messageId,
      'd': data,
    }));
    return messageId;
  }

  Future<Map<String, Object?>> next({
    Duration timeout = const Duration(seconds: 4),
  }) {
    if (_buf.isNotEmpty) {
      return Future<Map<String, Object?>>.value(_buf.removeAt(0));
    }
    final Completer<Map<String, Object?>> c = Completer<Map<String, Object?>>();
    _waiters.add(c);
    return c.future.timeout(timeout, onTimeout: () {
      _waiters.remove(c);
      throw TestFailure('expected another frame on the socket of $ip within '
          '$timeout and none arrived');
    });
  }

  /// Ping barrier: returns every frame queued for this socket before the pong.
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
    throw TestFailure('no pong within 120 frames; saw $frames');
  }

  Future<Map<String, Object?>> untilType(String type, {int max = 60}) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < max; i++) {
      final Map<String, Object?> f = await next();
      if (f['t'] == type) {
        return f;
      }
      seen.add('${f['t']}${f['t'] == 'error' ? ':${_d(f)['code']}' : ''}');
    }
    throw TestFailure('expected a "$type" frame within $max frames; saw $seen');
  }

  /// The first frame answering [id], skipping unsolicited pushes.
  Future<Map<String, Object?>> answerTo(String id, {int max = 60}) async {
    final List<String> seen = <String>[];
    for (int i = 0; i < max; i++) {
      final Map<String, Object?> f = await next();
      if (f['re'] == id) {
        return f;
      }
      seen.add('${f['t']}');
    }
    throw TestFailure('expected a frame with re=$id within $max frames; '
        'saw $seen');
  }

  Future<void> close() async {
    if (_ws.readyState == WebSocket.open) {
      await _ws.close();
    }
  }
}

class _Seat {
  _Seat(
    this.c,
    this.seat,
    this.token,
    this.code,
    this.linkId,
    this.install,
    this.name,
  );

  _C c;
  final int seat;
  final String token;
  final String code;
  final String linkId;
  final String? install;
  final String name;
}

// ---------------------------------------------------------------------
// Rig: in-process WireServer on a FakeClock with captured logs
// ---------------------------------------------------------------------

class _Rig {
  _Rig(this.name, {this.voiceEnabled = true});

  final String name;
  final bool voiceEnabled;
  final FakeClock clock = FakeClock(DateTime.utc(2026, 12, 13, 12));
  final List<String> logs = <String>[];
  final List<_C> clients = <_C>[];
  late final RoomRegistry registry;
  late final WireServer server;
  late final Uri uri;
  int _ipN = 0;
  int _instN = 0;
  int _nameN = 0;

  String freshIp() {
    final int n = ++_ipN;
    return '10.${(n >> 16) & 255}.${(n >> 8) & 255}.${n & 255}';
  }

  String freshInstall(String tag) => 'inst-$tag-${++_instN}-0123456789';

  Future<void> boot() async {
    final ({RoomRegistry registry, WireServer server}) built =
        _buildServer(clock: clock, voiceEnabled: voiceEnabled);
    registry = built.registry;
    server = built.server;
    await server.start(address: InternetAddress.loopbackIPv4, port: 0);
    uri = Uri(scheme: 'ws', host: '127.0.0.1', port: server.port, path: '/');
  }

  void advance(Duration d) => clock.advance(d);

  Future<_C> open({String? ip, int? build = _voiceBuild}) async {
    final _C c = await _C.connect(uri, ip ?? freshIp(), build: build);
    clients.add(c);
    return c;
  }

  Future<_Seat> create({
    String? install,
    bool omitInstall = false,
    int players = 2,
    bool openRoom = false,
    int? build = _voiceBuild,
    String? name,
  }) async {
    final _C c = await open(build: build);
    final String nm = name ?? 'Host${++_nameN}';
    final String? inst = omitInstall ? null : (install ?? freshInstall('host'));
    c.send('create_room', <String, Object?>{
      'name': nm,
      'players': players,
      if (openRoom) 'open': true,
      if (inst != null) 'install': inst,
    });
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('create_room should answer seat_assigned first; got '
          '${sa['t']}: ${sa['d']}');
    }
    final Map<String, Object?> room = await c.next();
    if (room['t'] != 'room') {
      throw TestFailure('create_room second frame should be room; got $room');
    }
    await c.sync();
    return _Seat(
      c,
      _d(sa)['seat']! as int,
      _d(sa)['seat_token']! as String,
      _d(room)['code']! as String,
      _d(room)['link_id']! as String,
      inst,
      nm,
    );
  }

  Future<_Seat> join(
    _Seat host, {
    List<_Seat> others = const <_Seat>[],
    String? install,
    bool omitInstall = false,
    bool viaLink = false,
    int? build = _voiceBuild,
    String? name,
  }) async {
    final _C c = await open(build: build);
    final String nm = name ?? 'Guest${++_nameN}';
    final String? inst =
        omitInstall ? null : (install ?? freshInstall('guest'));
    final bool useLink = viaLink || inst == null;
    c.send('join_room', <String, Object?>{
      if (useLink) 'link': host.linkId else 'code': host.code,
      'name': nm,
      if (inst != null) 'install': inst,
    });
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('join_room should seat at once; got ${sa['t']}: '
          '${sa['d']}');
    }
    final Map<String, Object?> room = await c.untilType('room');
    await c.sync();
    await host.c.sync();
    for (final _Seat o in others) {
      await o.c.sync();
    }
    return _Seat(
      c,
      _d(sa)['seat']! as int,
      _d(sa)['seat_token']! as String,
      host.code,
      _d(room)['link_id']! as String,
      inst,
      nm,
    );
  }

  Future<(_Seat, _Seat)> room2({
    String? hostInstall,
    String? guestInstall,
    int? hostBuild = _voiceBuild,
    int? guestBuild = _voiceBuild,
  }) async {
    final _Seat h = await create(
      players: 2,
      install: hostInstall,
      build: hostBuild,
    );
    final _Seat g = await join(
      h,
      install: guestInstall,
      build: guestBuild,
    );
    return (h, g);
  }

  Future<(_Seat, _Seat, _Seat)> room3({
    int? b1 = _voiceBuild,
    int? b2 = _voiceBuild,
    int? b3 = _voiceBuild,
  }) async {
    final _Seat s0 = await create(players: 3, build: b1);
    final _Seat s1 = await join(s0, build: b2);
    final _Seat s2 = await join(s0, others: <_Seat>[s1], build: b3);
    return (s0, s1, s2);
  }

  Future<(_Seat, _Seat, _Seat, _Seat)> room4() async {
    final _Seat s0 = await create(players: 4);
    final _Seat s1 = await join(s0);
    final _Seat s2 = await join(s0, others: <_Seat>[s1]);
    final _Seat s3 = await join(s0, others: <_Seat>[s1, s2]);
    return (s0, s1, s2, s3);
  }

  /// Creates a solo human-plus-computer room via `play_computer` and drains
  /// through the opening `turn`.
  Future<_Seat> playComputer({
    int players = 2,
    int? build = _voiceBuild,
  }) async {
    final _C c = await open(build: build);
    final String nm = 'Solo${++_nameN}';
    final String inst = freshInstall('solo');
    c.send('play_computer', <String, Object?>{
      'name': nm,
      'players': players,
      'install': inst,
    });
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('play_computer should answer seat_assigned first; '
          'got ${sa['t']}: ${sa['d']}');
    }
    final Map<String, Object?> room = await c.untilType('room');
    await c.untilType('turn');
    await c.sync();
    return _Seat(
      c,
      _d(sa)['seat']! as int,
      _d(sa)['seat_token']! as String,
      _d(room)['code']! as String,
      _d(room)['link_id']! as String,
      inst,
      nm,
    );
  }

  /// Creates a 4-seat room with 2 humans (seats 0 and 1) and 2 computer seats
  /// (seats 2 and 3) via `fill_computer`, started and drained.
  Future<(_Seat, _Seat)> mixedHumanComputerRoom() async {
    final _Seat s0 = await create(players: 4, openRoom: true);
    final _Seat s1 = await join(s0);
    advance(_s60);
    s0.c.send('fill_computer', <String, Object?>{});
    await s0.c.untilType('turn');
    await s1.c.untilType('turn');
    await s0.c.sync();
    await s1.c.sync();
    return (s0, s1);
  }

  /// Rejoins [s] on a fresh socket and returns every frame pushed right after
  /// `room` up to the ping barrier (including `voice_state`).
  Future<List<Map<String, Object?>>> resumeOn(
    _Seat s, {
    int? build = _voiceBuild,
  }) async {
    final _C c = await open(build: build);
    c.send('resume', <String, Object?>{'code': s.code, 'seat_token': s.token});
    final Map<String, Object?> sa = await c.next();
    if (sa['t'] != 'seat_assigned') {
      throw TestFailure('resume should answer seat_assigned first; got '
          '${sa['t']}: ${sa['d']}');
    }
    await c.untilType('room');
    final List<Map<String, Object?>> trailing = await c.sync();
    s.c = c;
    return trailing;
  }

  Future<void> startGame(_Seat host, List<_Seat> others) async {
    host.c.send('start_game', <String, Object?>{});
    await host.c.untilType('game_started');
    await host.c.untilType('turn');
    for (final _Seat o in others) {
      await o.c.untilType('game_started');
      await o.c.untilType('turn');
    }
    await host.c.sync();
    for (final _Seat o in others) {
      await o.c.sync();
    }
  }

  /// Forces the host to win on the next move and drains through `game_over`
  /// plus the trailing ping barrier on every seat. Returns frames after
  /// `game_over` for the host.
  Future<List<Map<String, Object?>>> finishGame(
    _Seat host,
    List<_Seat> others,
  ) async {
    final Room? room = registry.lookup(host.code);
    if (room == null || room.game == null) {
      fail('setup: room ${host.code} has no game to finish');
    }
    forceQueueGame(
      room,
      currentSeat: host.seat,
      phase: engine.GamePhase.awaitMove,
      queue: const <int>[3, 5],
      tokens: <int, List<int>>{
        host.seat: <int>[57, 57, 57, 54],
      },
      now: clock.now,
    );
    host.c.send('move', <String, Object?>{'token': 3, 'face': 3});
    await host.c.untilType('game_over');
    for (final _Seat o in others) {
      await o.c.untilType('game_over');
    }
    final List<Map<String, Object?>> hostTrailing = await host.c.sync();
    for (final _Seat o in others) {
      await o.c.sync();
    }
    return hostTrailing;
  }

  Future<void> dispose() async {
    for (final _C c in clients) {
      try {
        await c.close();
      } catch (_) {
        // Socket may already be closed.
      }
    }
    clients.clear();
    await server.close();
  }
}

void _scenario(
  String name,
  Future<void> Function(_Rig r) body, {
  bool voiceEnabled = true,
  Timeout? timeout,
}) {
  test(name, () async {
    final _Rig r = _Rig(name, voiceEnabled: voiceEnabled);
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
    } on Object catch (e, s) {
      throw TestFailure('scenario died with ${e.runtimeType}: $e\n$s\n'
          '${_repro(name)}');
    } finally {
      await r.dispose();
    }
  }, timeout: timeout);
}

// ---------------------------------------------------------------------
// Assertions and voice helpers
// ---------------------------------------------------------------------

void expectErr(
  Map<String, Object?> frame,
  String code, {
  required String because,
}) {
  if (frame['t'] != 'error') {
    throw TestFailure('$because: expected error $code, got '
        '"${frame['t']}": ${frame['d']}');
  }
  final Object? got = _d(frame)['code'];
  if (got != code) {
    throw TestFailure('$because: expected error $code, got $got '
        '(message: "${_d(frame)['message']}")');
  }
}

void expectVoiceState(
  Map<String, Object?> frame, {
  String? re,
  required String because,
}) {
  expect(frame['t'], 'voice_state',
      reason: '$because: expected voice_state, got "${frame['t']}" '
          '${frame['d']}');
  if (re == null) {
    expect(frame.containsKey('re'), isFalse,
        reason: '$because: push copy must not carry re; got ${frame['re']}');
  } else {
    expect(frame['re'], re,
        reason: '$because: requester copy must carry re=$re');
  }
  expect(frame.containsKey('seq'), isFalse,
      reason: '$because: voice_state carries no top-level seq');
  final Map<String, Object?> d = _d(frame);
  expect(d.containsKey('seq'), isFalse,
      reason: '$because: voice_state carries no seq in d');
  expect(d.keys.toSet(), equals(<String>{'pairs', 'mic_on', 'unavailable'}),
      reason: '$because: voice_state d keys must be pairs, mic_on, '
          'unavailable; got $d');
}

List<Map<String, Object?>> _pairsOf(Map<String, Object?> voiceStateFrame) {
  final Object? raw = _d(voiceStateFrame)['pairs'];
  expect(raw, isA<List<Object?>>(),
      reason: 'voice_state.pairs must be a list; got ${voiceStateFrame['d']}');
  return (raw! as List<Object?>)
      .map((Object? e) => e! as Map<String, Object?>)
      .toList();
}

List<int> _intListOf(Map<String, Object?> voiceStateFrame, String key) {
  final Object? raw = _d(voiceStateFrame)[key];
  expect(raw, isA<List<Object?>>(),
      reason: 'voice_state.$key must be a list; got ${voiceStateFrame['d']}');
  return (raw! as List<Object?>).map((Object? e) => e! as int).toList();
}

String? _pairState(Map<String, Object?> voiceStateFrame, int from, int to) {
  for (final Map<String, Object?> p in _pairsOf(voiceStateFrame)) {
    if (p['from'] == from && p['to'] == to) {
      return p['state'] as String?;
    }
  }
  return null;
}

/// Asserts no frame of [type] arrived on [s] up to a ping barrier.
Future<List<Map<String, Object?>>> expectNoType(
  _Seat s,
  String type, {
  required String because,
}) async {
  final List<Map<String, Object?>> frames = await s.c.sync();
  final List<Map<String, Object?>> matches =
      frames.where((Map<String, Object?> f) => f['t'] == type).toList();
  expect(matches, isEmpty,
      reason: '$because: seat ${s.seat} must not receive "$type"; '
          'got $matches (all frames: $frames)');
  return frames;
}

/// Sends `voice_talk` from [speaker], asserts the requester's `voice_state`
/// reply, and drains [others].
Future<Map<String, Object?>> voiceTalk(
  _Seat speaker,
  List<_Seat> others, {
  required String because,
}) async {
  final String id = speaker.c.send('voice_talk', <String, Object?>{});
  final Map<String, Object?> reply = await speaker.c.answerTo(id);
  expectVoiceState(reply, re: id, because: '$because: voice_talk reply');
  for (final _Seat o in others) {
    await o.c.sync();
  }
  return reply;
}

/// Sends `voice_answer` from [listener] for [speaker], asserts `voice_state`
/// reply, and drains [others].
Future<Map<String, Object?>> voiceAnswer(
  _Seat listener,
  _Seat speaker, {
  required bool accept,
  List<_Seat> others = const <_Seat>[],
  required String because,
}) async {
  final String id = listener.c.send('voice_answer', <String, Object?>{
    'from': speaker.seat,
    'accept': accept,
  });
  final Map<String, Object?> reply = await listener.c.answerTo(id);
  expectVoiceState(reply, re: id, because: '$because: voice_answer reply');
  for (final _Seat o in others) {
    await o.c.sync();
  }
  return reply;
}

/// Sends `voice_sig` from [from] to [to] and expects it to be relayed cleanly.
Future<Map<String, Object?>> sendRelayedSig(
  _Seat from,
  _Seat to, {
  required String kind,
  required String payload,
  required String because,
}) async {
  from.c.send('voice_sig', <String, Object?>{
    'to': to.seat,
    'kind': kind,
    'payload': payload,
  });
  final List<Map<String, Object?>> senderFrames = await from.c.sync();
  expect(
    senderFrames.where((Map<String, Object?> f) => f['t'] == 'error'),
    isEmpty,
    reason: '$because: admitted voice_sig must not return an error to sender; '
        'got $senderFrames',
  );
  final Map<String, Object?> relayed = await to.c.untilType('voice_sig');
  expect(relayed.containsKey('re'), isFalse,
      reason: '$because: relayed voice_sig carries no re');
  expect(relayed.containsKey('seq'), isFalse,
      reason: '$because: relayed voice_sig carries no seq');
  expect(
      _d(relayed),
      <String, Object?>{
        'from': from.seat,
        'to': to.seat,
        'kind': kind,
        'payload': payload,
      },
      reason: '$because: relayed voice_sig payload must match exactly');
  return relayed;
}

/// Sends `voice_sig` from [from] to [to], asserts `VOICE_NOT_CONSENTED` to
/// [from], and proves with a ping barrier that [to] receives no `voice_sig`.
Future<void> expectSigNotConsented(
  _Seat from,
  _Seat to, {
  required String kind,
  String payload = 'v=0\r\no=- 1 1 IN IP4 127.0.0.1',
  required String because,
}) async {
  final String id = from.c.send('voice_sig', <String, Object?>{
    'to': to.seat,
    'kind': kind,
    'payload': payload,
  });
  final Map<String, Object?> reply = await from.c.answerTo(id);
  expectErr(reply, 'VOICE_NOT_CONSENTED', because: because);
  await expectNoType(to, 'voice_sig',
      because: '$because: peer must never receive unconsented voice_sig');
}

void main() {
  // -------------------------------------------------------------------
  // Flag off, solo room, missing install, malformed payloads
  // -------------------------------------------------------------------

  _scenario(
    'flag off: every voice_* message returns VOICE_UNAVAILABLE',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      final List<(String, Map<String, Object?>)> cases =
          <(String, Map<String, Object?>)>[
        ('voice_talk', <String, Object?>{}),
        ('voice_answer', <String, Object?>{'from': b.seat, 'accept': true}),
        ('voice_mute', <String, Object?>{'seat': b.seat, 'on': true}),
        (
          'voice_sig',
          <String, Object?>{
            'to': b.seat,
            'kind': 'offer',
            'payload': 'sdp-offer',
          }
        ),
        ('voice_mic', <String, Object?>{'on': true}),
        ('voice_report', <String, Object?>{'seat': b.seat}),
      ];
      for (final (String type, Map<String, Object?> d) in cases) {
        r.advance(_s1);
        final String id = a.c.send(type, d);
        final Map<String, Object?> reply = await a.c.answerTo(id);
        expectErr(reply, 'VOICE_UNAVAILABLE',
            because: 'VOICE_ENABLED off for $type');
      }
      // Connection remains open after VOICE_UNAVAILABLE.
      await expectNoType(b, 'voice_ask',
          because: 'flag off sends no voice_ask');
      await expectNoType(b, 'voice_sig',
          because: 'flag off relays no voice_sig');
    },
    voiceEnabled: false,
  );

  _scenario(
    'solo room: one human plus computer seats returns VOICE_UNAVAILABLE',
    (_Rig r) async {
      for (final int players in <int>[2, 4]) {
        final _Seat solo = await r.playComputer(players: players);
        final int botSeat = players == 2 ? 2 : 1;
        final List<(String, Map<String, Object?>)> cases =
            <(String, Map<String, Object?>)>[
          ('voice_talk', <String, Object?>{}),
          ('voice_answer', <String, Object?>{'from': botSeat, 'accept': true}),
          ('voice_mute', <String, Object?>{'seat': botSeat, 'on': true}),
          (
            'voice_sig',
            <String, Object?>{
              'to': botSeat,
              'kind': 'offer',
              'payload': 'sdp-offer',
            }
          ),
          ('voice_mic', <String, Object?>{'on': true}),
          ('voice_report', <String, Object?>{'seat': botSeat}),
        ];
        for (final (String type, Map<String, Object?> d) in cases) {
          r.advance(_s1);
          final String id = solo.c.send(type, d);
          final Map<String, Object?> reply = await solo.c.answerTo(id);
          expectErr(reply, 'VOICE_UNAVAILABLE',
              because: 'solo room ($players players) for $type');
        }
      }
    },
  );

  _scenario(
    'no install: seat without install returns VOICE_UNAVAILABLE',
    (_Rig r) async {
      final _Seat host = await r.create(players: 2, omitInstall: true);
      final _Seat guest = await r.join(host);
      final String id = host.c.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> reply = await host.c.answerTo(id);
      expectErr(reply, 'VOICE_UNAVAILABLE',
          because: 'seat with no install cannot use voice');
      await expectNoType(guest, 'voice_ask',
          because: 'refused voice_talk sends no ask');
    },
  );

  _scenario(
    'malformed: BAD_FIELD for every invalid voice_* payload',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      // In a 2-seat room, canonical seats are 0 and 2; seat 1 is unoccupied.
      const int unoccupied = 1;
      final String over4096Ascii = 'a' * 4097;
      // 2-byte UTF-8 character repeated 2049 times = 4098 UTF-8 bytes.
      final String over4096Utf8 = '\u0634' * 2049;
      expect(utf8.encode(over4096Utf8).length, 4098);

      final List<(String, String, Map<String, Object?>)> bad =
          <(String, String, Map<String, Object?>)>[
        // voice_talk
        ('voice_talk extra key', 'voice_talk', <String, Object?>{'x': 1}),
        // voice_answer
        ('voice_answer empty', 'voice_answer', <String, Object?>{}),
        (
          'voice_answer missing accept',
          'voice_answer',
          <String, Object?>{'from': b.seat}
        ),
        (
          'voice_answer missing from',
          'voice_answer',
          <String, Object?>{'accept': true}
        ),
        (
          'voice_answer extra key',
          'voice_answer',
          <String, Object?>{'from': b.seat, 'accept': true, 'x': 1}
        ),
        (
          'voice_answer from wrong type',
          'voice_answer',
          <String, Object?>{'from': '${b.seat}', 'accept': true}
        ),
        (
          'voice_answer accept wrong type',
          'voice_answer',
          <String, Object?>{'from': b.seat, 'accept': 1}
        ),
        (
          'voice_answer from negative',
          'voice_answer',
          <String, Object?>{'from': -1, 'accept': true}
        ),
        (
          'voice_answer from >= 4',
          'voice_answer',
          <String, Object?>{'from': 4, 'accept': true}
        ),
        (
          'voice_answer from self',
          'voice_answer',
          <String, Object?>{'from': a.seat, 'accept': true}
        ),
        (
          'voice_answer from unoccupied',
          'voice_answer',
          <String, Object?>{'from': unoccupied, 'accept': true}
        ),
        // voice_mute
        ('voice_mute empty', 'voice_mute', <String, Object?>{}),
        (
          'voice_mute missing on',
          'voice_mute',
          <String, Object?>{'seat': b.seat}
        ),
        (
          'voice_mute missing seat',
          'voice_mute',
          <String, Object?>{'on': true}
        ),
        (
          'voice_mute extra key',
          'voice_mute',
          <String, Object?>{'seat': b.seat, 'on': true, 'x': 1}
        ),
        (
          'voice_mute seat wrong type',
          'voice_mute',
          <String, Object?>{'seat': '${b.seat}', 'on': true}
        ),
        (
          'voice_mute on wrong type',
          'voice_mute',
          <String, Object?>{'seat': b.seat, 'on': 'yes'}
        ),
        (
          'voice_mute seat negative',
          'voice_mute',
          <String, Object?>{'seat': -1, 'on': true}
        ),
        (
          'voice_mute seat >= 4',
          'voice_mute',
          <String, Object?>{'seat': 4, 'on': true}
        ),
        (
          'voice_mute seat self',
          'voice_mute',
          <String, Object?>{'seat': a.seat, 'on': true}
        ),
        (
          'voice_mute seat unoccupied',
          'voice_mute',
          <String, Object?>{'seat': unoccupied, 'on': true}
        ),
        // voice_mic
        ('voice_mic empty', 'voice_mic', <String, Object?>{}),
        ('voice_mic wrong type int', 'voice_mic', <String, Object?>{'on': 1}),
        (
          'voice_mic wrong type null',
          'voice_mic',
          <String, Object?>{'on': null}
        ),
        (
          'voice_mic extra seat key',
          'voice_mic',
          <String, Object?>{'on': true, 'seat': b.seat}
        ),
        // voice_sig
        ('voice_sig empty', 'voice_sig', <String, Object?>{}),
        (
          'voice_sig missing to',
          'voice_sig',
          <String, Object?>{'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig missing kind',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'payload': 'x'}
        ),
        (
          'voice_sig missing payload',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 'offer'}
        ),
        (
          'voice_sig extra key',
          'voice_sig',
          <String, Object?>{
            'to': b.seat,
            'kind': 'offer',
            'payload': 'x',
            'from': a.seat,
          }
        ),
        (
          'voice_sig to wrong type',
          'voice_sig',
          <String, Object?>{'to': '${b.seat}', 'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig kind wrong type',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 1, 'payload': 'x'}
        ),
        (
          'voice_sig payload wrong type',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 'offer', 'payload': 123}
        ),
        (
          'voice_sig to negative',
          'voice_sig',
          <String, Object?>{'to': -1, 'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig to >= 4',
          'voice_sig',
          <String, Object?>{'to': 4, 'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig to self',
          'voice_sig',
          <String, Object?>{'to': a.seat, 'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig to unoccupied',
          'voice_sig',
          <String, Object?>{'to': unoccupied, 'kind': 'offer', 'payload': 'x'}
        ),
        (
          'voice_sig bad kind',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 'candidate', 'payload': 'x'}
        ),
        (
          'voice_sig upper-case kind',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 'OFFER', 'payload': 'x'}
        ),
        (
          'voice_sig empty payload',
          'voice_sig',
          <String, Object?>{'to': b.seat, 'kind': 'offer', 'payload': ''}
        ),
        (
          'voice_sig payload 4097 ASCII bytes',
          'voice_sig',
          <String, Object?>{
            'to': b.seat,
            'kind': 'offer',
            'payload': over4096Ascii,
          }
        ),
        (
          'voice_sig payload 4098 UTF-8 bytes',
          'voice_sig',
          <String, Object?>{
            'to': b.seat,
            'kind': 'offer',
            'payload': over4096Utf8,
          }
        ),
        // voice_report
        ('voice_report empty', 'voice_report', <String, Object?>{}),
        (
          'voice_report extra key',
          'voice_report',
          <String, Object?>{'seat': b.seat, 'reason': 'noise'}
        ),
        (
          'voice_report seat wrong type',
          'voice_report',
          <String, Object?>{'seat': '${b.seat}'}
        ),
        (
          'voice_report seat negative',
          'voice_report',
          <String, Object?>{'seat': -1}
        ),
        (
          'voice_report seat >= 4',
          'voice_report',
          <String, Object?>{'seat': 4}
        ),
        (
          'voice_report seat self',
          'voice_report',
          <String, Object?>{'seat': a.seat}
        ),
        (
          'voice_report seat unoccupied',
          'voice_report',
          <String, Object?>{'seat': unoccupied}
        ),
      ];

      final List<String> failures = <String>[];
      for (final (String label, String type, Map<String, Object?> d) in bad) {
        r.advance(_s1);
        final String id = a.c.send(type, d);
        final Map<String, Object?> reply = await a.c.answerTo(id);
        if (reply['t'] != 'error' || _d(reply)['code'] != 'BAD_FIELD') {
          failures.add('$label: expected BAD_FIELD, got '
              '${reply['t']} ${reply['d']}');
        }
      }
      expect(failures, isEmpty,
          reason: 'malformed voice_* payloads must return BAD_FIELD:\n'
              '${failures.join('\n')}');

      // Socket is still open and unseated socket gets BAD_SEAT_TOKEN.
      await voiceTalk(a, <_Seat>[b],
          because: 'valid voice_talk after malformed inputs');
      final _C unseated = await r.open();
      final String id = unseated.send('voice_talk', <String, Object?>{});
      expectErr(await unseated.answerTo(id), 'BAD_SEAT_TOKEN',
          because: 'unseated socket cannot send voice_talk');
    },
  );

  // -------------------------------------------------------------------
  // Computer seat mixed with humans
  // -------------------------------------------------------------------

  // The phone draws the mic button only once it holds a `voice_state`, so a
  // game must hand one out at its start, with nobody reconnecting first.
  _scenario(
    'game start: every voice-capable human gets voice_state after the '
    'opening turn',
    (_Rig r) async {
      final (_Seat s0, _Seat s1, _Seat s2) = await r.room3(b3: _oldBuild);
      s0.c.send('start_game', <String, Object?>{});
      for (final _Seat s in <_Seat>[s0, s1]) {
        await s.c.untilType('turn');
        final List<Map<String, Object?>> states = (await s.c.sync())
            .where((Map<String, Object?> f) => f['t'] == 'voice_state')
            .toList();
        expect(states, hasLength(1),
            reason: 'seat ${s.seat} gets one voice_state at the start');
        expectVoiceState(states.single, re: null, because: 'game start');
        expect(_pairState(states.single, s0.seat, s1.seat), 'none');
        expect(_intListOf(states.single, 'unavailable'), <int>[s2.seat]);
      }
      await s2.c.untilType('turn');
      await expectNoType(s2, 'voice_state',
          because: 'an old build gets no voice_state');
    },
  );

  _scenario(
    'game start: humans beside computer seats get voice_state too',
    (_Rig r) async {
      final _Seat s0 = await r.create(players: 4, openRoom: true);
      final _Seat s1 = await r.join(s0);
      r.advance(_s60);
      s0.c.send('fill_computer', <String, Object?>{});
      for (final _Seat s in <_Seat>[s0, s1]) {
        await s.c.untilType('turn');
        expectVoiceState(await s.c.untilType('voice_state'),
            re: null, because: 'mixed room start, seat ${s.seat}');
      }
    },
  );

  _scenario(
    'game start: no voice_state with the flag off',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      a.c.send('start_game', <String, Object?>{});
      for (final _Seat s in <_Seat>[a, b]) {
        await s.c.untilType('turn');
        await expectNoType(s, 'voice_state', because: 'flag off');
      }
    },
    voiceEnabled: false,
  );

  _scenario(
    'computer seat: never asked and never appears in voice_state rows',
    (_Rig r) async {
      final (_Seat s0, _Seat s1) = await r.mixedHumanComputerRoom();
      // Seats 0 and 1 are human; seats 2 and 3 are computer seats.
      final String talkId = s0.c.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> s0State = await s0.c.answerTo(talkId);
      expectVoiceState(s0State, re: talkId, because: 'mixed room voice_talk');

      final List<Map<String, Object?>> s1Frames = await s1.c.sync();
      expect(
        s1Frames.any((Map<String, Object?> f) =>
            f['t'] == 'voice_ask' && _d(f)['from'] == s0.seat),
        isTrue,
        reason: 'human seat 1 receives voice_ask from seat 0; got $s1Frames',
      );

      for (final Map<String, Object?> p in _pairsOf(s0State)) {
        expect(p['from'] == 2 || p['from'] == 3 || p['to'] == 2 || p['to'] == 3,
            isFalse,
            reason: 'computer seats 2 and 3 must never appear in pairs: $p');
      }
      expect(_intListOf(s0State, 'mic_on'), isNot(contains(2)));
      expect(_intListOf(s0State, 'mic_on'), isNot(contains(3)));
      expect(_intListOf(s0State, 'unavailable'), isNot(contains(2)));
      expect(_intListOf(s0State, 'unavailable'), isNot(contains(3)));
      expect(_pairState(s0State, s0.seat, s1.seat), 'asked');

      // Targeting a computer seat is BAD_FIELD on every peer-addressed message.
      for (final (String type, Map<String, Object?> d)
          in <(String, Map<String, Object?>)>[
        ('voice_answer', <String, Object?>{'from': 2, 'accept': true}),
        ('voice_mute', <String, Object?>{'seat': 2, 'on': true}),
        (
          'voice_sig',
          <String, Object?>{'to': 2, 'kind': 'offer', 'payload': 'sdp'}
        ),
        ('voice_report', <String, Object?>{'seat': 2}),
      ]) {
        r.advance(_s1);
        final String id = s0.c.send(type, d);
        expectErr(await s0.c.answerTo(id), 'BAD_FIELD',
            because: '$type targeting computer seat 2');
      }

      // Human-to-human voice still works normally alongside computer seats.
      await voiceAnswer(s1, s0,
          accept: true, others: <_Seat>[s0], because: 'human accepts');
      await sendRelayedSig(s0, s1,
          kind: 'offer',
          payload: 'v=0-mixed-offer',
          because: 'human-to-human offer in mixed room');
    },
  );

  // -------------------------------------------------------------------
  // Rule 1: direction-checked relay
  // -------------------------------------------------------------------

  _scenario(
    'rule 1: offer, answer and ice relay on accepted pair and drop otherwise '
    'with VOICE_NOT_CONSENTED',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();

      // State none: every kind in either direction is dropped.
      await expectSigNotConsented(a, b,
          kind: 'offer', because: 'rule 1: offer while pair is none');
      await expectSigNotConsented(a, b,
          kind: 'ice', because: 'rule 1: ice while pair is none');
      await expectSigNotConsented(b, a,
          kind: 'answer', because: 'rule 1: answer while pair is none');
      await expectSigNotConsented(b, a,
          kind: 'ice', because: 'rule 1: reverse ice while pair is none');

      // State asked (not yet accepted): still dropped.
      await voiceTalk(a, <_Seat>[b], because: 'rule 1: a asks b');
      await expectSigNotConsented(a, b,
          kind: 'offer', because: 'rule 1: offer while pair is asked');
      await expectSigNotConsented(a, b,
          kind: 'ice', because: 'rule 1: ice while pair is asked');

      // B accepts A: pair (A, B) is accepted; pair (B, A) is still none.
      final Map<String, Object?> state = await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a], because: 'rule 1: b accepts a');
      expect(_pairState(state, a.seat, b.seat), 'accepted');

      // Offer A->B, answer B->A, and ICE both ways ride (A, B).
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'v=0-offer-a-to-b',
          because: 'rule 1: accepted offer A->B');
      await sendRelayedSig(b, a,
          kind: 'answer',
          payload: 'v=0-answer-b-to-a',
          because: 'rule 1: answer B->A riding accepted (A,B)');
      await sendRelayedSig(a, b,
          kind: 'ice',
          payload: 'candidate:1-a-to-b',
          because: 'rule 1: ice A->B riding accepted (A,B)');
      await sendRelayedSig(b, a,
          kind: 'ice',
          payload: 'candidate:2-b-to-a',
          because: 'rule 1: ice B->A riding accepted (A,B)');

      // Exact 4096-byte payload is admitted.
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'p' * 4096,
          because: 'rule 1 & 5: exact 4096-byte payload relays');

      // Wrong media direction: B has NOT been accepted as speaker by A.
      await expectSigNotConsented(b, a,
          kind: 'offer',
          because: 'rule 1: offer B->A needs (B,A) accepted, not (A,B)');
      await expectSigNotConsented(a, b,
          kind: 'answer',
          because: 'rule 1: answer A->B needs (B,A) accepted, not (A,B)');
    },
  );

  _scenario(
    'rule 1: three and four human seats enforce per-pair consent independently',
    (_Rig r) async {
      // Three human seats.
      final (_Seat a3, _Seat b3, _Seat c3) = await r.room3();
      await voiceTalk(a3, <_Seat>[b3, c3], because: '3-seat talk');
      await voiceAnswer(b3, a3,
          accept: true, others: <_Seat>[a3, c3], because: '3-seat b accepts');
      await voiceAnswer(c3, a3,
          accept: false, others: <_Seat>[a3, b3], because: '3-seat c declines');
      await sendRelayedSig(a3, b3,
          kind: 'offer', payload: '3seat-offer', because: '3-seat accepted');
      await expectSigNotConsented(a3, c3,
          kind: 'offer', because: '3-seat declined listener');
      await expectSigNotConsented(c3, a3,
          kind: 'ice', because: '3-seat declined listener cannot send ice');

      // Four human seats.
      final (_Seat a4, _Seat b4, _Seat c4, _Seat d4) = await r.room4();
      final Map<String, Object?> talkState =
          await voiceTalk(a4, <_Seat>[b4, c4, d4], because: '4-seat talk');
      expect(_pairState(talkState, a4.seat, b4.seat), 'asked');
      expect(_pairState(talkState, a4.seat, c4.seat), 'asked');
      expect(_pairState(talkState, a4.seat, d4.seat), 'asked');

      await voiceAnswer(b4, a4,
          accept: true,
          others: <_Seat>[a4, c4, d4],
          because: '4-seat b accepts');
      await voiceAnswer(c4, a4,
          accept: false,
          others: <_Seat>[a4, b4, d4],
          because: '4-seat c declines');
      // d4 never answers (stays asked).

      await sendRelayedSig(a4, b4,
          kind: 'offer', payload: '4seat-offer', because: '4-seat accepted');
      await expectSigNotConsented(a4, c4,
          kind: 'offer', because: '4-seat declined listener');
      await expectSigNotConsented(a4, d4,
          kind: 'offer', because: '4-seat unanswered listener');
    },
  );

  // -------------------------------------------------------------------
  // Rule 2: listener can never be made to receive
  // -------------------------------------------------------------------

  _scenario(
    'rule 2: offer never delivered to muted, declined, or unanswered listener',
    (_Rig r) async {
      final (_Seat s0, _Seat s1, _Seat s2, _Seat s3) = await r.room4();

      // Seat 1 mutes seat 0 before seat 0 asks.
      final String muteId = s1.c.send('voice_mute', <String, Object?>{
        'seat': s0.seat,
        'on': true,
      });
      expectVoiceState(await s1.c.answerTo(muteId),
          re: muteId, because: 'rule 2: pre-mute reply');
      await s0.c.sync();
      await s2.c.sync();
      await s3.c.sync();

      // Seat 0 calls voice_talk: muted seat 1 receives NO voice_ask.
      final String talkId = s0.c.send('voice_talk', <String, Object?>{});
      expectVoiceState(await s0.c.answerTo(talkId),
          re: talkId, because: 'rule 2: voice_talk');
      await expectNoType(s1, 'voice_ask',
          because: 'rule 2: pre-muted listener must not receive voice_ask');
      final List<Map<String, Object?>> s2Frames = await s2.c.sync();
      final List<Map<String, Object?>> s3Frames = await s3.c.sync();
      expect(
        s2Frames.any((Map<String, Object?> f) =>
            f['t'] == 'voice_ask' && _d(f)['from'] == s0.seat),
        isTrue,
        reason: 'seat 2 receives voice_ask',
      );
      expect(
        s3Frames.any((Map<String, Object?> f) =>
            f['t'] == 'voice_ask' && _d(f)['from'] == s0.seat),
        isTrue,
        reason: 'seat 3 receives voice_ask',
      );

      // Seat 2 declines; seat 3 never answers.
      await voiceAnswer(s2, s0,
          accept: false,
          others: <_Seat>[s0, s1, s3],
          because: 'rule 2: seat 2 declines');

      // Offer and ICE to muted (s1), declined (s2), and unanswered (s3) all
      // fail with VOICE_NOT_CONSENTED and deliver nothing.
      await expectSigNotConsented(s0, s1,
          kind: 'offer', because: 'rule 2: offer to pre-muted listener');
      await expectSigNotConsented(s0, s1,
          kind: 'ice', because: 'rule 2: ice to pre-muted listener');
      await expectSigNotConsented(s0, s2,
          kind: 'offer', because: 'rule 2: offer to declined listener');
      await expectSigNotConsented(s0, s2,
          kind: 'ice', because: 'rule 2: ice to declined listener');
      await expectSigNotConsented(s0, s3,
          kind: 'offer', because: 'rule 2: offer to unanswered listener');
      await expectSigNotConsented(s0, s3,
          kind: 'ice', because: 'rule 2: ice to unanswered listener');

      // Seat 3 accepts, then mutes seat 0: subsequent offer is never delivered.
      await voiceAnswer(s3, s0,
          accept: true,
          others: <_Seat>[s0, s1, s2],
          because: 'rule 2: seat 3 accepts');
      final String m3 = s3.c.send('voice_mute', <String, Object?>{
        'seat': s0.seat,
        'on': true,
      });
      expectVoiceState(await s3.c.answerTo(m3),
          re: m3, because: 'rule 2: seat 3 mutes after accept');
      await s0.c.sync();
      await expectSigNotConsented(s0, s3,
          kind: 'offer', because: 'rule 2: offer after listener mutes');
    },
  );

  // -------------------------------------------------------------------
  // Rule 3: immediate consent changes and voice_state pushes
  // -------------------------------------------------------------------

  _scenario(
    'rule 3: mute revokes relay immediately and pushes voice_state to both '
    'sides without revealing mute',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await voiceTalk(a, <_Seat>[b], because: 'rule 3: a asks b');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a], because: 'rule 3: b accepts');
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'before-mute-offer',
          because: 'rule 3: relay works before mute');

      // B mutes A: voice_state pushed to both B (with re) and A (no re).
      final String muteId = b.c.send('voice_mute', <String, Object?>{
        'seat': a.seat,
        'on': true,
      });
      final Map<String, Object?> bMuteState = await b.c.answerTo(muteId);
      expectVoiceState(bMuteState,
          re: muteId, because: 'rule 3: mute reply to listener');

      final Map<String, Object?> aMuteState =
          await a.c.untilType('voice_state');
      expectVoiceState(aMuteState,
          re: null, because: 'rule 3: mute push to speaker');
      final String? shownToSpeaker = _pairState(aMuteState, a.seat, b.seat);
      expect(shownToSpeaker, 'asked',
          reason: 'rule 3 & mute privacy: muted accepted pair must read as '
              'asked (waiting), never accepted and never muted; got '
              '$shownToSpeaker');

      // Very next voice_sig is dropped immediately.
      await expectSigNotConsented(a, b,
          kind: 'offer', because: 'rule 3: offer after mute');
      await expectSigNotConsented(a, b,
          kind: 'ice', because: 'rule 3: ice after mute');
      await expectSigNotConsented(b, a,
          kind: 'answer', because: 'rule 3: answer after mute');

      // B unmutes A: voice_state pushed to both sides, pair back to accepted.
      final String unmuteId = b.c.send('voice_mute', <String, Object?>{
        'seat': a.seat,
        'on': false,
      });
      final Map<String, Object?> bUnmuteState = await b.c.answerTo(unmuteId);
      expectVoiceState(bUnmuteState,
          re: unmuteId, because: 'rule 3: unmute reply to listener');
      expect(_pairState(bUnmuteState, a.seat, b.seat), 'accepted');

      final Map<String, Object?> aUnmuteState =
          await a.c.untilType('voice_state');
      expectVoiceState(aUnmuteState,
          re: null, because: 'rule 3: unmute push to speaker');
      expect(_pairState(aUnmuteState, a.seat, b.seat), 'accepted');

      // Relay works again right away.
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'after-unmute-offer',
          because: 'rule 3: relay resumes after unmute');
    },
  );

  _scenario(
    'rule 3: declined listener changing mind to accept pushes voice_state '
    'and enables relay',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await voiceTalk(a, <_Seat>[b], because: 'rule 3: a asks b');
      final Map<String, Object?> declinedState = await voiceAnswer(b, a,
          accept: false, others: <_Seat>[a], because: 'rule 3: b declines');
      expect(_pairState(declinedState, a.seat, b.seat), 'declined');

      await expectSigNotConsented(a, b,
          kind: 'offer', because: 'rule 3: dropped while declined');

      // B later accepts from A's tile.
      final String acceptId = b.c.send('voice_answer', <String, Object?>{
        'from': a.seat,
        'accept': true,
      });
      final Map<String, Object?> bAcceptState = await b.c.answerTo(acceptId);
      expectVoiceState(bAcceptState,
          re: acceptId, because: 'rule 3: late accept reply');
      expect(_pairState(bAcceptState, a.seat, b.seat), 'accepted');

      final Map<String, Object?> aAcceptState =
          await a.c.untilType('voice_state');
      expectVoiceState(aAcceptState,
          re: null, because: 'rule 3: late accept push to speaker');
      expect(_pairState(aAcceptState, a.seat, b.seat), 'accepted');

      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'after-late-accept',
          because: 'rule 3: relay enabled immediately after late accept');
    },
  );

  // -------------------------------------------------------------------
  // Rule 4: mic_on ownership, disconnect grace, rejoin and room end
  // -------------------------------------------------------------------

  _scenario(
    'rule 4: only self changes mic_on, cleared after socket drop past grace '
    'and false on rejoin',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();

      // A turns own mic on.
      final String onId = a.c.send('voice_mic', <String, Object?>{'on': true});
      final Map<String, Object?> aOn = await a.c.answerTo(onId);
      expectVoiceState(aOn, re: onId, because: 'rule 4: voice_mic true reply');
      expect(_intListOf(aOn, 'mic_on'), equals(<int>[a.seat]));

      final Map<String, Object?> bOn = await b.c.untilType('voice_state');
      expectVoiceState(bOn, re: null, because: 'rule 4: voice_mic push');
      expect(_intListOf(bOn, 'mic_on'), equals(<int>[a.seat]));

      // B cannot alter A's mic_on (extra key is BAD_FIELD, own toggle leaves A on).
      final String badId = b.c.send('voice_mic', <String, Object?>{
        'seat': a.seat,
        'on': false,
      });
      expectErr(await b.c.answerTo(badId), 'BAD_FIELD',
          because: 'rule 4: cannot pass seat to voice_mic');

      final String bOffId =
          b.c.send('voice_mic', <String, Object?>{'on': false});
      final Map<String, Object?> bOff = await b.c.answerTo(bOffId);
      expectVoiceState(bOff, re: bOffId, because: 'rule 4: b own mic false');
      expect(_intListOf(bOff, 'mic_on'), equals(<int>[a.seat]),
          reason: 'rule 4: b toggling own mic must not clear a');
      await a.c.sync();

      // A's socket drops; wait for presence so server has handled disconnect.
      await a.c.close();
      final Map<String, Object?> pres = await b.c.untilType('presence');
      expect(_d(pres)['seat'], a.seat);
      expect(_d(pres)['connected'], isFalse);

      // Advance past the 10 s disconnect grace and run sweep.
      r.advance(_s15);
      r.server.runTurnExpiryOnce();

      final List<Map<String, Object?>> bAfterGrace = await b.c.sync();
      final List<Map<String, Object?>> statesAfterGrace = bAfterGrace
          .where((Map<String, Object?> f) => f['t'] == 'voice_state')
          .toList();
      expect(statesAfterGrace, isNotEmpty,
          reason: 'rule 4: server pushes voice_state when mic_on clears after '
              'disconnect grace; got $bAfterGrace');
      expect(
          _intListOf(statesAfterGrace.last, 'mic_on'), isNot(contains(a.seat)),
          reason: 'rule 4: a mic_on must be cleared after drop past grace');

      // A rejoins via resume: mic_on is false in voice_state on rejoin.
      final List<Map<String, Object?>> rejoinFrames = await r.resumeOn(a);
      final List<Map<String, Object?>> rejoinStates = rejoinFrames
          .where((Map<String, Object?> f) => f['t'] == 'voice_state')
          .toList();
      expect(rejoinStates, isNotEmpty,
          reason: 'rule 4: rejoin pushes voice_state after room; got '
              '$rejoinFrames');
      expect(_intListOf(rejoinStates.last, 'mic_on'), isNot(contains(a.seat)),
          reason: 'rule 4: mic_on must be false on rejoin');
      await b.c.sync();

      // Even a fast rejoin inside the grace comes back with mic_on false.
      final String onId2 = a.c.send('voice_mic', <String, Object?>{'on': true});
      expectVoiceState(await a.c.answerTo(onId2),
          re: onId2, because: 'rule 4: re-enable mic before fast drop');
      await b.c.sync();
      await a.c.close();
      await b.c.untilType('presence');
      r.advance(_s1);
      final List<Map<String, Object?>> fastRejoin = await r.resumeOn(a);
      final List<Map<String, Object?>> fastStates = fastRejoin
          .where((Map<String, Object?> f) => f['t'] == 'voice_state')
          .toList();
      expect(fastStates, isNotEmpty,
          reason: 'rule 4: fast rejoin pushes voice_state');
      expect(_intListOf(fastStates.last, 'mic_on'), isNot(contains(a.seat)),
          reason: 'rule 4: fast rejoin also returns with mic_on false');
    },
  );

  _scenario(
    'rule 4: mic_on is cleared when the game ends',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await r.startGame(a, <_Seat>[b]);

      final String onId = a.c.send('voice_mic', <String, Object?>{'on': true});
      final Map<String, Object?> onState = await a.c.answerTo(onId);
      expectVoiceState(onState, re: onId, because: 'rule 4: mic on in game');
      expect(_intListOf(onState, 'mic_on'), equals(<int>[a.seat]));
      await b.c.sync();

      final List<Map<String, Object?>> trailing =
          await r.finishGame(a, <_Seat>[b]);
      final List<Map<String, Object?>> endStates = trailing
          .where((Map<String, Object?> f) => f['t'] == 'voice_state')
          .toList();
      expect(endStates, isNotEmpty,
          reason: 'rule 4: game_over clears mic_on and pushes voice_state');
      expect(_intListOf(endStates.last, 'mic_on'), isEmpty,
          reason: 'rule 4: mic_on must be empty after game_over');
    },
  );

  // -------------------------------------------------------------------
  // Rule 5: sizes and rates
  // -------------------------------------------------------------------

  _scenario(
    'rule 5: 61st voice_sig inside 10 s gets RATE_LIMITED and recovers after '
    'window',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await voiceTalk(a, <_Seat>[b], because: 'rule 5: a asks b');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a], because: 'rule 5: b accepts');

      // Send 60 voice_sig frames in 3 batches of 20 spaced by 1.1 s so the
      // blanket 30/s connection limit is never hit while staying inside 10 s.
      for (int batch = 0; batch < 3; batch++) {
        if (batch > 0) {
          r.advance(const Duration(milliseconds: 1100));
        }
        for (int i = 0; i < 20; i++) {
          final int seq = batch * 20 + i + 1;
          a.c.send('voice_sig', <String, Object?>{
            'to': b.seat,
            'kind': 'ice',
            'payload': 'cand-$seq',
          });
        }
        final List<Map<String, Object?>> senderFrames = await a.c.sync();
        expect(
          senderFrames.where((Map<String, Object?> f) => f['t'] == 'error'),
          isEmpty,
          reason: 'rule 5: batch ${batch + 1} (up to 60 in 10 s) must be '
              'admitted; got $senderFrames',
        );
        final List<Map<String, Object?>> bFrames = await b.c.sync();
        final int relayedCount = bFrames
            .where((Map<String, Object?> f) => f['t'] == 'voice_sig')
            .length;
        expect(relayedCount, 20,
            reason:
                'rule 5: all 20 signals of batch ${batch + 1} must reach b');
      }

      // Total elapsed is 2.2 s (< 10 s). Advance 1.1 s (now 3.3 s < 10 s) so
      // blanket 30/s is clear, then send the 61st voice_sig.
      r.advance(const Duration(milliseconds: 1100));
      final String id61 = a.c.send('voice_sig', <String, Object?>{
        'to': b.seat,
        'kind': 'ice',
        'payload': 'cand-61',
      });
      expectErr(await a.c.answerTo(id61), 'RATE_LIMITED',
          because: 'rule 5: 61st voice_sig inside 10 s must be RATE_LIMITED');
      await expectNoType(b, 'voice_sig',
          because: 'rule 5: rate-limited 61st voice_sig must not reach b');

      // Advance past 10 s from the first batch: voice_sig relays again.
      r.advance(_s10);
      await sendRelayedSig(a, b,
          kind: 'ice',
          payload: 'cand-after-window',
          because: 'rule 5: relay recovers after 10 s window');
    },
  );

  _scenario(
    'rule 5: second voice_talk from same seat in a room gets an error',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await voiceTalk(a, <_Seat>[b], because: 'rule 5: first voice_talk');

      r.advance(_s1);
      final String id2 = a.c.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> reply2 = await a.c.answerTo(id2);
      expectErr(reply2, 'RATE_LIMITED',
          because: 'rule 5: second voice_talk in same room must fail');
      await expectNoType(b, 'voice_ask',
          because: 'rule 5: rejected second voice_talk must send no voice_ask');

      // The other seat can still send its own first voice_talk.
      await voiceTalk(b, <_Seat>[a],
          because: 'rule 5: limit is per seat, so b can still ask once');
    },
  );

  // -------------------------------------------------------------------
  // Rule 6: zero storage and payload-free logs
  // -------------------------------------------------------------------

  _scenario(
    'rule 6: no log line contains voice_sig payload text',
    (_Rig r) async {
      final (_Seat a, _Seat b) = await r.room2();
      await voiceTalk(a, <_Seat>[b], because: 'rule 6: a asks b');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a], because: 'rule 6: b accepts');

      const String offerMarker = 'X250_UNIQUE_OFFER_MARKER_94721';
      const String answerMarker = 'X250_UNIQUE_ANSWER_MARKER_58319';
      const String iceMarker = 'X250_UNIQUE_ICE_MARKER_31904';
      const String unconsentedMarker = 'X250_UNIQUE_DENIED_MARKER_77201';
      const String oversizeMarker = 'X250_UNIQUE_OVERSIZE_MARKER_66109';

      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'v=0\r\na=$offerMarker',
          because: 'rule 6: relayed offer');
      await sendRelayedSig(b, a,
          kind: 'answer',
          payload: 'v=0\r\na=$answerMarker',
          because: 'rule 6: relayed answer');
      await sendRelayedSig(a, b,
          kind: 'ice',
          payload: 'candidate:$iceMarker 1 udp 1 198.51.100.1 5000 typ host',
          because: 'rule 6: relayed ice');

      // Rejected VOICE_NOT_CONSENTED (reverse offer) with marker.
      r.advance(_s1);
      final String badConsentId = b.c.send('voice_sig', <String, Object?>{
        'to': a.seat,
        'kind': 'offer',
        'payload': 'denied-$unconsentedMarker',
      });
      final Map<String, Object?> badConsentFrame =
          await b.c.answerTo(badConsentId);
      expectErr(badConsentFrame, 'VOICE_NOT_CONSENTED',
          because: 'rule 6: rejected unconsented offer');

      // Rejected BAD_FIELD (oversize 4097 bytes) with marker.
      r.advance(_s1);
      final String bigPayload =
          '$oversizeMarker${'z' * (4097 - oversizeMarker.length)}';
      final String bigId = a.c.send('voice_sig', <String, Object?>{
        'to': b.seat,
        'kind': 'offer',
        'payload': bigPayload,
      });
      final Map<String, Object?> bigFrame = await a.c.answerTo(bigId);
      expectErr(bigFrame, 'BAD_FIELD',
          because: 'rule 6: rejected oversize payload');

      final List<String> markers = <String>[
        offerMarker,
        answerMarker,
        iceMarker,
        unconsentedMarker,
        oversizeMarker,
        '198.51.100.1',
      ];
      final String joinedLogs = r.logs.join('\n');
      for (final String marker in markers) {
        expect(joinedLogs.contains(marker), isFalse,
            reason: 'rule 6: server log must never contain voice_sig payload; '
                'found "$marker" in:\n$joinedLogs');
      }
      for (final Map<String, Object?> errFrame in <Map<String, Object?>>[
        badConsentFrame,
        bigFrame,
      ]) {
        final String wire = jsonEncode(errFrame);
        for (final String marker in markers) {
          expect(wire.contains(marker), isFalse,
              reason: 'rule 6: error frame must never echo payload "$marker": '
                  '$wire');
        }
      }
    },
  );

  // -------------------------------------------------------------------
  // Rule 7: old client builds are unavailable
  // -------------------------------------------------------------------

  _scenario(
    'rule 7: old client build is unavailable in voice_state and never '
    'receives voice_ask',
    (_Rig r) async {
      // Three human seats: s0 and s1 voice-capable, s2 old build (1).
      final (_Seat s0, _Seat s1, _Seat s2) =
          await r.room3(b1: _voiceBuild, b2: _voiceBuild, b3: _oldBuild);

      final String talkId = s0.c.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> state = await s0.c.answerTo(talkId);
      expectVoiceState(state, re: talkId, because: 'rule 7: voice_talk');

      expect(_intListOf(state, 'unavailable'), equals(<int>[s2.seat]),
          reason: 'rule 7: old build seat must be listed in unavailable');
      expect(_pairState(state, s0.seat, s1.seat), 'asked',
          reason: 'rule 7: voice-capable seat is asked');
      expect(_pairState(state, s0.seat, s2.seat), isNull,
          reason: 'rule 7: unavailable seat must not be in pairs');

      // Voice-capable s1 gets voice_ask; old-build s2 gets no voice_ask.
      final List<Map<String, Object?>> s1Frames = await s1.c.sync();
      expect(
        s1Frames.any((Map<String, Object?> f) =>
            f['t'] == 'voice_ask' && _d(f)['from'] == s0.seat),
        isTrue,
        reason: 'rule 7: voice-capable seat 1 receives voice_ask',
      );
      await expectNoType(s2, 'voice_ask',
          because: 'rule 7: old build seat must never receive voice_ask');

      // s0 can talk to s1 without waiting on s2.
      await voiceAnswer(s1, s0,
          accept: true, others: <_Seat>[s0], because: 'rule 7: s1 accepts');
      await sendRelayedSig(s0, s1,
          kind: 'offer',
          payload: 'offer-ignoring-old-build',
          because: 'rule 7: relay works with voice-capable seat');

      // Old build sending voice_talk itself gets VOICE_UNAVAILABLE.
      final String oldTalkId = s2.c.send('voice_talk', <String, Object?>{});
      expectErr(await s2.c.answerTo(oldTalkId), 'VOICE_UNAVAILABLE',
          because: 'rule 7: old build gets VOICE_UNAVAILABLE');

      // Missing Ludo-Client-Build header (build 0) is also unavailable.
      final (_Seat h0, _Seat old0) =
          await r.room2(hostBuild: _voiceBuild, guestBuild: null);
      final String t0 = h0.c.send('voice_talk', <String, Object?>{});
      final Map<String, Object?> st0 = await h0.c.answerTo(t0);
      expectVoiceState(st0, re: t0, because: 'rule 7: missing header talk');
      expect(_intListOf(st0, 'unavailable'), equals(<int>[old0.seat]),
          reason: 'rule 7: missing build header parses as 0 (unavailable)');
      await expectNoType(old0, 'voice_ask',
          because: 'rule 7: missing-header client receives no voice_ask');
    },
  );

  // -------------------------------------------------------------------
  // Rule 8: report without recording, two distinct listeners close voice
  // -------------------------------------------------------------------

  _scenario(
    'rule 8: two different listeners reporting a speaker declines all pairs, '
    'one report does not',
    (_Rig r) async {
      final (_Seat a, _Seat b, _Seat c) = await r.room3();
      await voiceTalk(a, <_Seat>[b, c], because: 'rule 8: a asks b and c');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a, c], because: 'rule 8: b accepts');
      await voiceAnswer(c, a,
          accept: true, others: <_Seat>[a, b], because: 'rule 8: c accepts');
      final String micId = a.c.send('voice_mic', <String, Object?>{'on': true});
      expectVoiceState(await a.c.answerTo(micId),
          re: micId, because: 'rule 8: a turns mic on');
      await b.c.sync();
      await c.c.sync();

      // First report from listener B: logged, but does NOT close A's voice.
      final String rep1 =
          b.c.send('voice_report', <String, Object?>{'seat': a.seat});
      final Map<String, Object?> after1 = await b.c.answerTo(rep1);
      expectVoiceState(after1, re: rep1, because: 'rule 8: first report reply');
      expect(_pairState(after1, a.seat, b.seat), 'accepted',
          reason: 'rule 8: one report must not decline (a, b)');
      expect(_pairState(after1, a.seat, c.seat), 'accepted',
          reason: 'rule 8: one report must not decline (a, c)');
      await sendRelayedSig(a, b,
          kind: 'ice',
          payload: 'still-works-after-1-report',
          because: 'rule 8: relay continues after single report');

      // Report log carries room, reporter seat, speaker seat and time, never
      // display name or install.
      final List<String> reportLines =
          r.logs.where((String l) => l.contains('voice_report')).toList();
      expect(reportLines, isNotEmpty,
          reason: 'rule 8: voice_report must write a log line; logs:\n'
              '${r.logs.join('\n')}');
      final String firstLog = reportLines.last;
      expect(firstLog, contains(a.code),
          reason: 'rule 8: report log carries room code; got "$firstLog"');
      expect(firstLog, contains('${b.seat}'),
          reason: 'rule 8: report log carries reporter seat; got "$firstLog"');
      expect(firstLog, contains('${a.seat}'),
          reason: 'rule 8: report log carries speaker seat; got "$firstLog"');
      expect(firstLog, isNot(contains(a.name)));
      expect(firstLog, isNot(contains(b.name)));
      expect(firstLog, isNot(contains(a.install!)));
      expect(firstLog, isNot(contains(b.install!)));

      // Duplicate report from the SAME listener B still does not close voice.
      r.advance(_s1);
      final String repDup =
          b.c.send('voice_report', <String, Object?>{'seat': a.seat});
      final Map<String, Object?> afterDup = await b.c.answerTo(repDup);
      expectVoiceState(afterDup,
          re: repDup, because: 'rule 8: duplicate report reply');
      expect(_pairState(afterDup, a.seat, b.seat), 'accepted',
          reason: 'rule 8: duplicate report from same listener does not close');
      expect(_pairState(afterDup, a.seat, c.seat), 'accepted');
      await sendRelayedSig(a, c,
          kind: 'ice',
          payload: 'still-works-after-dup-report',
          because: 'rule 8: relay continues after duplicate report');

      // Second report from a DIFFERENT listener C closes A's voice for the room.
      r.advance(_s1);
      final String rep2 =
          c.c.send('voice_report', <String, Object?>{'seat': a.seat});
      final Map<String, Object?> cAfter2 = await c.c.answerTo(rep2);
      expectVoiceState(cAfter2,
          re: rep2, because: 'rule 8: second distinct report reply');
      expect(_pairState(cAfter2, a.seat, b.seat), 'declined',
          reason: 'rule 8: two distinct reports set (a, b) to declined');
      expect(_pairState(cAfter2, a.seat, c.seat), 'declined',
          reason: 'rule 8: two distinct reports set (a, c) to declined');
      expect(_intListOf(cAfter2, 'mic_on'), isNot(contains(a.seat)),
          reason: 'rule 8: two distinct reports clear speaker mic_on');

      final Map<String, Object?> aAfter2 = await a.c.untilType('voice_state');
      expectVoiceState(aAfter2,
          re: null, because: 'rule 8: speaker receives declined voice_state');
      expect(_pairState(aAfter2, a.seat, b.seat), 'declined');
      expect(_pairState(aAfter2, a.seat, c.seat), 'declined');
      await b.c.sync();

      await expectSigNotConsented(a, b,
          kind: 'offer', because: 'rule 8: offer to b blocked after 2 reports');
      await expectSigNotConsented(a, c,
          kind: 'offer', because: 'rule 8: offer to c blocked after 2 reports');

      // No cross-room ladder: A with the same install can start clean in a
      // new room once the old room is left.
      a.c.send('leave_room', <String, Object?>{});
      await a.c.sync();
      b.c.send('leave_room', <String, Object?>{});
      await b.c.sync();
      final (_Seat aNew, _Seat bNew) = await r.room2(
        hostInstall: a.install,
        guestInstall: b.install,
      );
      await voiceTalk(aNew, <_Seat>[bNew],
          because: 'rule 8: no cross-game voice ban for reported install');
      await voiceAnswer(bNew, aNew,
          accept: true,
          others: <_Seat>[aNew],
          because: 'rule 8: new room accepts cleanly');
      await sendRelayedSig(aNew, bNew,
          kind: 'offer',
          payload: 'fresh-room-offer',
          because: 'rule 8: relay works in new room');
    },
  );

  // -------------------------------------------------------------------
  // Rule 9: rematch persistence and new joiners
  // -------------------------------------------------------------------

  _scenario(
    'rule 9: consent pairs survive game_over and rematch for the same seats',
    (_Rig r) async {
      final (_Seat a, _Seat b, _Seat c) = await r.room3();
      await r.startGame(a, <_Seat>[b, c]);

      await voiceTalk(a, <_Seat>[b, c], because: 'rule 9: game 1 talk');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a, c], because: 'rule 9: b accepts');
      await voiceAnswer(c, a,
          accept: false, others: <_Seat>[a, b], because: 'rule 9: c declines');
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'game1-offer',
          because: 'rule 9: game 1 relay');

      await r.finishGame(a, <_Seat>[b, c]);

      // All three accept rematch -> game 2 auto-starts.
      a.c.send('rematch', <String, Object?>{});
      await a.c.untilType('room');
      await b.c.untilType('room');
      await c.c.untilType('room');

      b.c.send('rematch', <String, Object?>{});
      await b.c.untilType('room');
      await a.c.untilType('room');
      await c.c.untilType('room');

      c.c.send('rematch', <String, Object?>{});
      await a.c.untilType('game_started');
      await b.c.untilType('game_started');
      await c.c.untilType('game_started');
      await a.c.untilType('turn');
      await b.c.untilType('turn');
      await c.c.untilType('turn');
      await a.c.sync();
      await b.c.sync();
      await c.c.sync();

      // In game 2, (a, b) is still accepted and (a, c) is still declined.
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'game2-offer-persisted',
          because: 'rule 9: accepted pair survives rematch');
      await sendRelayedSig(b, a,
          kind: 'answer',
          payload: 'game2-answer-persisted',
          because: 'rule 9: answer on persisted pair');
      await expectSigNotConsented(a, c,
          kind: 'offer',
          because: 'rule 9: declined pair stays declined across rematch');
    },
  );

  _scenario(
    'rule 9: new person joining a freed seat in rematch lobby starts at none',
    (_Rig r) async {
      final (_Seat a, _Seat b, _Seat c) = await r.room3();
      await r.startGame(a, <_Seat>[b, c]);

      await voiceTalk(a, <_Seat>[b, c], because: 'rule 9: game 1 talk');
      await voiceAnswer(b, a,
          accept: true, others: <_Seat>[a, c], because: 'rule 9: b accepts');
      await voiceAnswer(c, a,
          accept: true, others: <_Seat>[a, b], because: 'rule 9: c accepts');

      await r.finishGame(a, <_Seat>[b, c]);

      // Open rematch lobby, then seat c leaves and a new player d takes seat c's index.
      a.c.send('rematch', <String, Object?>{});
      await a.c.untilType('room');
      await b.c.untilType('room');
      await c.c.untilType('room');

      final int freedSeatIndex = c.seat;
      c.c.send('leave_room', <String, Object?>{});
      await c.c.untilType('player_left');
      await a.c.untilType('player_left');
      await b.c.untilType('player_left');
      await a.c.sync();
      await b.c.sync();

      final _Seat d = await r.join(a, others: <_Seat>[b]);
      expect(d.seat, freedSeatIndex,
          reason: 'setup: new joiner occupies the freed seat index');

      // Existing friend b stays accepted; new joiner d starts at none.
      await sendRelayedSig(a, b,
          kind: 'offer',
          payload: 'rematch-existing-friend-offer',
          because: 'rule 9: unchanged seat b keeps accepted consent');
      await expectSigNotConsented(a, d,
          kind: 'offer',
          because: 'rule 9: new person joining freed seat starts at none');
      await expectSigNotConsented(a, d,
          kind: 'ice', because: 'rule 9: no ice to new person before consent');
    },
  );
}
